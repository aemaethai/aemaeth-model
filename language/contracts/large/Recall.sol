// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Multiclass short-turn reader. Class zero leaves the input with the ordinary
/// language heads. Both immutable model pages are STOP-prefixed.
library Recall {
    function predict(address page, address supplement, address invitations, bytes calldata text)
        internal view returns (uint256 intent, bool fragment)
    {
        assembly ("memory-safe") {
            // The title page ends in sorted (prefix, decision) words and a
            // two-byte count. Unknown longer contexts keep the shorter vote.
            function refine(dict, key, prior) -> answer {
                answer := prior
                let end := sub(extcodesize(dict), 2)
                extcodecopy(dict, 0, end, 2)
                let hi := shr(240, mload(0))
                let start := sub(end, shl(2, hi))
                let lo := 0
                for {} lt(lo, hi) {} {
                    let mid := shr(1, add(lo, hi))
                    extcodecopy(dict, 0, add(start, shl(2, mid)), 4)
                    let record := shr(224, mload(0))
                    let h := shr(1, record)
                    if eq(h, key) { answer := and(1, record) leave }
                    switch lt(h, key)
                    case 1 { lo := add(mid, 1) }
                    default { hi := mid }
                }
            }
            // Bias (32 bytes), unknown word (16), 513 uint16 offsets, then
            // sorted rows of uint32 feature key + 25 interleaved 5-bit votes.
            function lookup(base, key) -> weights {
                let offsets := mload(add(add(base, 48), shl(1, shr(23, key))))
                let limit := add(base, and(shr(224, offsets), 65535))
                for { let p := add(base, shr(240, offsets)) } lt(p, limit) { p := add(p, 20) } {
                    let row := mload(p)
                    if eq(shr(224, row), key) {
                        weights := and(shr(96, row), 0xffffffffffffffffffffffffffffffff)
                        break
                    }
                }
            }

            // Even positions contain classes 0..12; move odd positions to
            // classes 13..24. Bit 127 marks known features (even zero votes).
            function unpack(weights) -> votes {
                let low := and(weights, 0x1f07c1f07c1f07c1f07c1f07c1f07c1f)
                votes := or(low, shl(125, and(xor(weights, low), 0x1fffffffffffffffffffffffffffffff)))
            }

            // A second table has 1025 uint16 offsets and eight-byte rows:
            // feature key, then two (bit shift, signed correction) pairs.
            function adjust(base, key, prior) -> result {
                result := prior
                key := and(mul(key, 2654435769), 0xffffffff)
                let offsets := mload(add(base, shl(1, shr(22, key))))
                let limit := add(base, and(shr(224, offsets), 65535))
                for { let p := add(base, shr(240, offsets)) } lt(p, limit) { p := add(p, 8) } {
                    let row := mload(p)
                    if eq(shr(224, row), key) {
                        let a := shl(byte(4, row), signextend(0, byte(5, row)))
                        let b := shl(byte(6, row), signextend(0, byte(7, row)))
                        result := add(prior, add(a, b))
                        break
                    }
                }
            }

            // Temporary scratch beyond free memory, dead on exit.
            let base := mload(64)
            let extra := add(base, 24575)
            extcodecopy(page, base, 1, 24575)
            extcodecopy(supplement, extra, 1, sub(extcodesize(supplement), 1))
            let scores := mload(base)
            // 512 per lane. Up to 15 stems + 13 and 12 skip pairs, each
            // contributing at most +/-12 per lane, cannot carry or borrow.
            let delta := 0x200802008020080200802008020080200802008020080200802008020080200
            let history := 0
            let previous := 0
            let count := 0
            let prefix := 2166136261
            fragment := iszero(iszero(invitations))
            let end := add(text.offset, text.length)
            for { let p := text.offset } lt(p, end) { p := add(p, 1) } {
                // ASCII letters and digits only. Skip punctuation before
                // entering the FNV-1a loop, including on long padded turns.
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                let c := byte(0, calldataload(p))
                if iszero(and(shr(c, alphabet), 1)) { continue }
                let start := p
                let key := 2166136261
                for {} 1 {} {
                    key := and(mul(xor(key, or(c, 32)), 16777619), 0xffffffff)
                    p := add(p, 1)
                    if eq(p, end) { break }
                    c := byte(0, calldataload(p))
                    if iszero(and(shr(c, alphabet), 1)) { break }
                }
                count := add(count, 1)
                if gt(count, 15) { break }
                if and(lt(count, 4), iszero(iszero(invitations))) {
                    prefix := and(xor(mul(prefix, 16777619), key), 0xffffffff)
                    fragment := refine(invitations, shr(1, prefix), fragment)
                }
                // First four lowercase bytes, right aligned for short words.
                // The history packs the last three stems in 32-bit slots.
                let stem := or(shr(224, calldataload(start)), 0x20202020)
                let size := sub(p, start)
                if lt(size, 4) { stem := shr(mul(8, sub(4, size)), stem) }
                delta := adjust(extra, stem, delta)
                if gt(count, 2) {
                    delta := adjust(extra, xor(mul(shr(32, history), 16777619), stem), delta)
                }
                if gt(count, 3) {
                    delta := adjust(extra, xor(mul(shr(64, history), 16777619), stem), delta)
                }
                history := or(shl(32, history), stem)
                let word := lookup(base, key)
                if iszero(word) {
                    key := 0
                    word := shr(128, mload(add(base, 32)))
                }
                scores := add(scores, unpack(word))
                switch count
                case 1 { scores := add(scores, unpack(lookup(base, xor(key, 0xbad00bad)))) }
                default {
                    if and(iszero(iszero(previous)), iszero(iszero(key))) {
                        let pair := and(xor(xor(mul(previous, 16777619), key), 0x9e3779b9), 0xffffffff)
                        scores := add(scores, unpack(lookup(base, pair)))
                    }
                }
                previous := key
            }
            if or(iszero(count), gt(count, 12)) { fragment := 0 }
            // At most 15 words + 14 pairs + 2 boundaries, each worth at
            // most 31. Training caps the intercept to prevent lane carries.
            if and(gt(count, 0), lt(count, 16)) {
                scores := add(scores, unpack(lookup(base, xor(previous, 0xdecafb03))))
                let best := add(and(scores, 1023), and(delta, 1023))
                for { let i := 1 } lt(i, 25) { i := add(i, 1) } {
                    scores := shr(10, scores)
                    delta := shr(10, delta)
                    let value := add(and(scores, 1023), and(delta, 1023))
                    if gt(value, best) {
                        best := value
                        intent := i
                    }
                }
            }
        }
    }
}
