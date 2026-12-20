// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// One query over two earlier proposals and a null slot. Each proposal
/// points to its own repeat, reason and example in the segment decoder.
library Attention {
    function next(address projection, address keys, uint256 subject, bool recentSecond, bytes calldata text)
        internal view returns (uint256 token)
    {
        assembly ("memory-safe") {
            function feature(page, key) -> row {
                extcodecopy(page, 0, add(17, shl(1, and(key, 255))), 4)
                let bounds := shr(224, mload(0))
                let end := and(bounds, 65535)
                for { let p := shr(16, bounds) } lt(p, end) { p := add(p, 18) } {
                    extcodecopy(page, 0, add(p, 1), 18)
                    if eq(shr(224, mload(0)), key) {
                        row := sub(and(shr(112, mload(0)), 0xffffffffffffffffffffffffffff), 0x0080008000800080008000800080)
                        break
                    }
                }
            }
            function contains(terms, key) -> found {
                found := or(eq(and(terms, 0xffffffff), key),
                    or(eq(and(shr(32, terms), 0xffffffff), key), eq(and(shr(64, terms), 0xffffffff), key)))
            }
            function lane(q, shift) -> n {
                n := sub(and(shr(shift, q), 65535), 32768)
            }
            extcodecopy(keys, 0, add(1, mul(sub(subject, 1), 24)), 24)
            let terms := shr(64, mload(0))
            extcodecopy(projection, 0, 1, 16)
            let threshold := shr(240, mload(0))
            // Bias plus at most 24 words and 23 pairs of signed int8
            // projections. A 32768 offset keeps all seven lanes independent.
            let q := add(and(shr(128, mload(0)), 0xffffffffffffffffffffffffffff), 0x7f807f807f807f807f807f807f80)
            let end := add(text.offset, text.length)
            let last := 0
            let n := 0
            let a := 0
            let b := 0
            for { let p := text.offset } lt(p, end) { p := add(p, 1) } {
                let start := p
                let key := 2166136261
                for {} lt(p, end) { p := add(p, 1) } {
                    let c := byte(0, calldataload(p))
                    if iszero(or(lt(sub(or(c, 32), 97), 26), lt(sub(c, 48), 10))) { break }
                    key := and(mul(xor(key, or(c, 32)), 16777619), 0xffffffff)
                }
                if eq(start, p) { continue }
                q := add(q, feature(projection, key))
                if n { q := add(q, feature(projection, and(xor(mul(last, 16777619), key), 0xffffffff))) }
                n := add(n, 1)
                if gt(n, 24) { break }
                last := key
                if key {
                    a := or(a, contains(shr(96, terms), key))
                    b := or(b, contains(terms, key))
                }
            }
            if and(gt(n, 1), iszero(gt(n, 24))) {
                // Position and recency are independent: referring back to
                // the first proposal makes it the most recent, not the second.
                let relative := lane(q, 64)
                if recentSecond { relative := sub(0, relative) }
                let direction := add(lane(q, 80), relative)
                let base := lane(q, 96)
                let match := lane(q, 48)
                let first := add(add(base, direction), mul(a, match))
                let second := add(sub(base, direction), mul(b, match))
                // For greedy decoding the softmax is monotone. Threshold
                // against the null position before selecting the next move.
                if or(sgt(first, threshold), sgt(second, threshold)) {
                    let action := sgt(lane(q, 16), lane(q, 32))
                    if and(sgt(lane(q, 0), lane(q, 32)), sgt(lane(q, 0), lane(q, 16))) { action := 2 }
                    token := add(add(1, action), mul(3, sgt(second, first)))
                }
            }
        }
    }
}
