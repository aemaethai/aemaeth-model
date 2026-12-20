// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ModelPage} from "../../../model/contracts/Pages.sol";

/// Independent second opinion for explicit factual questions. All evidence
/// is indexed by a word class or nearby pair, never by a complete prompt.
contract Rerank {
    address private immutable directory;

    constructor(bytes memory links) {
        require(links.length > 0 && links.length % 20 == 0);
        directory = address(new ModelPage(links));
    }

    function pick(bytes calldata text, uint256 topic, uint256 previous) external view returns (uint256 result) {
        if (text.length == 0 || text.length > 256 || topic >= 1024 || (topic != 0 && previous == topic)) return 0;
        bytes memory links = directory.code;
        uint256[1024] memory scores;
        assembly ("memory-safe") {
            function decline() {
                mstore(0, 0)
                return(0, 32)
            }
            function page(links_, n) -> addr {
                // Address ends at byte 21 after the length (including STOP).
                addr := mload(add(add(links_, 21), mul(n, 20)))
            }
            function bucket(links_, index, buf) -> end {
                let slot := add(index, 32)
                extcodecopy(page(links_, div(slot, 6143)), 0, add(1, mul(4, mod(slot, 6143))), 4)
                let entry := shr(224, mload(0))
                let pos := shr(10, entry)
                let size := and(entry, 1023)
                if size { extcodecopy(page(links_, div(pos, 24575)), buf, add(1, mod(pos, 24575)), size) }
                end := add(buf, size)
            }
            // Each posting contributes once. The low ten bits mark supported
            // terms, the next ten mark terms independently grounded in lesson
            // text, and bit 20 records a direct title. Score starts at bit 32.
            function vote(scores_, p, mask) {
                let end := add(add(p, 1), mul(byte(0, mload(p)), 3))
                for { p := add(p, 1) } lt(p, end) { p := add(p, 3) } {
                    let item := shr(232, mload(p))
                    let slot := add(scores_, shl(5, and(item, 1023)))
                    let old := mload(slot)
                    if iszero(old) {
                        let tail := mload(scores_)
                        mstore(tail, slot)
                        mstore(scores_, add(tail, 32))
                    }
                    let evidence := or(mask, mul(mask, and(item, 1024)))
                    evidence := or(evidence, shl(9, and(item, 2048)))
                    mstore(slot, or(evidence, add(old, shl(32, shr(16, item)))))
                }
            }
            // The query holds word count, required-term mask, total token
            // count, then at most ten distinct content words in surface order.
            function token(links_, h, query, scores_) {
                let buf := add(query, 416)
                let end := bucket(links_, and(h, 4095), buf)
                let p := buf
                for {} 1 {} {
                    if iszero(lt(p, end)) { decline() }
                    if eq(shr(192, mload(p)), h) { break }
                    p := add(add(p, 11), mul(3, byte(10, mload(p))))
                }
                let meta := and(shr(176, mload(p)), 65535)
                let count := mload(add(query, 64))
                if iszero(or(count, and(meta, 16384))) { decline() }
                if eq(count, 36) { decline() }
                mstore(add(query, 64), add(count, 1))
                let id := and(meta, 16383)
                if iszero(id) { leave }
                let n := mload(query)
                let terms := add(query, 96)
                for { let i := 0 } lt(i, n) { i := add(i, 1) } {
                    if eq(id, mload(add(terms, shl(5, i)))) { leave }
                }
                if eq(n, 10) { decline() }
                mstore(add(terms, shl(5, n)), id)
                mstore(query, add(n, 1))
                let mask := shl(n, 1)
                if and(meta, 32768) { mstore(add(query, 32), or(mask, mload(add(query, 32)))) }
                vote(scores_, add(p, 10), mask)
            }
            function scan(links_, start, length, query, scores_) {
                let end := add(start, length)
                let h := 14695981039346656037
                let active := 0
                for { let pos := start } lt(pos, end) { pos := add(pos, 1) } {
                    let c := or(byte(0, calldataload(pos)), 32)
                    if or(gt(c, 127), eq(c, 36)) { decline() }
                    if or(lt(sub(c, 97), 26), lt(sub(c, 48), 10)) {
                        h := and(mul(xor(h, c), 1099511628211), 0xffffffffffffffff)
                        active := 1
                        continue
                    }
                    if active {
                        token(links_, h, query, scores_)
                        active := 0
                        h := 14695981039346656037
                    }
                }
                if active { token(links_, h, query, scores_) }
            }
            function pairs(links_, query, scores_) {
                let n := mload(query)
                let terms := add(query, 96)
                let buf := add(query, 416)
                for { let i := 0 } lt(i, n) { i := add(i, 1) } {
                    let a := mload(add(terms, shl(5, i)))
                    for { let j := add(i, 1) } and(lt(j, n), lt(j, add(i, 6))) { j := add(j, 1) } {
                        let b := mload(add(terms, shl(5, j)))
                        let key := or(shl(16, a), b)
                        if gt(a, b) { key := or(shl(16, b), a) }
                        let index := and(shr(17, mul(key, 2654435761)), 32767)
                        let end := bucket(links_, add(4096, index), buf)
                        for { let p := buf } lt(p, end) {} {
                            if eq(shr(224, mload(p)), key) {
                                vote(scores_, add(p, 4), or(shl(i, 1), shl(j, 1)))
                                break
                            }
                            p := add(add(p, 5), mul(3, byte(4, mload(p))))
                        }
                    }
                }
            }
            function select(scores_, query, incumbent) -> winner {
                let best := 0
                let next := 0
                // Only visit topics reached by a posting, retaining ties.
                for { let p := add(scores_, 32768) } lt(p, mload(scores_)) { p := add(p, 32) } {
                    let slot := mload(p)
                    let value := shr(32, mload(slot))
                    if gt(value, best) {
                        next := best
                        best := value
                        winner := shr(5, sub(slot, scores_))
                        continue
                    }
                    if gt(value, next) { next := value }
                }
                if or(eq(winner, incumbent), lt(best, 55)) { decline() }
                let record := mload(add(scores_, shl(5, winner)))
                let n := mload(query)
                let missing := and(not(record), sub(shl(n, 1), 1))
                if and(missing, mload(add(query, 32))) { decline() }
                if eq(n, 1) {
                    if or(iszero(and(record, 1048576)), lt(best, mul(next, 2))) { decline() }
                    leave
                }
                // Both routes need at least two independently grounded
                // terms. An abstention is cheaper to resolve than a conflict.
                let grounded := and(shr(10, record), 1023)
                if iszero(and(grounded, sub(grounded, 1))) { decline() }
                if and(missing, sub(missing, 1)) { decline() }
                if iszero(incumbent) {
                    if lt(mul(best, 3), mul(next, 4)) { decline() }
                    if missing {
                        if or(lt(n, 3), lt(mul(best, 2), mul(next, 3))) { decline() }
                    }
                    leave
                }
                if or(lt(best, 78), lt(mul(best, 4), mul(next, 7))) { decline() }
                if missing {
                    if lt(n, 4) { decline() }
                    if and(iszero(and(record, 1048576)), lt(best, mul(next, 3))) { decline() }
                }
                {
                    let prior := mload(add(scores_, shl(5, incumbent)))
                    let full := eq(and(prior, 1023), sub(shl(n, 1), 1))
                    if or(missing, or(full, and(prior, 1048576))) {
                        if gt(mul(shr(32, prior), 5), mul(best, 2)) { decline() }
                    }
                }
            }

            if topic {
                extcodecopy(page(links, 0), 0, add(1, shr(3, topic)), 1)
                if iszero(and(byte(0, mload(0)), shl(and(topic, 7), 1))) { decline() }
            }
            // Slot zero holds the tail of the touched-topic list. Scratch
            // follows the list, with space for a bucket and a final word load.
            let tail := add(scores, 32768)
            mstore(scores, tail)
            let query := add(tail, 32768)
            mstore(query, 0)
            mstore(add(query, 32), 0)
            mstore(add(query, 64), 0)
            mstore(0x40, add(query, 1472))
            scan(links, text.offset, text.length, query, scores)
            if iszero(mload(query)) { decline() }
            pairs(links, query, scores)
            result := select(scores, query, topic)
        }
    }
}
