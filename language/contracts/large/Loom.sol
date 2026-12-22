// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Attention} from "./Attention.sol";
import {Cadence} from "./Cadence.sol";
import {closingSentence, threaded, threadIndex} from "./OpenTalk.sol";

/// Read the subject, the invitation to converse, and the speaker's move
/// separately. A move can carry a conversation even without a known topic.
contract Loom {
    address private immutable dictionary;
    address private immutable moves;
    address private immutable queries;
    address private immutable keys;
    uint256 private immutable first;

    constructor(address tables, address cadence) {
        uint256 n = tables.code.length;
        require(n > 381 && n % 20 == 1 && cadence.code.length == 561);
        dictionary = tables;
        moves = cadence;
        // The final two pages retrieve earlier suggestions by position,
        // recency or a word in the actual suggestion.
        first = n / 20 - 19;
        address queryPage;
        address keyPage;
        assembly ("memory-safe") {
            extcodecopy(tables, 0, sub(n, 40), 40)
            queryPage := shr(96, mload(0))
            keyPage := shr(96, mload(20))
        }
        // Two 12-byte keys per topic, collision penalties and the two
        // codebooks for portable moves and coarse subject families.
        require(queryPage.code.length == 24576 && keyPage.code.length == 1 + 480 * 25 + (1024 + 256) * 8);
        queries = queryPage;
        keys = keyPage;
    }

    struct Reading {
        uint256 subject;
        uint256 move;
        uint256 act;
        bool question;
        uint256 focus;
        uint256 response;
        // Evidence conditional on the previous subject, before boosting
        // its score: answer (1), independent story (2), view or idea (3/4).
        uint256 context;
    }

    function read(bytes calldata text, uint256 prior) private view returns (Reading memory r) {
        bytes memory pages = dictionary.code;
        uint256 count = first;
        address penalties = keys;
        assembly ("memory-safe") {
            function page(dir, i) -> addr { addr := mload(add(add(dir, 21), mul(i, 20))) }
            function lookup(dir, n, hash) -> row {
                let key := and(hash, 0xffffffffffff)
                let addr := page(dir, mod(xor(shr(8, key), shr(36, key)), n))
                extcodecopy(addr, 0, add(49, shl(1, and(key, 255))), 4)
                let end := and(shr(224, mload(0)), 65535)
                for { let p := shr(240, mload(0)) } lt(p, end) { p := add(p, add(5, and(byte(15, mload(0)), 31))) } {
                    extcodecopy(addr, 0, add(p, 1), 36)
                    let entry := mload(4)
                    if eq(shr(216, entry), shr(8, key)) {
                        // The bucket already matched the low eight bits.
                        // Frame code, six reply nibbles and signed focus
                        // byte occupy the low 40 bits below the topic votes.
                        let suffix := or(shl(8, shr(224, mload(0))), byte(5, entry))
                        let flags := byte(11, entry)
                        let size := add(1, and(flags, 31))
                        if and(flags, 128) {
                            let code := or(shl(3, and(flags, 96)), byte(12, entry))
                            extcodecopy(page(dir, add(n, 18)), 0, add(12001, shl(3, code)), 8)
                            let votes := shr(56, and(entry, sub(shl(152, 1), 1)))
                            entry := or(and(entry, shl(160, not(0))), or(shl(96, shr(192, mload(0))), votes))
                            size := add(size, 7)
                        }
                        row := or(suffix, shl(48, and(entry, shl(mul(8, sub(32, size)), not(0)))))
                        leave
                    }
                }
            }
            // Unpack sixteen nibbles to independent lanes. Even 48 words,
            // 49 pairs and two double-weighted header rows cannot carry.
            function widen(x) -> v {
                v := and(x, 0xffffffffffffffff)
                v := and(or(v, shl(96, v)), 0xffffffff000000000000000000000000ffffffff)
                v := and(or(v, shl(48, v)), 0x000000000000ffff000000000000ffff000000000000ffff000000000000ffff)
                v := and(or(v, shl(24, v)), 0x000000ff000000ff000000ff000000ff000000ff000000ff000000ff000000ff)
                v := and(or(v, shl(12, v)), 0x000f000f000f000f000f000f000f000f000f000f000f000f000f000f000f000f)
            }
            function classify(v, header) -> move, candidate {
                let reject := and(v, 65535)
                let high := 0
                let next := 0
                for { let j := 1 } lt(j, 16) { j := add(j, 1) } {
                    v := shr(16, v)
                    let value := and(v, 65535)
                    if gt(value, next) {
                        next := value
                        if gt(value, high) { next := high high := value move := j }
                    }
                }
                // Separate margins for narratives and requests. The score
                // against handoff can be signed, the lead over peers cannot.
                candidate := move
                let request := or(lt(move, 4), gt(move, 12))
                let gap := and(shr(mul(4, request), byte(29, header)), 15)
                let offset := signextend(0, byte(add(30, request), header))
                if or(lt(sub(high, next), gap), slt(sub(high, reject), offset)) { move := 0 }
            }
            function response(v, options, question) -> result, candidate, close {
                // Double the range of the bias and question rows, as for
                // the general move head. Only the six low lanes are used.
                v := add(v, shl(1, widen(shr(168, options))))
                if question { v := add(v, shl(1, widen(shr(144, options)))) }
                let reject := and(v, 65535)
                let best := 0
                let runner := 0
                for { let i := 1 } lt(i, 6) { i := add(i, 1) } {
                    v := shr(16, v)
                    let score := and(v, 65535)
                    if gt(score, best) { runner := best best := score result := i continue }
                    if gt(score, runner) { runner := score }
                }
                if and(question, eq(result, 1)) { result := 0 leave }
                close := lt(sub(best, runner), 4)
                candidate := result
                let margin := sub(best, reject)
                let minimum := signextend(0, byte(sub(15, eq(result, 1)), options))
                if slt(margin, minimum) {
                    // Six is a tentative detail, valid only when a reply
                    // is expected. Never accept it over a clear switch.
                    let pending := signextend(0, byte(7, options))
                    result := mul(6, and(eq(result, 1), iszero(slt(margin, pending))))
                }
            }
            function attend(scores, row, book) {
                // Slot zero is unused by the one-based subject votes.
                let code := and(shr(32, row), 255)
                if code {
                    extcodecopy(book, 0, add(20193, shl(3, code)), 8)
                    mstore(scores, add(mload(scores), widen(shr(192, mload(0)))))
                }
                for { let i := 128 } gt(i, 32) { i := sub(i, 16) } {
                    let key := and(shr(i, row), 65535)
                    if iszero(key) { break }
                    let p := add(scores, shl(5, shr(7, key)))
                    mstore(p, add(mload(p), and(key, 127)))
                }
            }
            function boost(scores, id, amount) {
                let p := add(scores, shl(5, id))
                let cap := shr(1, mload(p))
                if gt(amount, cap) { amount := cap }
                mstore(p, add(mload(p), amount))
            }
            function context(dir, n, scores, priorId) {
                boost(scores, priorId, 64)
                let index := sub(priorId, 1)
                extcodecopy(page(dir, add(n, div(index, 32))), 0, add(1, shl(5, mod(index, 32))), 12)
                let neighbors := mload(0)
                for { let j := 0 } lt(j, 12) { j := add(j, 3) } {
                    boost(scores, shr(240, neighbors), byte(2, neighbors))
                    neighbors := shl(24, neighbors)
                }
            }
            function scan(dir, n, scores, dst, start, size, priorId) -> config, focus, words {
                let book := page(dir, add(n, 18))
                let ownership := 0
                focus := sub(0, 32768)
                let end := add(start, size)
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                let prev := 14695981039346656037
                extcodecopy(page(dir, 0), 0, 1, 32)
                let header := mload(0)
                let turns := shl(1, widen(shr(88, header)))
                let replies := 0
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
                        if eq(words, 48) { leave }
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
                    ownership := add(ownership, add(signextend(0, word), signextend(0, pair)))
                    if word {
                        attend(scores, word, book)
                        turns := add(turns, widen(shr(144, word)))
                        replies := add(replies, widen(shr(8, word)))
                    }
                    if pair {
                        attend(scores, pair, book)
                        turns := add(turns, widen(shr(144, pair)))
                        replies := add(replies, widen(shr(8, pair)))
                    }
                    even := add(even, add(and(shr(8, word), mask), and(shr(8, pair), mask)))
                    odd := add(odd, add(and(word, mask), and(pair, mask)))
                    prev := h
                    if eq(begin, end) { break }
                }
                if lt(words, 2) { leave }
                if mload(add(dst, 96)) {
                    even := add(even, and(shl(32, header), mask))
                    odd := add(odd, and(shl(40, header), mask))
                    turns := add(turns, shl(1, widen(shr(24, header))))
                }
                let move, role := classify(turns, header)
                mstore(add(dst, 32), move)
                extcodecopy(page(dir, 0), 0, 33, 16)
                let options := mload(0)
                let question := mload(add(dst, 96))
                // Each 16-bit lane receives at most 99 unsigned bytes.
                let peak := shr(240, odd)
                let act := 1
                for { let j := 2 } lt(j, 5) { j := add(j, 1) } {
                    let v := and(shr(sub(240, mul(16, shr(1, j))), even), 65535)
                    if and(j, 1) { v := and(shr(224, odd), 65535) }
                    if gt(v, peak) { peak := v act := j }
                }
                let reply, intent, close := response(replies, options, question)
                if priorId {
                    let support := mload(add(scores, shl(5, priorId)))
                    if and(eq(intent, 1), iszero(lt(support, 24))) { reply := 1 }
                    if and(iszero(question), and(gt(role, 3), lt(role, 13))) {
                        if and(iszero(lt(support, 48)), iszero(reply)) { reply := 1 }
                    }
                    if and(question, and(gt(intent, 2), eq(role, add(intent, 10)))) {
                        if iszero(lt(support, 64)) { reply := intent }
                    }
                    // A confident narrative reading breaks close ties only
                    // while we are actually waiting for the user's answer.
                    if and(iszero(question), lt(act, 3)) {
                        if and(iszero(lt(support, 48)), or(close, or(lt(reply, 2), eq(reply, 6)))) {
                            mstore(add(dst, 192), 1)
                        }
                        if and(lt(support, 10), and(eq(act, 1), gt(words, 18))) {
                            mstore(add(dst, 192), 2)
                        }
                    }
                    // The topic reader can corroborate a request that the
                    // portable readers mistake for a standalone question.
                    if and(gt(words, 7), and(iszero(lt(support, 80)), gt(act, 2))) {
                        if and(eq(intent, act), or(question, eq(role, add(act, 10)))) {
                            mstore(add(dst, 192), act)
                        }
                        if and(question, and(close, and(eq(act, 3), eq(intent, 5)))) {
                            mstore(add(dst, 192), 3)
                        }
                    }
                }
                mstore(add(dst, 160), reply)
                let margin := sub(sub(peak, shr(240, even)), signextend(1, shr(152, header)))
                // A specific account can recover from a weak invitation.
                // An incidental noun cannot divert a question or a command.
                let statement := iszero(mload(add(dst, 96)))
                if and(gt(words, 8), and(eq(act, 1), statement)) { margin := add(margin, 24) }
                if and(statement, and(gt(words, 8), lt(act, 3))) {
                    focus := add(ownership, signextend(0, byte(6, options)))
                }
                if and(slt(margin, 0), eq(focus, sub(0, 32768))) {
                    if or(iszero(and(eq(act, 1), statement)), slt(margin, sub(0, 64))) { leave }
                }
                mstore(add(dst, 64), act)
                config := or(shl(8, margin), byte(10, header))
            }
            function matches(band, focus, confidence, best, runner) -> ok {
                ok := and(iszero(slt(focus, signextend(0, byte(0, band)))),
                    and(iszero(slt(confidence, byte(1, band))),
                        iszero(lt(mul(sub(best, runner), 100), mul(best, byte(2, band))))))
            }
            function select(scores, dst, config, focus, words, dir, costs) {
                let best := 0
                let runner := 0
                let topic := 0
                let frames := mload(scores)
                let peak := 0
                for { let v := frames } v { v := shr(16, v) } {
                    if gt(and(v, 65535), peak) { peak := and(v, 65535) }
                }
                for { let j := 1 } lt(j, 481) { j := add(j, 1) } {
                    let s := mload(add(scores, shl(5, j)))
                    if iszero(s) { continue }
                    // Agreement with the 32-subject family adjusts, but
                    // cannot supply, the evidence for a specific subject.
                    let shift := shl(4, shr(5, sub(j, 1)))
                    let gap := sub(peak, and(shr(shift, frames), 65535))
                    let half := shr(1, s)
                    if gt(half, 32) { half := 32 }
                    if gt(gap, add(24, half)) { gap := add(24, half) }
                    let gain := sub(24, gap)
                    if sgt(gain, half) { gain := half }
                    s := add(s, gain)
                    if gt(s, best) { runner := best best := s topic := j continue }
                    if gt(s, runner) { runner := s }
                }
                let strength := sub(best, shr(1, runner))
                let floor := and(config, 255)
                if and(sgt(focus, sub(0, 32768)), iszero(lt(strength, floor))) {
                    extcodecopy(page(dir, 0), 0, 33, 6)
                    let band := mload(0)
                    let adjustment := sar(1, focus)
                    if sgt(adjustment, 48) { adjustment := 48 }
                    if slt(adjustment, sub(0, 48)) { adjustment := sub(0, 48) }
                    let confidence := add(strength, adjustment)
                    // Only the stronger band may replace a broad discussion.
                    let level := matches(shl(24, band), focus, confidence, best, runner)
                    // A competing theme needs stronger topic evidence.
                    // Match the bounded length and style terms in _focus.
                    if sgt(adjustment, 24) { adjustment := 24 }
                    if slt(adjustment, sub(0, 24)) { adjustment := sub(0, 24) }
                    let length := words
                    if lt(length, 16) { length := 16 }
                    if gt(length, 26) { length := 26 }
                    extcodecopy(costs, 0, add(11520, topic), 1)
                    let strict := sub(add(strength, adjustment), byte(0, mload(0)))
                    strict := add(strict, shl(3, sub(length, 18)))
                    if matches(band, focus, strict, best, runner) { level := 2 }
                    if level {
                        mstore(add(dst, 128), level)
                        mstore(dst, topic)
                        leave
                    }
                }
                let margin := sar(8, config)
                if slt(margin, 0) {
                    if or(or(lt(words, 9), or(iszero(eq(mload(add(dst, 64)), 1)), slt(margin, sub(0, 64)))),
                            or(lt(strength, 72), slt(add(margin, strength), 72))) {
                        mstore(add(dst, 64), 0)
                        leave
                    }
                }
                if lt(strength, floor) { leave }
                mstore(dst, topic)
            }
            let scratch := mload(64)
            calldatacopy(scratch, calldatasize(), 15392)
            let config, focus, words := scan(pages, count, scratch, r, text.offset, text.length, prior)
            if config {
                if prior { context(pages, count, scratch, prior) }
                select(scratch, r, config, focus, words, pages, penalties)
            }
        }
    }

    function clause(uint256 subject, uint256 column) private view returns (string memory result) {
        uint256 i = subject-1;
        uint256 page = first + (i >= 480 ? i-480 : column >= 10 ? 5+column : i/32);
        address dir = dictionary;
        assembly ("memory-safe") {
            extcodecopy(dir, 0, add(1, mul(20, page)), 20)
            let addr := shr(96, mload(0))
            // A role has twenty fixed slots after the 32 topic descriptors.
            let offset := add(1025, mul(112, column))
            if lt(i, 480) {
                let index := add(add(13, shl(5, mod(i, 32))), mul(column, 2))
                if gt(column, 9) { index := add(1, shl(1, i)) }
                extcodecopy(addr, 0, index, 2)
                offset := add(1, shr(240, mload(0)))
            }
            result := mload(64)
            extcodecopy(addr, add(result, 31), offset, 112)
            mstore(result, and(mload(result), 255))
            mstore(64, add(result, 160))
        }
    }

    // Cursor seven has 105 * 32 positions. The roles need only twenty
    // each, leaving 240 positions whose follow bit addresses all 480
    // subjects after the third question, without touching profile bits.
    function tag(uint256 subject, uint256 phase, bool follow) private pure returns (uint256) {
        // Phases 3..5 can never open a story. Their clear follow bits
        // encode revisiting the first of two suggestions (6), or asking
        // for a view after one (8) or both (9) have already been offered.
        uint256 id;
        if (subject > 480) {
            id = 2880 + (subject-481)*20 + phase;
        } else if (phase == 10) {
            id = 3120 + (subject-1)/2;
            follow = subject % 2 == 0;
        } else {
            if (phase >= 6) {
                follow = phase == 7;
                phase = follow ? 0 : phase == 6 ? 3 : phase - 4;
            }
            id = (subject-1)*6 + phase;
        }
        return (uint256(7) << 253) | (follow ? 0xe080 : 0x6080) | (1 + (id >> 5)) | ((id & 31) << 8);
    }

    function line(uint256 topic, uint256 part, uint256 phase, bool follow)
        private view returns (string memory, uint256)
    {
        // Slots 14..19 in a role have the same functions as topic slots 3..8.
        return (clause(topic, topic > 480 ? part + 11 : part), tag(topic, phase, follow));
    }

    function react(uint256 previous, uint256 last, uint256 move)
        private view returns (string memory, uint256)
    {
        bool known = previous <= 480;
        bool onFirst = last == 2 || (known && last == 6);
        // A view has its own explanation. After that explanation, return
        // to the suggestions instead of treating them as a fresh request.
        if (known && (last == 8 || last == 9)) {
            last -= 6;
            if (move == 2 || move == 3) return line(previous, 4, last, true);
            onFirst = last == 2;
        }
        if (move == 3) {
            if (onFirst || last == 3) return line(previous, onFirst ? 6 : 8, last, true);
            if (previous > 480 && last >= 6 && last < 10)
                return (clause(previous, last+4), tag(previous, last+4, true));
            return line(previous, 4, 0, true);
        }
        if (move == 10 || (move == 1 && previous > 480 && last >= 6 && last < 14)) {
            if (known) {
                if (last == 0) return line(previous, 2, 4, true);
                if (last == 5) return (clause(488, 6 + previous % 4), tag(previous, 7, true));
                if (last == 10) return line(previous, 11, 5, true);
                return line(previous, 10, onFirst || last == 3 ? last : 10, true);
            }
            uint256 question = last >= 6 ? 6 + (last-5) % 4 : 6;
            return (clause(previous, question), tag(previous, question, true));
        }
        if (move == 2) {
            if (known && (onFirst || last == 3)) return line(previous, 3, last == 2 ? 8 : 9, true);
            return line(previous, last == 1 ? 4 : 3, last == 1 ? 0 : 1, true);
        }
        if (move == 1 || move == 4 || move == 11) {
            if (onFirst && move == 11) return line(previous, 6, last, true);
            if (last == 3 && move == 11) return line(previous, 8, last, true);
            if (onFirst || (previous > 480 && last == 1 && move == 1)) return line(previous, 7, 3, true);
            return line(previous, 5, previous <= 480 && last == 3 ? 6 : 2, true);
        }
        return ('', 0);
    }

    // Questions and their explanations are bound positionally. Listening
    // must not silently turn into another question or a piece of advice.
    function respond(uint256 role, uint256 previous, uint256 last, uint256 seed)
        private view returns (string memory, uint256)
    {
        if (previous != 0 && previous <= 480 && last == 4 && role > 3)
            return line(previous, 9, 0, true);
        uint256 theme = 480 + role;
        string memory reaction = clause(theme, seed % 6);
        // Feedback and a request for quiet need only an acknowledgement.
        // Keep any outstanding suggestion addressable during the pause.
        if (previous != 0 && previous <= 480 && (last == 2 || last == 3 || last == 6 || last == 8 || last == 9))
            return (reaction, tag(previous, last, true));
        if (previous != 0 && (role <= 3 || last == 5))
            return (reaction, tag(previous, role == 1 ? 5 : last, true));
        // An answer to our question can add detail without changing the
        // underlying experience. Keep that perspective for the next turn.
        if (previous > 480 && role == 8 && last >= 6 && last < 14)
            return (string.concat(reaction, ' ', clause(previous, 14)), tag(previous, 1, true));
        if (previous != 0 && previous <= 480) {
            if (last == 10)
                return (string.concat(reaction, ' ', clause(previous, 11)), tag(previous, 5, true));
            if (last == 7 || last == 1)
                return (string.concat(reaction, ' ', clause(previous, 10)), tag(previous, 10, true));
            return (string.concat(reaction, ' ', clause(previous, 2)), tag(previous, 4, true));
        }
        uint256 q = 6 + ((seed >> 8) % 4);
        if (previous == theme && last >= 6 && last < 14) q = 6 + (last-5) % 4;
        return (string.concat(reaction, ' ', clause(theme, q)), tag(theme, q, previous != 0));
    }

    // A strong invitation without a known topic is still useful: the
    // span generator can talk about an unseen person, place or object.
    function answer(bytes calldata text, uint256 cue, bool competing)
        external view returns (string memory reply, uint256 mark, bool story)
    {
        if (text.length == 0 || text.length > 256) return ('', 0, false);
        uint256 previous;
        uint256 last;
        uint256 move;
        if (threaded(cue)) {
            uint256 state = threadIndex(cue);
            if (state < 2880) {
                previous = 1 + state/6;
                last = state % 6;
                if (last >= 3 && cue & 0x8000 == 0) last = last == 3 ? 6 : last + 4;
                // Phase zero with the follow bit is a completed exchange,
                // not a new opening. Don't repeat the exploratory question.
                if (last == 0 && cue & 0x8000 != 0) last = 7;
                if (last == 2 || last == 3 || last == 6 || last >= 8) {
                    uint256 recent = last >= 8 ? last - 6 : last;
                    uint256 token = Attention.next(queries, keys, previous, recent == 3, text);
                    // No example column in these topics. Only retrieve a
                    // suggestion or its own reason, and only if offered.
                    if (token == 1 || token == 2) {
                        (reply, mark) = line(previous, 4 + token, recent == 2 ? 2 : 6, true);
                        return (reply, mark, false);
                    }
                    if ((token == 4 || token == 5) && recent != 2) {
                        (reply, mark) = line(previous, 3 + token, 3, true);
                        return (reply, mark, false);
                    }
                }
            } else if (state < 3120) {
                previous = 481 + (state-2880)/20;
                last = (state-2880) % 20;
            } else {
                previous = 1 + (state-3120)*2 + ((cue >> 15) & 1);
                last = 10;
            }
            if (text.length <= 56) {
                bool advice = last == 2 || last == 3 || (previous <= 480 && last == 6);
                bool opinion = last == 1 || (previous <= 480 && (last == 8 || last == 9));
                move = Cadence.predict(moves, text, advice ? 1 : opinion ? 5 : last == 5 ? 4 : 3);
                if (move == 7 || move >= 14) return ('', 0, false);
                (reply, mark) = react(previous, last, move);
                if (mark != 0) return (reply, mark, false);
            }
        }
        Reading memory r = read(text, previous <= 480 ? previous : 0);
        // An answer without a pending thread or a subject isn't by
        // itself an invitation to improvise a story about a noun.
        story = !r.question && (r.act == 1 || (r.act == 2 && (previous != 0 || r.subject != 0)));
        if (previous == 0 && competing) {
            if (r.focus != 2) return ('', 0, false);
            // The continuation head assumes we have already spoken.
            // On an opening, defer to a broad reader for an explicit
            // closing request, not incidental words in the story.
            bytes calldata tail = closingSentence(text);
            if (tail.length < text.length) {
                uint256 action = Cadence.predict(moves, tail, 0);
                if (action == 2 || action == 4 || action == 5) return ('', 0, false);
            }
        } else if (previous != 0) {
            bool pending = previous <= 480 ? last == 0 || last == 4 || last == 10 : last >= 6 && last < 10;
            bool related = r.subject == previous || r.focus == 0;
            if (r.context == 2 && competing && r.focus != 2 && r.move != 1 && r.move < 13 &&
                (r.response < 2 || r.response == 6)) return ('', 0, false);
            bool proposed = previous <= 480 && (last == 2 || last == 3 || last == 6 || last == 8 || last == 9);
            // Declarative feedback can introduce a constraint or a new
            // preference without asking for the next suggestion. Preserve
            // the pointer for a subsequent "why" unless a new topic wins.
            bool feedback = proposed && related && r.context != 2 && r.act <= 2 &&
                (r.act != 0 || r.move >= 4) && r.move < 13 && r.response < 3 &&
                (!competing || r.move >= 4 || r.response == 1);
            // A rejected act is not evidence of a reply. Short controls
            // belong to the command reader, even during an open question.
            bool direct = text.length > 56 && !r.question && r.move != 1 && r.response != 2 && move != 5 &&
                (feedback || (pending && r.context == 1 && (related || r.focus == 1)));
            if (direct) {
                r.response = 1;
                if (r.move >= 13) r.move = 0;
            } else if (related && r.context >= 3 && r.response == 0 &&
                       (r.move == 0 || (pending && r.move == 15))) {
                r.response = r.context;
                r.move = 0;
            }
            // A pending question, a pause and a suggestion all invite
            // details. Keep feedback attached to the suggestion it concerns.
            bool receptive = pending || last == 5 || last == 2 || last == 3 || (previous <= 480 && last >= 6);
            if (r.response == 6) {
                // A weak continuation alone cannot displace a new topic.
                // A named subject or a reply to an existing proposal adds
                // independent evidence that the user is giving feedback.
                bool attached = proposed && (r.act == 2 || (r.move >= 4 && r.move <= 12));
                r.response = receptive && related && (!competing || r.subject == previous || attached) ? 1 : 0;
            }
            if (!direct && text.length > 56 && r.response < 2 && r.move < 13 && r.move != 1) {
                // A short explicit request can otherwise be drowned out by
                // a long lead-in. Never infer a new topic from the suffix.
                bytes calldata tail = closingSentence(text);
                if (tail.length < text.length || (!competing && related && r.response == 0)) {
                    uint256 action = Cadence.predict(moves, tail, 0);
                    if (action == 5) r.response = 2;
                    else if (action == 2 || action == 3 || action == 4 || action == 11) {
                        (reply, mark) = react(previous, last, action);
                        return (reply, mark, false);
                    } else if (!competing && receptive && related && !r.question &&
                               (action == 9 || action == 12 || action == 13)) r.response = 1;
                }
            }
            // If the move and continuation readers disagree, look for
            // independent support in the topic act or the closing request.
            // An explicit request can start or end a listening turn.
            if (related && r.response != 0 && (r.move == 1 || r.move >= 13)) {
                uint256 request = r.move == 1 ? 2 : r.move - 10;
                if ((request >= 3 && request == r.act) ||
                    (r.response == 1 && (request == 2 || last == 5))) r.response = request;
                else if (request != r.response && text.length > 56 && !competing) {
                    uint256 action = Cadence.predict(moves, closingSentence(text), 0);
                    if ((action == 5 && request == 2) || (action == 2 && request == 3) ||
                        (action == 4 && request == 4) || (action == 3 && request == 5)) r.response = request;
                }
            }
            if (r.response == 2) r.move = 1;
            if (related && r.response >= 3) {
                (reply, mark) = react(previous, last, r.response == 3 ? 2 : r.response == 4 ? 4 : 3);
                return (reply, mark, false);
            }
            if (r.response == 1 && (related || (receptive && r.focus == 1)) && move != 5) {
                // A concrete detail belongs to the question, even if it
                // also names a familiar broad subject.
                uint256 role = r.move >= 4 && r.move <= 12 ? r.move : 8;
                (reply, mark) = respond(role, previous, last, uint256(keccak256(text)));
                return (reply, mark, false);
            }
            if (competing && r.focus != 2 && r.move != 1 && r.move < 13 && move != 5) return ('', 0, false);
        }
        // An explicit listening request takes precedence over a passing
        // reference. A new, clearly addressed topic can still take over.
        if (previous != 0 && (r.subject == 0 || r.subject == previous || r.move == 1 || move == 5 ||
            (r.focus == 0 && (r.move >= 13 || r.move == 8 || r.act == 2)))) {
            if (move == 5 || move == 6) r.move = move - 4;
            else if (move == 8) r.move = 3;
            else if (move == 12 || move == 13) r.move = 17 - move;
            if (r.move >= 13) {
                (reply, mark) = react(previous, last, r.move == 13 ? 2 : r.move == 14 ? 4 : 3);
                return (reply, mark, false);
            }
            if (r.move == 0 && (move == 9 || story)) r.move = 8;
            // A question needs a request, not an inferred narrative tone.
            if (r.move != 0 && (r.move <= 3 || !r.question)) {
                (reply, mark) = respond(r.move, previous, last, uint256(keccak256(text)));
                return (reply, mark, false);
            }
        }
        if (r.subject != 0) {
            (reply, mark) = compose(r, previous, last);
            // A confirmed subject is more informative than a span picked
            // just because the user mentioned another person in the story.
            if (r.focus != 0) story = false;
        }
        // A pending personal question already has a reader. An answer to
        // that question isn't a new invitation just because it has a tone.
        else if (story && r.move >= 4 && r.move <= 12 && r.move != 8 &&
                 !(cue & 0xa0e0 == 0x60 && cue >> 253 != 0))
            (reply, mark) = respond(r.move, 0, 0, uint256(keccak256(text)));
    }

    function compose(Reading memory r, uint256 previous, uint256 last)
        private view returns (string memory, uint256)
    {
        bool follow = r.subject == previous;
        if (r.act == 4) {
            if (follow) return react(previous, last, 4);
            return line(r.subject, 5, 2, false);
        }
        if (r.act == 3 || r.question) {
            if (follow) return react(previous, last, 2);
            return line(r.subject, 3, 1, false);
        }
        if (follow) {
            if (last == 4) return line(previous, 9, 0, true);
            if (last == 7) return line(previous, 3, 1, true);
            return line(previous, 2, 4, true);
        }
        return (string.concat(clause(r.subject, 0), ' ', clause(r.subject, 1)), tag(r.subject, 0, false));
    }
}
