// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Sparse semantic projections and a separately fitted discussion gate.
/// Topic zero leaves the turn to the other readers.
library Discourse {
    // Four votes per row for 7- and 10-bit subjects. The denser bank
    // of 8-bit subjects stores twelve votes in a 32-byte record.
    function predict(address directory, bytes calldata text, bool alternate, uint256 classes)
        internal view returns (uint256)
    {
        return read(directory, text, alternate, classes, 0);
    }

    function priority(address directory, bytes calldata text, bool switching) internal view returns (uint256) {
        // The more permissive band is for stories, not factual questions.
        return read(directory, text, text.length > 0 && text[text.length - 1] != '?', 72, switching ? 2 : 1);
    }

    function read(address directory, bytes calldata text, bool alternate, uint256 classes, uint256 mode)
        private view returns (uint256 topic)
    {
        if (text.length < 5 || text.length > 256) return 0;
        bytes memory links = directory.code;
        uint256[] memory scores = new uint256[](classes > 255 ? 1024 : 256);
        assembly ("memory-safe") {
            // The directory and every data page start with STOP. The bucket
            // index on a page holds consecutive big-endian uint16 offsets.
            function page(dir, n) -> addr {
                addr := mload(add(add(dir, 21), mul(n, 20)))
            }
            function find(dir, key, bits, compact) -> row {
                let addr := page(dir, mod(shr(10, key), div(mload(dir), 20)))
                // The 72-theme bank adds two eight-byte decision bands:
                // opening a conversation and changing an active subject.
                extcodecopy(addr, 0, add(add(9, shl(4, compact)), shl(1, and(key, 1023))), 4)
                let first := shr(240, mload(0))
                let size := sub(and(shr(224, mload(0)), 65535), first)
                if size {
                    let p := mload(0x40)
                    extcodecopy(addr, p, add(first, 1), size)
                    let end := add(p, size)
                    let stride := shl(eq(bits, 8), 16)
                    // The 72-theme bank has at least 64 pages. Within
                    // a bucket and page, the high 32 bits are unique.
                    let skip := shl(4, compact)
                    key := shr(skip, key)
                    for {} lt(p, end) { p := add(p, stride) } {
                        let entry := mload(p)
                        if eq(shr(add(208, skip), entry), key) {
                            row := entry
                            leave
                        }
                    }
                }
            }
            // A word and an adjacent pair can each affect the gate, with
            // additional learned weights for the opening word and pair.
            function gate(row, initial, offset) -> score {
                score := signextend(0, byte(offset, row))
                if initial { score := add(score, signextend(0, byte(add(offset, 1), row))) }
            }
            function addVotes(sums, entry, bits) {
                let mask := sub(shl(bits, 1), 1)
                // After the key and two gate bytes come four or twelve
                // votes. Ignore the next record in the narrow format.
                let ballot := and(entry, shr(64, not(0)))
                if iszero(eq(bits, 8)) { ballot := shr(128, ballot) }
                for { let v := ballot } v { v := shr(16, v) } {
                    let slot := add(sums, shl(5, shr(bits, and(v, 65535))))
                    mstore(slot, add(mload(slot), and(v, mask)))
                }
            }
            function scan(dir, start, length, sums, bits, compact, offset) -> count, voice {
                let last := 0
                let key := 14695981039346656037
                let active := 0
                let end := add(start, length)
                for { let p := start } iszero(gt(p, end)) { p := add(p, 1) } {
                    let c := or(byte(0, calldataload(p)), 32)
                    if and(lt(p, end), or(lt(sub(c, 97), 26), lt(sub(c, 48), 10))) {
                        key := mul(xor(key, c), 1099511628211)
                        active := 1
                        continue
                    }
                    if active {
                        key := and(key, 0xffffffffffff)
                        let entry := find(dir, key, bits, compact)
                        voice := add(voice, gate(entry, iszero(count), offset))
                        addVotes(sums, entry, bits)
                        if count {
                            let pair := and(xor(mul(last, 1099511628211), key), 0xffffffffffff)
                            let row := find(dir, pair, bits, compact)
                            voice := add(voice, gate(row, eq(count, 1), offset))
                            addVotes(sums, row, bits)
                        }
                        count := add(count, 1)
                        if eq(count, 48) { break }
                        last := key
                        key := 14695981039346656037
                        active := 0
                    }
                }
            }
            let sums := add(scores, 32)
            let bits := sub(sub(9, gt(classes, 127)), shl(1, gt(classes, 255)))
            let n, voice := scan(links, text.offset, text.length, sums, bits, eq(classes, 72), add(4, shl(1, iszero(mode))))
            if iszero(lt(n, 3)) {
                extcodecopy(page(links, 0), 0, add(1, shl(3, mode)), 8)
                let band := mload(0)
                // Reserve the relaxed priority band for longer accounts.
                // Short social turns still need the full invitation score.
                if and(gt(mode, 0), lt(n, 9)) { alternate := 0 }
                if and(alternate, or(gt(classes, 72), slt(voice, signextend(1, shr(240, band))))) {
                    band := shl(32, band)
                }
                if iszero(slt(voice, signextend(1, shr(240, band)))) {
                    let high := 0
                    let next := 0
                    let winner := 0
                    let limit := add(classes, 1)
                    for { let i := 1 } lt(i, limit) { i := add(i, 1) } {
                        let value := mload(add(sums, shl(5, i)))
                        if gt(value, next) {
                            next := value
                            if gt(value, high) {
                                next := high
                                high := value
                                winner := i
                            }
                        }
                    }
                    let level := byte(2, band)
                    let margin := byte(3, band)
                    // Compare evidence per sqrt(length) without rounding a
                    // square root. Require a relative lead over second place.
                    if and(iszero(lt(mul(high, high), mul(n, mul(level, level)))),
                           iszero(lt(mul(sub(high, next), 100), mul(high, margin)))) {
                        topic := winner
                    }
                }
            }
        }
    }
}
