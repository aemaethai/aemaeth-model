// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Every subject has its own small vocabulary. Each linked page holds up
/// to ten 2457-byte tables (see phrasing.py).
library Phrasing {
    function rank(address directory, uint256 subject, bytes calldata text) internal view returns (uint256 scores) {
        assembly ("memory-safe") {
            let ix := sub(subject, 1)
            let table := mload(0x40)
            extcodecopy(directory, 0, add(1, mul(20, div(ix, 10))), 20)
            extcodecopy(shr(96, mload(0)), table, add(1, mul(2457, mod(ix, 10))), 2457)
            let end := add(text.offset, text.length)
            for { let p := text.offset } lt(p, end) { p := add(p, 1) } {
                let start := p
                let key := 2166136261
                for {} lt(p, end) { p := add(p, 1) } {
                    let c := or(byte(0, calldataload(p)), 32)
                    if iszero(or(lt(sub(c, 97), 26), lt(sub(c, 48), 10))) { break }
                    key := and(mul(xor(key, c), 16777619), 0xffffffff)
                }
                if lt(sub(p, start), 3) { continue }
                let bucket := mload(add(table, shr(24, key)))
                let rows := add(table, 257)
                let until := add(rows, mul(12, byte(1, bucket)))
                for { let off := add(rows, mul(12, byte(0, bucket))) } lt(off, until) { off := add(off, 12) } {
                    let v := mload(off)
                    if eq(key, shr(224, v)) {
                        // Widen eight unsigned, zero-centered bytes into
                        // 16-bit lanes. At most 64 words of length >= 3.
                        v := and(shr(160, v), 0xffffffffffffffff)
                        v := and(or(v, shl(32, v)), 0x00000000ffffffff00000000ffffffff)
                        v := and(or(v, shl(16, v)), 0x0000ffff0000ffff0000ffff0000ffff)
                        scores := add(scores, and(or(v, shl(8, v)), 0x00ff00ff00ff00ff00ff00ff00ff00ff))
                        break
                    }
                }
            }
        }
    }

    // Tie-breaking changes the wording only; it cannot decide whether
    // the message is a request to talk, its subject, or the user's intent.
    function choose(uint256 scores, uint256 seed, uint256 used) internal pure returns (uint256 best) {
        uint256 high;
        seed %= 3;
        for (uint256 i; i < 3; ++i) {
            uint256 index = (seed + i) % 3;
            if (used & (1 << index) != 0) continue;
            uint256 score = 1 + uint256(uint16(scores >> (32 - 16 * index)));
            if (score > high) { high = score; best = index; }
        }
    }
}
