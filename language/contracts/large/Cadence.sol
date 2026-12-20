// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Follow-up classifier for an active discussion. Zero defers to other readers.
library Cadence {
    uint256 internal constant NARRATIVE = 6;
    uint256 internal constant SPEECH = 112;
    function predict(address directoryPage, bytes calldata text, uint256 state) internal view returns (uint256 act) {
        if (text.length > 256) return 0;
        assembly ("memory-safe") {
            function unpack(row) -> votes {
                let mask := 0x03f03f03f03f03f03f03f03f
                votes := or(and(shr(120, row), mask), shl(96, and(shr(126, row), mask)))
            }

            // Offsets count 17-byte (word fingerprint, 16 votes) rows.
            function lookup(directory, key) -> votes {
                let bucket := and(shr(28, mul(key, 0x9e3779b9)), 2047)
                let bounds := mload(add(directory, shl(1, bucket)))
                let table := add(directory, 4098)
                let limit := add(table, mul(17, and(shr(224, bounds), 0xffff)))
                for { let p := add(table, mul(17, shr(240, bounds))) } lt(p, limit) { p := add(p, 17) } {
                    let row := mload(p)
                    if eq(shr(216, row), key) {
                        votes := unpack(row)
                        leave
                    }
                }
            }

            function resolve(base, directory, key) -> word, weights {
                word := key
                weights := lookup(directory, key)
                if weights { leave }
                // A spelling slot verifies the remaining 29 fingerprint bits
                // and gives a one-based index of the canonical feature.
                let slot := add(add(base, 288), mul(6, and(xor(key, shr(8, key)), 1023)))
                let entry := shr(208, mload(slot))
                if and(iszero(iszero(entry)), eq(shr(16, entry), shr(8, key))) {
                    let row := mload(add(add(directory, 4081), mul(17, and(entry, 65535))))
                    word := shr(216, row)
                    weights := unpack(row)
                    leave
                }
                word := 1
                weights := mload(add(base, 32))
            }

            function pair(directory, previous, word) -> votes {
                let h := xor(mul(previous, 1099511628211), word)
                votes := lookup(directory, or(0x2000000000, and(h, 0x1fffffffff)))
            }

            function classify(base, p, end, context) -> winner {
                let directory := add(base, 6432)
                let conditional := 0
                let scores := mload(base)
                let count := 0
                let previous := 0
                let question := 0
                let numeric := 0
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                for {} lt(p, end) {} {
                    let c := byte(0, calldataload(p))
                    if iszero(and(shr(c, alphabet), 1)) {
                        question := or(question, eq(c, 63))
                        p := add(p, 1)
                        continue
                    }
                    if eq(count, 40) { leave }
                    count := add(count, 1)
                    let word := 14695981039346656037
                    for {} 1 {} {
                        numeric := or(numeric, lt(c, 58))
                        word := mul(xor(word, or(c, 32)), 1099511628211)
                        p := add(p, 1)
                        if eq(p, end) { break }
                        c := byte(0, calldataload(p))
                        if iszero(and(shr(c, alphabet), 1)) { break }
                    }
                    let key, weights := resolve(base, directory, and(word, 0x1fffffffff))
                    scores := add(scores, add(weights, pair(directory, previous, key)))
                    if or(and(lt(sub(context, 1), 5), lt(count, 7)), and(gt(context, NARRATIVE), lt(count, 28))) {
                        conditional := add(conditional, pair(directory, add(100, context), key))
                    }
                    previous := key
                }
                if or(iszero(count), and(eq(context, NARRATIVE), lt(count, 6))) { leave }
                if and(gt(context, NARRATIVE), lt(count, 4)) { leave }
                if or(lt(count, 7), and(gt(context, NARRATIVE), lt(count, 28))) {
                    scores := add(scores, conditional)
                }
                scores := add(scores, pair(directory, previous, 0))
                if question { scores := add(scores, mload(add(base, 64))) }
                if numeric { scores := add(scores, mload(add(base, 96))) }
                let bin := add(add(gt(count, 1), gt(count, 2)), add(gt(count, 4), gt(count, 8)))
                scores := add(scores, mload(add(add(base, 128), shl(5, bin))))
                // At most 82 word/pair/context features and four fixed
                // terms. 85 * 47 + 63 cannot carry into bit 12.
                let best := and(scores, 0xfff)
                for { let i := 1 } lt(i, 16) { i := add(i, 1) } {
                    scores := shr(12, scores)
                    let value := and(scores, 0xfff)
                    if gt(value, best) {
                        best := value
                        winner := i
                    }
                }
            }

            // Seven pages per bank: moves, narratives, responses to a
            // previous subject, and speech acts on unfamiliar subjects.
            let base := mload(64)
            let out := base
            let bank := add(iszero(lt(state, NARRATIVE)), gt(state, NARRATIVE))
            if eq(state, SPEECH) { bank := 3 state := 0 }
            let start := add(1, mul(140, bank))
            let end := add(start, 140)
            for { let i := start } lt(i, end) { i := add(i, 20) } {
                extcodecopy(directoryPage, 0, i, 20)
                let page := shr(96, mload(0))
                let size := sub(extcodesize(page), 1)
                extcodecopy(page, out, 1, size)
                out := add(out, size)
            }
            act := classify(base, text.offset, add(text.offset, text.length), state)
        }
    }
}
