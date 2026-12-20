// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Cadence} from "./Cadence.sol";
import {threaded} from "./OpenTalk.sol";

/// The subject and the conversational act have separate projections. A
/// reaction can attend to one detail and ask about another; a short reply
/// can instead attend back to the preceding subject and suggestion.
contract Loom {
    address private immutable dictionary;
    address private immutable moves;
    uint256 private immutable first;

    constructor(address tables, address cadence) {
        uint256 n = tables.code.length;
        require(n > 401 && n % 20 == 1 && cadence.code.length == 561);
        dictionary = tables;
        moves = cadence;
        first = n / 20 - 20;
    }

    struct Reading {
        uint256 subject;
        uint256 second;
        uint256 act;
        bool question;
    }

    function read(bytes calldata text, uint256 prior) private view returns (Reading memory r) {
        bytes memory pages = dictionary.code;
        uint256 count = first;
        assembly ("memory-safe") {
            function page(dir, i) -> addr { addr := mload(add(add(dir, 21), mul(i, 20))) }
            function lookup(dir, n, hash) -> row {
                let key := and(hash, 0xffffffffffff)
                let addr := page(dir, mod(shr(8, key), n))
                extcodecopy(addr, 0, add(33, shl(1, and(key, 255))), 4)
                let end := and(shr(224, mload(0)), 65535)
                for { let p := shr(240, mload(0)) } lt(p, end) { p := add(p, 23) } {
                    extcodecopy(addr, 0, add(p, 1), 23)
                    if eq(shr(208, mload(0)), key) { row := shl(48, mload(0)) leave }
                }
            }
            // Accumulate topic evidence above the position and strength of
            // its most informative token. A word and its bigram have the
            // same position, so one word alone can't create a second focus.
            function attend(scores, row, pos) {
                for { let i := 200 } gt(i, 104) { i := sub(i, 16) } {
                    let key := and(shr(i, row), 65535)
                    if iszero(key) { break }
                    let p := add(scores, shl(5, shr(7, key)))
                    let weight := and(key, 127)
                    let v := mload(p)
                    let peak := or(shl(8, weight), pos)
                    if gt(peak, and(v, 65535)) { v := or(and(v, not(65535)), peak) }
                    mstore(p, add(v, shl(16, weight)))
                }
            }
            function boost(scores, id, amount) {
                let p := add(scores, shl(5, id))
                let cap := shr(17, mload(p))
                if gt(amount, cap) { amount := cap }
                mstore(p, add(mload(p), shl(16, amount)))
            }
            function context(dir, n, scores, priorId) {
                boost(scores, priorId, 64)
                let index := sub(priorId, 1)
                extcodecopy(page(dir, add(n, div(index, 24))), 0, add(1, mul(mod(index, 24), 1020)), 12)
                let neighbors := mload(0)
                for { let j := 0 } lt(j, 12) { j := add(j, 3) } {
                    boost(scores, shr(240, neighbors), byte(2, neighbors))
                    neighbors := shl(24, neighbors)
                }
            }
            function scan(dir, n, scores, dst, start, size) -> config {
                let end := add(start, size)
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                let prev := 14695981039346656037
                let words := 0
                extcodecopy(page(dir, 0), 0, 1, 13)
                let header := mload(0)
                let mask := div(not(0), 257)
                let even := and(shr(8, header), mask)
                let odd := and(header, mask)
                for { let p := start } iszero(gt(p, end)) {} {
                    let c := byte(0, calldataload(p))
                    if and(lt(p, end), iszero(and(shr(c, alphabet), 1))) {
                        if or(or(lt(c, 32), gt(c, 126)), or(eq(c, 64), or(eq(c, 60), eq(c, 62)))) { leave }
                        if eq(c, 63) { mstore(add(dst, 96), 1) }
                        p := add(p, 1)
                        continue
                    }
                    let h := 14695981039346656037
                    let word := 0
                    let begin := p
                    if lt(p, end) {
                        if eq(words, 36) { leave }
                        for {} 1 {} {
                            h := mul(xor(h, or(c, 32)), 1099511628211)
                            p := add(p, 1)
                            if eq(p, end) { break }
                            c := byte(0, calldataload(p))
                            if iszero(and(shr(c, alphabet), 1)) { break }
                        }
                        if gt(sub(p, begin), 24) { leave }
                        word := lookup(dir, n, h)
                        words := add(words, 1)
                    }
                    let pair := lookup(dir, n, xor(mul(prev, 1099511628211), h))
                    if word { attend(scores, word, words) }
                    if pair { attend(scores, pair, words) }
                    even := add(even, add(and(shr(8, word), mask), and(shr(8, pair), mask)))
                    odd := add(odd, add(and(word, mask), and(pair, mask)))
                    prev := h
                    if eq(begin, end) { break }
                }
                if lt(words, 2) { leave }
                if mload(add(dst, 96)) {
                    even := add(even, and(shl(32, header), mask))
                    odd := add(odd, and(shl(40, header), mask))
                }
                // Each 16-bit lane receives at most 75 unsigned bytes.
                let peak := shr(240, odd)
                let act := 1
                for { let j := 2 } lt(j, 5) { j := add(j, 1) } {
                    let v := and(shr(sub(240, mul(16, shr(1, j))), even), 65535)
                    if and(j, 1) { v := and(shr(224, odd), 65535) }
                    if gt(v, peak) { peak := v act := j }
                }
                let margin := sub(sub(peak, shr(240, even)), signextend(1, shr(152, header)))
                // Only a personal account can recover from a weak
                // invitation. Topic overlap alone can't divert a question.
                switch and(eq(act, 1), iszero(mload(add(dst, 96))))
                case 1 {
                    margin := add(margin, 24)
                    if slt(margin, sub(0, 64)) { leave }
                }
                default { if slt(margin, 0) { leave } }
                mstore(add(dst, 64), act)
                config := or(shl(8, margin), byte(10, header))
            }
            function select(scores, dst, config) {
                let best := 0
                let runner := 0
                let topic := 0
                let next := 0
                for { let j := 1 } lt(j, 481) { j := add(j, 1) } {
                    let s := mload(add(scores, shl(5, j)))
                    if gt(s, best) { runner := best next := topic best := s topic := j continue }
                    if gt(s, runner) { runner := s next := j }
                }
                let strength := sub(shr(16, best), shr(17, runner))
                let margin := sar(8, config)
                if slt(margin, 0) {
                    if or(lt(strength, 72), slt(add(margin, strength), 72)) {
                        mstore(add(dst, 64), 0)
                        leave
                    }
                }
                if lt(strength, and(config, 255)) { leave }
                mstore(dst, topic)
                // Only split the turn when two different details have
                // comparable support. Don't lose a clear primary topic.
                if and(iszero(eq(and(best, 255), and(runner, 255))), gt(mul(3, runner), mul(2, best))) {
                    mstore(add(dst, 32), next)
                }
            }
            let scratch := mload(64)
            calldatacopy(scratch, calldatasize(), 15392)
            let config := scan(pages, count, scratch, r, text.offset, text.length)
            if config {
                if prior { context(pages, count, scratch, prior) }
                select(scratch, r, config)
            }
        }
    }

    function clause(uint256 subject, uint256 column) private view returns (string memory result) {
        uint256 i = subject-1;
        uint256 page = first + i/24;
        uint256 offset = 13 + (i % 24)*1020 + column*112;
        address dir = dictionary;
        assembly ("memory-safe") {
            extcodecopy(dir, 0, add(1, mul(20, page)), 20)
            result := mload(64)
            extcodecopy(shr(96, mload(0)), add(result, 31), offset, 112)
            mstore(result, and(mload(result), 255))
            mstore(64, add(result, 160))
        }
    }

    // OpenTalk uses cursors zero through six. Its seventh cursor carries
    // 105 * 32 = 480 * 7 states without borrowing a single profile bit.
    function tag(uint256 subject, uint256 phase, bool follow) private pure returns (uint256) {
        uint256 id = (subject-1)*7 + phase;
        return (uint256(7) << 253) | (follow ? 0xe080 : 0x6080) | (1 + (id >> 5)) | ((id & 31) << 8);
    }

    function line(uint256 topic, uint256 part, uint256 phase, bool follow)
        private view returns (string memory, uint256)
    {
        return (clause(topic, part), tag(topic, phase, follow));
    }

    function react(uint256 previous, uint256 last, uint256 move)
        private view returns (string memory, uint256)
    {
        if (move == 3) {
            if (last == 2 || last == 3) return line(previous, last == 2 ? 6 : 8, last, true);
            return line(previous, 4, 5, true);
        }
        if (move == 10) return line(previous, last == 4 ? 1 : 2, last == 4 ? 0 : 4, true);
        if (move == 2) return line(previous, last == 1 ? 4 : 3, last == 1 ? 5 : 1, true);
        if (move == 1 || move == 4 || move == 11) {
            if (last == 2 && move == 11) return line(previous, 6, last, true);
            if (last == 3 && move == 11) return line(previous, 8, last, true);
            if (last == 2 || (last == 1 && move == 1)) return line(previous, 7, 3, true);
            return line(previous, 5, 2, true);
        }
        return ('', 0);
    }

    // A strong invitation without a known topic is still useful: the
    // span generator can talk about an unseen person, place or object.
    function answer(bytes calldata text, uint256 cue)
        external view returns (string memory reply, uint256 mark, bool story)
    {
        if (text.length == 0 || text.length > 256) return ('', 0, false);
        uint256 previous;
        uint256 last;
        if (threaded(cue)) {
            uint256 state = ((cue & 127)-1)*32 + ((cue >> 8) & 31);
            previous = 1 + state/7;
            last = state % 7;
            if (text.length <= 56) {
                uint256 move = Cadence.predict(moves, text, last == 2 || last == 3 ? 1 : last == 1 ? 5 : 3);
                if (move >= 14) return ('', 0, false);
                (reply, mark) = react(previous, last, move);
                if (mark != 0) return (reply, mark, false);
            }
        }
        Reading memory r = read(text, previous);
        story = !r.question && (r.act == 1 || r.act == 2);
        if (r.subject == 0 && r.act == 2) r.subject = previous;
        if (r.subject == 0) return ('', 0, story);
        (reply, mark) = compose(r, previous, last);
    }

    function compose(Reading memory r, uint256 previous, uint256 last)
        private view returns (string memory, uint256)
    {
        bool follow = r.subject == previous;
        if (r.act == 4 || (follow && r.act == 2 && last == 2)) {
            if (follow && last == 2) return line(r.subject, 7, 3, true);
            return line(r.subject, 5, 2, follow);
        }
        if (r.act == 3 || r.question) {
            if (follow && last == 1) return line(r.subject, 4, 5, true);
            return line(r.subject, 3, 1, follow);
        }
        if (follow) {
            if (last == 4) return line(previous, 3, 1, true);
            if (last == 0 || last == 6) return line(previous, 2, 4, true);
            return line(previous, 0, 6, true);
        }
        uint256 focus = r.second == 0 ? r.subject : r.second;
        return (string.concat(clause(r.subject, 0), ' ', clause(focus, 1)), tag(focus, 0, false));
    }
}
