// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Six dense routing scores share each lookup with a mood and five sparse
/// dialogue scores. The strongest supporting word points back into calldata.
library Current {
    struct Reading {
        uint256 kind;
        uint256 move;
        uint256 strength;
        uint256 pivot;
        uint256 count;
        bool question;
        uint256 floor;
        bool personal;
        int256 requestMargin;
    }

    function read(address dictionary, bytes calldata text, address priorPage, uint256 priorSlot)
        internal view returns (Reading memory r)
    {
        bytes memory links = dictionary.code;
        assembly ("memory-safe") {
            function page(dir, n) -> addr { addr := mload(add(add(dir, 21), mul(20, n))) }
            function lookup(dir, hash) -> row {
                let key := and(hash, 0xffffffffffff)
                let addr := page(dir, mod(shr(8, key), div(mload(dir), 20)))
                extcodecopy(addr, 0, add(33, shl(1, and(key, 255))), 4)
                let end := and(shr(224, mload(0)), 65535)
                for { let p := shr(240, mload(0)) } lt(p, end) { p := add(p, 24) } {
                    extcodecopy(addr, 0, add(1, p), 24)
                    if eq(shr(208, mload(0)), key) { row := mload(6) leave }
                }
            }
            function vote(scores, row, at) {
                let mood := add(add(scores, 6208), shl(5, and(byte(6, row), 127)))
                mstore(mood, add(mload(mood), byte(7, row)))
                for { let i := 8 } lt(i, 18) { i := add(i, 2) } {
                    let id := byte(i, row)
                    if iszero(id) { break }
                    let slot := add(scores, shl(6, id))
                    let weight := byte(add(i, 1), row)
                    mstore(slot, add(mload(slot), weight))
                    let anchor := or(shl(8, weight), at)
                    if gt(anchor, mload(add(slot, 32))) { mstore(add(slot, 32), anchor) }
                }
            }
            function scan(dir, dst, scores, start, length) {
                let end := add(start, length)
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                let prior := 14695981039346656037
                let n := 0
                let mask := div(not(0), 257)
                extcodecopy(page(dir, 0), 0, 1, 7)
                mstore(add(dst, 192), byte(6, mload(0)))
                let even := and(shr(8, mload(0)), mask)
                let odd := and(mload(0), mask)
                for { let p := start } iszero(gt(p, end)) {} {
                    let c := byte(0, calldataload(p))
                    if and(lt(p, end), iszero(and(shr(c, alphabet), 1))) {
                        if or(or(lt(c, 32), gt(c, 126)), or(eq(c, 64), or(eq(c, 60), eq(c, 62)))) { leave }
                        if eq(c, 63) { mstore(add(dst, 160), 1) }
                        p := add(p, 1)
                        continue
                    }
                    let begin := p
                    let h := 14695981039346656037
                    let word := 0
                    if lt(p, end) {
                        if eq(n, 36) { leave }
                        for {} 1 {} {
                            h := mul(xor(h, or(c, 32)), 1099511628211)
                            p := add(p, 1)
                            if eq(p, end) { break }
                            c := byte(0, calldataload(p))
                            if iszero(and(shr(c, alphabet), 1)) { break }
                        }
                        if gt(sub(p, begin), 24) { leave }
                        word := lookup(dir, h)
                        n := add(n, 1)
                    }
                    let pair := lookup(dir, xor(mul(prior, 1099511628211), h))
                    even := add(even, add(and(shr(8, word), mask), and(shr(8, pair), mask)))
                    odd := add(odd, add(and(word, mask), and(pair, mask)))
                    let at := sub(begin, start)
                    if eq(begin, end) { at := sub(length, 1) }
                    if word {
                        if and(byte(6, word), 128) { mstore(add(dst, 224), 1) }
                        vote(scores, word, at)
                    }
                    if pair { vote(scores, pair, at) }
                    prior := h
                    if eq(begin, end) { break }
                }
                if lt(n, 3) { leave }
                mstore(add(dst, 128), n)
                // At most 74 unsigned byte votes per lane; no carry.
                let best := shr(240, even)
                mstore(add(dst, 256), sub(and(shr(208, odd), 65535), best))
                let kind := 0
                for { let i := 0 } lt(i, 6) { i := add(i, 2) } {
                    let v := shr(240, even)
                    if gt(v, best) { best := v kind := i }
                    v := shr(240, odd)
                    if gt(v, best) { best := v kind := add(i, 1) }
                    even := shl(16, even)
                    odd := shl(16, odd)
                }
                if gt(kind, 1) { kind := add(kind, 19) }
                if eq(kind, 1) {
                    best := 72
                    for { let i := 2 } lt(i, 21) { i := add(i, 1) } {
                        let v := mload(add(add(scores, 6208), shl(5, i)))
                        if gt(v, best) { best := v kind := i }
                    }
                }
                mstore(dst, kind)
            }
            // Temporary 97 x (score, pointer) and 21 mood scores. Slot
            // zero is padding and the active topic never votes on its own.
            let scores := mload(64)
            calldatacopy(scores, calldatasize(), 6880)
            scan(links, r, scores, text.offset, text.length)
            if mload(add(r, 128)) {
                if priorPage {
                    extcodecopy(priorPage, 0, add(1, mul(priorSlot, 496)), 16)
                    let linksRow := mload(0)
                    for { let i := 0 } lt(i, 16) { i := add(i, 2) } {
                        let slot := add(scores, shl(6, byte(i, linksRow)))
                        if mload(slot) { mstore(slot, add(mload(slot), byte(add(i, 1), linksRow))) }
                    }
                }
                let best := 0
                let second := 0
                let winner := 0
                for { let j := 1 } lt(j, 97) { j := add(j, 1) } {
                    let v := mload(add(scores, shl(6, j)))
                    if gt(v, best) { second := best best := v winner := j continue }
                    if gt(v, second) { second := v }
                }
                mstore(add(r, 32), winner)
                mstore(add(r, 64), sub(best, shr(1, second)))
                mstore(add(r, 96), and(mload(add(add(scores, 32), shl(6, winner))), 255))
            }
        }
    }
}
