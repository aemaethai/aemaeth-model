// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// The STOP-prefixed page holds a symmetric concept graph and a sparse
/// classifier over the remaining words after both mentions become slots.
/// Zero abstains. Otherwise the code is 1 + 4 * row + reply kind.
library Contrast {
    function predict(address page, bytes calldata text, uint256 state) internal view returns (uint256 code) {
        if (text.length > 256) return 0;
        assembly ("memory-safe") {
            // Sorted uint48 keys. Return the next six bytes (the dictionary
            // uses just the first two). A missing key contributes no votes.
            function lookup(base, count, stride, key) -> value {
                let lo := 0
                for {} lt(lo, count) {} {
                    let mid := shr(1, add(lo, count))
                    let row := mload(add(base, mul(mid, stride)))
                    let k := shr(208, row)
                    if eq(k, key) {
                        value := and(shr(160, row), 0xffffffffffff)
                        leave
                    }
                    switch lt(k, key)
                    case 1 { lo := add(mid, 1) }
                    default { count := mid }
                }
            }

            // ASCII alphanumeric words, case-folded and fingerprinted with
            // FNV-1a. Reject overlong turns before copying the classifier.
            function tokenize(p, end, out) -> n {
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                for {} lt(p, end) { p := add(p, 1) } {
                    let c := byte(0, calldataload(p))
                    if iszero(and(shr(c, alphabet), 1)) { continue }
                    if eq(n, 30) { n := 0 leave }
                    let key := 14695981039346656037
                    for {} 1 {} {
                        key := mul(xor(key, or(c, 32)), 1099511628211)
                        p := add(p, 1)
                        if eq(p, end) { break }
                        c := byte(0, calldataload(p))
                        if iszero(and(shr(c, alphabet), 1)) { break }
                    }
                    mstore(add(out, shl(5, n)), and(key, 0x7fffffffffff))
                    n := add(n, 1)
                }
            }

            // The high bit marks a prefix with longer continuations. The
            // low bits may independently name a complete entity at this point.
            function longest(dict, count, p, end) -> symbol, next {
                next := add(p, 32)
                let key := 0
                for {} lt(p, end) { p := add(p, 32) } {
                    key := and(xor(mul(key, 1099511628211), mload(p)), 0x7fffffffffff)
                    let value := shr(32, lookup(dict, count, 8, key))
                    if and(value, 0x7fff) {
                        symbol := and(value, 0x7fff)
                        next := add(p, 32)
                    }
                    if lt(value, 0x8000) { break }
                }
            }

            // Compact the token array in place. Only a turn with NO mentions
            // may inherit the old pair. One, three, or unsupported: abstain.
            function resolve(dict, count, words, end, prior) -> row, cursor, inherited {
                let first := 0
                let second := 0
                cursor := words
                for { let p := words } lt(p, end) {} {
                    let symbol, next := longest(dict, count, p, end)
                    let token := mload(p)
                    if symbol {
                        if second { leave }
                        switch first
                        case 0 { first := symbol }
                        default { second := symbol }
                        token := 1
                    }
                    mstore(cursor, token)
                    cursor := add(cursor, 32)
                    p := next
                }
                if iszero(first) {
                    row := shr(2, add(prior, 3))
                    inherited := 1
                    leave
                }
                if iszero(second) { leave }
                if gt(first, second) {
                    let tmp := first
                    first := second
                    second := tmp
                }
                let key := or(0x800000000000, or(shl(16, first), second))
                row := shr(32, lookup(dict, count, 8, key))
            }

            function unpack(packed) -> votes {
                votes := or(and(packed, 0xff00ff00ff), shl(40, and(packed, 0xff00ff00ff00)))
            }

            // Zero is the boundary key. At most 62 seven-bit votes per
            // lane. Missing context weakens evidence; it isn't a veto.
            function classify(model, count, p, end) -> intent {
                let scores := unpack(shr(208, mload(add(model, 6))))
                let previous := 0
                let length := shr(5, sub(end, p))
                let missing := 0
                let reference := 0
                let connected := 1
                let between := 0
                for {} 1 { p := add(p, 32) } {
                    let word := 0
                    if lt(p, end) {
                        word := mload(p)
                        let weights := lookup(model, count, 12, word)
                        if eq(weights, 0xffffffffffff) { leave }
                        missing := add(missing, iszero(weights))
                        reference := or(reference, shr(47, weights))
                        // Filler around the question can be unfamiliar, but
                        // skipping words *between* two subjects can turn
                        // an ordinary predicate into a spurious relation.
                        if and(between, iszero(weights)) { leave }
                        if eq(word, 1) {
                            if iszero(or(connected, eq(previous, 1))) { leave }
                            between := iszero(between)
                            connected := 0
                        }
                        connected := or(connected, and(shr(39, weights), 1))
                        scores := add(scores, unpack(and(weights, 0x7f7fffffffff)))
                    }
                    let pair := and(xor(mul(previous, 1099511628211), word), 0x7fffffffffff)
                    scores := add(scores, unpack(lookup(model, count, 12, or(0x800000000000, pair))))
                    if eq(p, end) { break }
                    previous := word
                }
                if missing {
                    // Require an explicit pair or a pronoun, with most
                    // words understood. Don't invent a link around a gap.
                    if or(iszero(reference), or(gt(missing, 4), gt(shl(1, missing), length))) { leave }
                }
                let best := add(and(scores, 0xffff), mul(missing, 4))
                for { let i := 1 } lt(i, 6) { i := add(i, 1) } {
                    scores := shr(16, scores)
                    let value := and(scores, 0xffff)
                    if gt(value, best) {
                        best := value
                        intent := i
                    }
                }
            }

            // Temporary scratch above free memory, dead on exit. Page header:
            // dictionary count, feature count and curriculum size (uint16).
            let words := mload(64)
            let n := tokenize(text.offset, add(text.offset, text.length), words)
            if n {
                let base := add(words, shl(5, n))
                extcodecopy(page, base, 1, sub(extcodesize(page), 1))
                let entries := shr(240, mload(base))
                let features := shr(240, mload(add(base, 2)))
                let rows := shr(240, mload(add(base, 4)))
                let dict := add(base, 6)
                let row, end, inherited := resolve(dict, entries, words, base, state)
                if and(iszero(iszero(row)), iszero(gt(row, rows))) {
                    let intent := classify(add(dict, shl(3, entries)), features, words, end)
                    // An open-ended continuation advances through the four
                    // replies, whereas an explicit request can revisit one.
                    if eq(intent, 5) { intent := mul(inherited, add(1, and(state, 3))) }
                    if intent { code := add(shl(2, sub(row, 1)), intent) }
                }
            }
        }
    }
}
