// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// The situation and both ends of a quote are inferred together. Nothing
/// from the training prompts has to be stored or searched at inference.
library Exchange {
    struct Reading {
        uint256 kind;
        uint256 margin;
        uint256 start;
        uint256 end;
    }

    function read(address directory, bytes calldata text, bool responding) internal view returns (Reading memory) {
        return infer(directory, text, responding, false, 0);
    }

    function intent(address directory, bytes calldata text) internal view returns (uint256) {
        return infer(directory, text, false, true, 0).kind;
    }

    function infer(address directory, bytes calldata text, bool responding, bool compact, uint256 previous)
        internal view returns (Reading memory r)
    {
        if (text.length < 7 || text.length > 256) return r;
        bytes memory links = directory.code;
        assembly ("memory-safe") {
            function page(dir, n) -> addr {
                addr := mload(add(add(dir, 21), mul(n, 20)))
            }
            // The compact intent head omits the six boundary bytes.
            function find(dir, key, stride) -> row {
                let a := page(dir, mod(shr(8, key), div(mload(dir), 20)))
                extcodecopy(a, 0, add(33, shl(1, and(key, 255))), 4)
                let end := and(shr(224, mload(0)), 65535)
                for { let p := shr(240, mload(0)) } lt(p, end) { p := add(p, stride) } {
                    extcodecopy(a, 0, add(p, 1), stride)
                    if eq(key, shr(208, mload(0))) { row := mload(6) leave }
                }
            }
            // Token record: word, preceding pair, byte offsets and boundary
            // flags, then a temporary left-boundary score. No partial words.
            function scan(first, start, end) -> n, safe {
                safe := 1
                let flags := 0
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                for { let p := start } lt(p, end) {} {
                    let c := byte(0, calldataload(p))
                    if iszero(and(shr(c, alphabet), 1)) {
                        // The scanner only knows ASCII boundaries. Never
                        // quote half a name, markup or an email address.
                        if or(gt(c, 127), or(eq(c, 64), or(eq(c, 60), eq(c, 62)))) { safe := 0 }
                        if iszero(eq(c, 32)) {
                            // Apostrophes and hyphens may be inside the span
                            // but neither side alone is a complete word.
                            switch or(eq(c, 39), eq(c, 45))
                            case 1 { flags := or(flags, 2) }
                            default { flags := or(flags, 1) }
                        }
                        p := add(p, 1)
                        continue
                    }
                    if eq(n, 36) { n := 0 leave }
                    let begin := p
                    let h := 14695981039346656037
                    for {} 1 {} {
                        h := mul(xor(h, or(c, 32)), 1099511628211)
                        p := add(p, 1)
                        if eq(p, end) { break }
                        c := byte(0, calldataload(p))
                        if iszero(and(shr(c, alphabet), 1)) { break }
                    }
                    if gt(sub(p, begin), 24) { safe := 0 }
                    let t := add(first, shl(7, n))
                    mstore(t, and(h, 0xffffffffffff))
                    mstore(add(t, 64), or(shl(32, flags), or(shl(16, sub(begin, start)), sub(p, start))))
                    flags := 0
                    n := add(n, 1)
                }
            }
            function classify(dir, first, last, stride, context) -> kind, margin {
                extcodecopy(page(dir, 0), 0, 1, 32)
                // At most 36 words, 37 pairs, a context and a bias. Even
                // with all votes at 255, each 16-bit lane is independent.
                let mask := div(not(0), 257)
                let even := and(shr(8, mload(0)), mask)
                let odd := and(mload(0), mask)
                if context {
                    let shift := find(dir, context, stride)
                    even := add(even, and(shr(8, shift), mask))
                    odd := add(odd, and(shift, mask))
                }
                let prior := 14695981039346656037
                for { let p := first } iszero(gt(p, last)) { p := add(p, 128) } {
                    let key := mload(p)
                    let word := 0
                    if lt(p, last) { word := find(dir, key, stride) }
                    let pair := find(dir, and(xor(mul(prior, 1099511628211), key), 0xffffffffffff), stride)
                    even := add(even, add(and(shr(8, word), mask), and(shr(8, pair), mask)))
                    odd := add(odd, add(and(word, mask), and(pair, mask)))
                    prior := key
                    mstore(p, word)
                    mstore(add(p, 32), pair)
                }
                let reject := shr(240, even)
                let best := reject
                for { let i := 0 } lt(i, 26) { i := add(i, 2) } {
                    let value := shr(240, even)
                    if gt(value, best) { kind := i best := value }
                    value := shr(240, odd)
                    if gt(value, best) { kind := add(i, 1) best := value }
                    even := shl(16, even)
                    odd := shl(16, odd)
                }
                margin := sub(best, reject)
            }
            function weight(row, k) -> v { v := signextend(0, byte(k, row)) }
            function boundary(p, k) -> score {
                // Positive offset covers five independently signed bytes.
                score := add(1024, weight(mload(p), k))
                score := add(score, weight(mload(sub(p, 128)), add(k, 2)))
                score := add(score, weight(mload(add(p, 128)), add(k, 4)))
                score := add(score, weight(mload(add(p, 32)), k))
                score := add(score, weight(mload(add(p, 160)), add(k, 2)))
            }
            function span(first, last) -> a, b {
                let best := 0
                let left := first
                for { let p := first } lt(p, last) { p := add(p, 128) } {
                    let limits := mload(add(p, 64))
                    if and(shr(32, limits), 1) { left := p }
                    if gt(sub(p, left), 896) { left := sub(p, 896) }
                    let begin := boundary(p, 26)
                    if and(shr(32, limits), 2) { begin := 0 }
                    mstore(add(p, 96), begin)
                    if and(shr(32, mload(add(p, 192))), 2) { continue }
                    let endScore := boundary(p, 27)
                    let end := and(limits, 65535)
                    for { let q := left } lt(q, p) { q := add(q, 128) } {
                        let v := mload(add(q, 96))
                        if iszero(v) { continue }
                        let score := add(v, endScore)
                        if gt(score, best) {
                            let start := and(shr(16, mload(add(q, 64))), 65535)
                            if iszero(gt(sub(end, start), 64)) { best := score a := start b := end }
                        }
                    }
                }
            }
            // The token buffer and two sentinels are dead on return.
            let first := add(mload(64), 128)
            let count, safe := scan(first, text.offset, add(text.offset, text.length))
            if iszero(lt(count, sub(4, mul(2, compact)))) {
                let last := add(first, shl(7, count))
                mstore(sub(first, 128), 0)
                mstore(last, 14695981039346656037)
                mstore(add(last, 64), 0)
                let kind, margin := classify(links, first, last, sub(38, mul(6, compact)), previous)
                mstore(r, kind)
                mstore(add(r, 32), margin)
                // A reply already recognized by the context reader need
                // not look like the start of an independent conversation.
                if and(and(safe, iszero(compact)), or(responding, iszero(iszero(kind)))) {
                    let a, b := span(first, last)
                    mstore(add(r, 64), a)
                    mstore(add(r, 96), b)
                }
            }
        }
    }
}
