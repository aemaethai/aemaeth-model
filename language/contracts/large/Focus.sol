// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Delexicalized focus tagger. The model only chooses a span: spelling and
/// byte boundaries stay in calldata. An uncertain or unsafe turn has kind 0.
library Focus {
    function extract(address page, bytes calldata input, bool competing)
        internal view returns (uint256 kind, uint256 start, uint256 end)
    {
        assembly ("memory-safe") {
            // 512 token buckets, each a run of (FNV32, symbol) records.
            // Unknown words retain only their inflection, never an entity ID.
            function symbol(base, key, a, b) -> id {
                let bucket := mload(add(add(base, 48), shl(1, shr(23, key))))
                let until := add(base, and(65535, shr(224, bucket)))
                for { let p := add(base, shr(240, bucket)) } lt(p, until) { p := add(p, 5) } {
                    let row := mload(p)
                    if eq(shr(224, row), key) {
                        id := byte(4, row)
                        leave
                    }
                }
                if gt(sub(b, a), 1) {
                    if eq(shr(240, calldataload(sub(b, 2))), 0x6564) { id := 2 }
                    if and(gt(sub(b, a), 2), eq(shr(232, calldataload(sub(b, 3))), 0x696e67)) { id := 1 }
                }
            }

            // Closed alphabet, not arbitrary UTF-8 bytes. Fold French and
            // other Latin-1 accents for screening. Permit an internal hyphen
            // or apostrophe but omit it from the token key.
            function word(base, a, limit) -> p, key, ok {
                p := a
                key := 2166136261
                let joined := 0
                let suffix := 2166136261
                for {} lt(p, limit) {} {
                    let head := calldataload(p)
                    let c := byte(0, head)
                    switch lt(sub(or(c, 32), 97), 26)
                    case 1 {
                        if and(lt(c, 97), iszero(eq(a, p))) { ok := 0 leave }
                        c := or(c, 32)
                    }
                    default {
                        if or(or(eq(c, 39), eq(c, 45)), eq(shr(232, head), 0xe28099)) {
                            if iszero(ok) { leave }
                            ok := 0
                            // Screen both parts as well as the joined spelling.
                            if or(joined, gt(symbol(base, key, a, p), 253)) { leave }
                            p := add(p, add(1, shl(1, eq(c, 226))))
                            joined := p
                            continue
                        }
                        if iszero(eq(c, 195)) { break }
                        let offset := sub(byte(1, head), 160)
                        if eq(byte(1, head), 159) { offset := 23 }
                        if or(gt(offset, 31), eq(byte(1, head), 183)) { ok := 0 leave }
                        c := byte(offset, "aaaaaaaceeeeiiiidnooooosouuuuyty")
                        p := add(p, 1)
                    }
                    if joined { suffix := and(mul(xor(suffix, c), 16777619), 0xffffffff) }
                    key := and(mul(xor(key, c), 16777619), 0xffffffff)
                    p := add(p, 1)
                    // Screen credential and instruction stems even if joined
                    // to another word. The bitset only gates exact token probes.
                    if and(shr(and(key, 255), mload(add(base, 16))), 1) {
                        if eq(symbol(base, key, a, p), 254) { ok := 0 leave }
                    }
                    ok := 1
                }
                if or(gt(p, limit), gt(sub(p, a), 24)) { ok := 0 }
                if joined { if gt(symbol(base, suffix, joined, p), 253) { ok := 0 } }
            }

            // Each 64-byte token stores a pointer to its immutable model row
            // and a packed (comma before, byte start, byte end) tuple.
            function tokenize(base, text, limit, rows, first) -> finish, question {
                let tail := first
                let comma := 0
                let terminal := 0
                for { let p := text } lt(p, limit) {} {
                    let c := byte(0, calldataload(p))
                    if eq(c, 32) { p := add(p, 1) continue }
                    if eq(c, 44) { comma := 1 p := add(p, 1) continue }
                    if or(or(eq(c, 46), eq(c, 33)), eq(c, 63)) {
                        terminal := 1
                        question := or(question, eq(c, 63))
                        p := add(p, 1)
                        continue
                    }
                    if or(terminal, eq(sub(tail, first), 1536)) { leave }
                    let next, key, ok := word(base, p, limit)
                    if iszero(ok) { leave }
                    let id := symbol(base, key, p, next)
                    if gt(id, 253) { leave }
                    // Do not carry a capitalized name or location into a reply.
                    if and(lt(c, 97), iszero(eq(tail, first))) {
                        if iszero(and(eq(c, 73), lt(sub(id, 4), 5))) { leave }
                    }
                    mstore(tail, add(rows, mul(id, 54)))
                    mstore(add(tail, 32), or(shl(32, comma), or(shl(16, sub(p, text)), sub(next, text))))
                    comma := 0
                    tail := add(tail, 64)
                    p := next
                }
                if gt(sub(tail, first), 64) {
                    let pad := add(rows, 162)
                    mstore(sub(first, 64), pad)
                    mstore(tail, pad)
                    mstore(add(tail, 64), pad)
                    finish := tail
                }
            }

            // Eight signed int8 votes stored with offset 128. Widen to
            // uint16 lanes. With a 4096 prior and at most 16 votes per lane
            // there can be no carry or borrow between competing tags.
            function votes(p) -> v {
                let packed := shr(192, mload(p))
                v := or(and(packed, 0x00ff00ff00ff00ff), shl(56, and(packed, 0xff00ff00ff00ff00)))
                v := sub(v, 0x00800080008000800080008000800080)
            }

            function begin(base, first, finish, threshold) -> label, best {
                let allowed := byte(0, mload(add(mload(first), 53)))
                let history := add(0x10001000100010001000100010001000, votes(add(base, 2)))
                history := add(history, votes(add(mload(first), 5)))
                for { let p := add(first, 64) } lt(p, finish) { p := add(p, 64) } {
                    if gt(sub(p, first), 640) { break }
                    let prev := mload(sub(p, 64))
                    history := add(history, votes(add(prev, 13)))
                    // A denial or third party rules out personal claims at
                    // this boundary and all later boundaries in the prefix.
                    if and(byte(1, mload(prev)), 16) { allowed := and(allowed, 0xe8) }
                    let mask := and(allowed, byte(0, mload(prev)))
                    if iszero(mask) { continue }
                    let score := add(history, votes(add(prev, 21)))
                    score := add(score, votes(add(mload(sub(p, 128)), 29)))
                    score := add(score, votes(add(mload(p), 37)))
                    score := add(score, votes(add(mload(add(p, 64)), 45)))
                    for { let j := 1 } mask { j := add(j, 1) } {
                        let value := and(score, 65535)
                        if and(and(mask, 1), gt(value, threshold)) {
                            threshold := value
                            label := j
                            best := p
                        }
                        score := shr(16, score)
                        mask := shr(1, mask)
                    }
                }
            }

            function span(base, text, label, p, finish) -> a, b {
                let flags := byte(1, mload(mload(p)))
                if and(flags, 2) { leave }
                if eq(label, 3) {
                    if and(byte(1, mload(mload(sub(p, 64)))), 128) {
                        let wordEnd := add(text, and(65535, mload(add(p, 32))))
                        if iszero(eq(shr(232, calldataload(sub(wordEnd, 3))), 0x696e67)) { leave }
                    }
                }
                let last := p
                // The trim head learns trailing discourse markers from the
                // next three word classes and the distance to the end.
                for { let q := add(p, 64) } lt(q, finish) { q := add(q, 64) } {
                    if shr(32, mload(add(q, 32))) { break }
                    let distance := shr(6, sub(finish, q))
                    if gt(distance, 5) { distance := 5 }
                    let row := mload(mload(q))
                    let trim := add(byte(add(10, distance), mload(base)), byte(2, row))
                    trim := add(trim, byte(3, mload(mload(add(q, 64)))))
                    trim := add(trim, byte(4, mload(mload(add(q, 128)))))
                    if gt(trim, 512) { break }
                    // Avoid echoing uncapitalized destinations after motion verbs.
                    if and(byte(1, row), 64) {
                        if and(byte(1, mload(mload(last))), 32) { leave }
                    }
                    flags := or(flags, byte(1, row))
                    last := q
                }
                if or(and(flags, 1), and(4, byte(1, mload(mload(last))))) { leave }
                if and(eq(last, p), shr(3, flags)) { leave }
                // A dilemma quotes both alternatives in one span. Count
                // 64-byte intervals after the first word (9 or 13).
                if gt(sub(last, p), add(576, shl(8, eq(label, 8)))) { leave }
                let left := and(65535, shr(16, mload(add(p, 32))))
                let right := and(65535, mload(add(last, 32)))
                if or(lt(sub(right, left), 2), gt(sub(right, left), 68)) { leave }
                a := left
                b := right
            }

            // Temporary space above the free pointer is dead on return.
            let base := mload(64)
            let size := sub(extcodesize(page), 1)
            extcodecopy(page, base, 1, size)
            let first := add(add(base, size), 64)
            let rows := add(base, shr(240, mload(base)))
            let finish, question := tokenize(base, input.offset, add(input.offset, input.length), rows, first)
            if finish {
                // Against a grounded lesson, require three log-odds over
                // abstention (12 quantization steps per natural log unit).
                let label, p := begin(base, first, finish, add(4096, mul(36, competing)))
                if and(iszero(iszero(label)), iszero(and(question, lt(label, 6)))) {
                    let a, b := span(base, input.offset, label, p, finish)
                    if b {
                        kind := label
                        start := a
                        end := b
                    }
                }
            }
        }
    }
}
