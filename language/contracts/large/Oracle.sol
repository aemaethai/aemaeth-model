// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Cadence} from "./Cadence.sol";
import {Grounding} from "./Grounding.sol";
import {anchored, discussing} from "./OpenTalk.sol";

/// A conversation about the oracle itself. Nothing in this reader can
/// grant a wish, spend funds or retain a visitor's words between calls.
contract Oracle {
    address private immutable weights;
    address private immutable dictionary;
    address private immutable moves;

    // The five indices after intentions and before rapport have no pair of
    // proposals. Their pair bit selects the second set of five subjects.
    uint256 private constant FIRST = 1002;
    enum Part { None, Opening, Heard, Challenge, Example, Reason, Ask, View, Listen, Detail, Wonder }
    enum Tone { None, Steady, Unsure, Hurt, Mixed, Space, Listen, Repair }
    enum Change { None, Same, Easier, Harder, Gone, Back, Recall, Detail,
                  Sad, Worry, Joy, Anger, Lonely, Space, Listen, Repair }

    // The first four roots are the tentative readings in Tone order.
    // The other five are named feelings. The phase records what changed,
    // not a transcript, a time of day or a claim about a visitor's identity.
    uint256 private constant ROOTS = 9;
    uint256 private constant LISTENING = 6;
    uint256 private constant CLOSED = 64;
    uint256 private constant RETRACTED = 66;
    uint256 private constant UNNAMED = 67;

    constructor(address directory, address cadence) {
        // The last link is the fixed header and passages, not a hash shard.
        bytes memory links = directory.code;
        require(links.length == 1 + 17 * 20 && cadence.code.length == 561);
        address page;
        assembly ("memory-safe") { page := mload(add(links, mload(links))) }
        require(page.code.length > 156 + 2 * 244);
        weights = page;
        dictionary = directory;
        moves = cadence;
    }

    function classify(bytes calldata text, bool active, bool interrupting, bool checking, bool occupied, uint256 state)
        private view returns (uint256 kind, Tone tone, Change change, uint256 evidence)
    {
        if (text.length > 256) return (0, Tone.None, Change.None, 0);
        uint256 request;
        address page = weights;
        bytes memory links = dictionary.code;
        assembly ("memory-safe") {
            // Widen sixteen interleaved byte votes to independent 16-bit
            // sums. Even 36 words, 37 pairs and all three biases fit.
            function widen(x) -> v {
                let mask := 0x00ff00ff00ff00ff00ff00ff00ff00ff
                v := or(and(x, mask), shl(128, and(shr(8, x), mask)))
            }
            // Four request votes fit in one word with no high half to split.
            function four(x) -> v {
                x := and(or(x, shl(16, x)), 0x0000ffff0000ffff)
                v := and(or(x, shl(8, x)), 0x00ff00ff00ff00ff)
            }
            function spread(x) -> v {
                x := and(x, 0xffffffffffffffff)
                x := and(or(x, shl(32, x)), 0x00000000ffffffff00000000ffffffff)
                x := and(or(x, shl(16, x)), 0x0000ffff0000ffff0000ffff0000ffff)
                v := and(or(x, shl(8, x)), 0x00ff00ff00ff00ff00ff00ff00ff00ff)
            }
            // Fetch the bucket once. The first four temporary words hold
            // change votes, mode, evidence and requests. The variable-size
            // bucket follows them and is reused for the next word or pair.
            function lookup(dir, key) -> v {
                let addr := mload(add(add(dir, 21), mul(and(shr(8, key), 15), 20)))
                extcodecopy(addr, 0, add(1, shl(1, and(key, 255))), 4)
                let start := shr(240, mload(0))
                let size := sub(and(shr(224, mload(0)), 65535), start)
                if iszero(size) { leave }
                let tmp := mload(64)
                let p := add(tmp, 128)
                extcodecopy(addr, p, add(start, 1), size)
                let end := add(p, size)
                let target := shr(8, key)
                for {} lt(p, end) {} {
                    let row := mload(p)
                    // Mask off the three wide-head flags to get the payload
                    // length. Bits 2 and 0 identify the 4- and 17-byte heads.
                    let shape := byte(5, row)
                    p := add(p, 6)
                    if and(xor(shr(216, row), target), 0x7fffffffff) {
                        p := add(p, and(shape, 0x3d))
                        continue
                    }
                    if and(shape, 4) {
                        let ptr := add(tmp, 96)
                        mstore(ptr, add(mload(ptr), four(shr(224, mload(p)))))
                        p := add(p, 4)
                    }
                    if and(shape, 1) {
                        let delta := mload(p)
                        mstore(tmp, add(mload(tmp), widen(shr(120, delta))))
                        mstore(add(tmp, 64), or(mload(add(tmp, 64)), byte(0, delta)))
                        p := add(p, 17)
                    }
                    // Three optional wide heads, at most 32 bytes in total.
                    // Each 16-bit sum is < 32768, leaving bit 255 free.
                    let sums := or(mload(32), shl(255, shr(255, row)))
                    row := mload(p)
                    if and(shape, 2) { v := widen(shr(128, row)) row := shl(128, row) }
                    if and(shape, 64) { sums := add(sums, spread(shr(192, row))) row := shl(64, row) }
                    if and(shape, 128) { sums := add(sums, shl(128, spread(shr(192, row)))) }
                    mstore(32, sums)
                    leave
                }
            }
            function pair(addr, a, b) -> v {
                v := lookup(addr, and(xor(mul(a, 1099511628211), b), 0xffffffffffff))
            }
            function feeling(header, sums, question, previous, busy) -> label {
                extcodecopy(header, 0, 55, 32)
                let config := mload(0)
                let scores := add(sums, spread(shr(192, config)))
                if question { scores := add(scores, spread(shr(128, config))) }
                if previous { scores := add(scores, spread(shr(64, config))) }
                let reject := and(scores, 65535)
                let high := 0
                let next := 0
                for { let i := 1 } lt(i, 8) { i := add(i, 1) } {
                    scores := shr(16, scores)
                    let v := and(scores, 65535)
                    if gt(v, next) {
                        next := v
                        if gt(v, high) { next := high high := v label := i }
                    }
                }
                let margin := signextend(1, shr(sub(48, mul(16, previous)), config))
                if and(busy, iszero(previous)) { margin := add(margin, and(shr(16, config), 65535)) }
                if iszero(sgt(sub(high, reject), margin)) { label := 0 leave }
                // If different feelings are close, ask rather than claiming
                // to know. Never turn a boundary into another question.
                if and(lt(label, 5), lt(sub(high, next), and(config, 65535))) { label := 2 }
            }
            // The speaker can decline even while reporting a strong feeling.
            // The fourth class is only actionable after an agreed pause.
            function permission(header, question, previous, mood) -> label {
                extcodecopy(header, 0, 141, 16)
                let config := mload(0)
                let scores := add(mload(add(mload(64), 96)), four(shr(224, config)))
                if question { scores := add(scores, four(and(shr(192, config), 0xffffffff))) }
                if previous { scores := add(scores, four(and(shr(160, config), 0xffffffff))) }
                let neutral := and(scores, 65535)
                let listening := and(shr(32, scores), 65535)
                let best := 0
                for { let i := 1 } lt(i, 4) { i := add(i, 1) } {
                    scores := shr(16, scores)
                    let score := and(scores, 65535)
                    if gt(score, best) { best := score label := i }
                }
                let margin := 0
                if eq(label, 1) { margin := signextend(1, shr(144, config)) }
                if eq(label, 2) { margin := signextend(1, shr(128, config)) }
                if iszero(sgt(sub(best, neutral), margin)) { label := 0 }
                // "No questions, just listen" can score for both. Keep a
                // listening turn when both readers independently support it.
                if and(and(eq(label, 1), eq(mood, 6)), gt(listening, neutral)) { label := 2 }
            }
            function moment(header, sums, question) -> label {
                extcodecopy(header, 0, 123, 18)
                let config := mload(0)
                let scores := add(and(shr(128, sums), 0x7fffffffffffffffffffffffffffffff), spread(shr(192, config)))
                if question { scores := add(scores, spread(shr(128, config))) }
                let reject := and(scores, 65535)
                let best := 0
                for { let i := 1 } lt(i, 8) { i := add(i, 1) } {
                    scores := shr(16, scores)
                    let score := and(scores, 65535)
                    if gt(score, best) { best := score label := i }
                }
                if iszero(sgt(sub(best, reject), signextend(1, shr(112, config)))) { label := 0 }
            }
            function direction(header, question, count) -> label {
                let tmp := mload(64)
                let signals := mload(add(tmp, 64))
                let cold := eq(mload(add(tmp, 32)), 1)
                if and(cold, or(question, iszero(and(signals, 32)))) { leave }
                extcodecopy(header, 0, 87, 32)
                let scores := add(mload(tmp), widen(shr(128, mload(0))))
                if question { scores := add(scores, widen(mload(0))) }
                let reject := and(scores, 65535)
                let best := 0
                for { let i := 1 } lt(i, 16) { i := add(i, 1) } {
                    scores := shr(16, scores)
                    let v := and(scores, 65535)
                    if gt(v, best) { best := v label := i }
                }
                // A new feeling needs evidence of that specific feeling.
                // A fragment can refer back implicitly. A longer update
                // about an object needs a link to the speaker or feeling.
                let named := and(gt(label, 7), lt(label, 13))
                if and(cold, iszero(named)) { label := 0 leave }
                if and(named, iszero(and(shr(sub(label, 8), signals), 1))) { label := 0 leave }
                if and(and(gt(count, 3), lt(label, 6)), iszero(signals)) { label := 0 leave }
                extcodecopy(header, 0, add(119, shl(1, cold)), 2)
                if iszero(sgt(sub(best, reject), signextend(1, shr(240, mload(0))))) { label := 0 }
            }
            function predict(dir, header, start, end, prior, switching, previousTone, busy) -> result, mood, delta, limit {
                mstore(32, 0)
                let scores := 0
                let previous := 14695981039346656037
                let count := 0
                let question := 0
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                for { let p := start } lt(p, end) {} {
                    let c := byte(0, calldataload(p))
                    if iszero(and(shr(c, alphabet), 1)) {
                        question := or(question, eq(c, 63))
                        p := add(p, 1)
                        continue
                    }
                    if eq(count, 36) { leave }
                    count := add(count, 1)
                    let h := 14695981039346656037
                    for {} 1 {} {
                        h := mul(xor(h, or(c, 32)), 1099511628211)
                        p := add(p, 1)
                        if eq(p, end) { break }
                        c := byte(0, calldataload(p))
                        if iszero(and(shr(c, alphabet), 1)) { break }
                    }
                    let word := and(h, 0xffffffffffff)
                    scores := add(scores, add(lookup(dir, word), pair(dir, previous, word)))
                    previous := word
                }
                if iszero(count) { leave }
                scores := add(scores, pair(dir, previous, 14695981039346656037))
                let short := or(lt(count, 2), lt(sub(end, start), 7))
                if iszero(short) { mood := feeling(header, mload(32), question, previousTone, busy) }
                limit := permission(header, question, previousTone, mood)
                if short { leave }
                let cautious := or(switching, iszero(shr(255, mload(32))))
                delta := direction(header, question, count)
                let scene := moment(header, mload(32), question)
                if scene { result := add(15, scene) leave }
                extcodecopy(header, 0, 1, 54)
                scores := add(scores, widen(shr(128, mload(0))))
                if question { scores := add(scores, widen(mload(0))) }
                if prior { scores := add(scores, widen(shr(128, mload(32)))) }
                let reject := and(scores, 65535)
                let best := 0
                let ceiling := add(11, mul(5, prior))
                for { let i := 1 } lt(i, ceiling) { i := add(i, 1) } {
                    scores := shr(16, scores)
                    let v := and(scores, 65535)
                    if gt(v, best) { best := v result := i }
                }
                let margin := signextend(1, shr(sub(112, mul(16, gt(result, 10))), mload(32)))
                if and(cautious, lt(result, 11)) { margin := add(margin, and(shr(80, mload(32)), 65535)) }
                if iszero(sgt(sub(best, reject), margin)) { result := 0 }
            }
            mstore(mload(64), 0)
            // A request for space can end in a question even after an
            // urgent disclosure. Collect safety evidence on both paths.
            // Mode 1 admits only a self-report, mode 2 an update as well.
            mstore(add(mload(64), 32), add(1, iszero(iszero(state))))
            mstore(add(mload(64), 64), 0)
            mstore(add(mload(64), 96), 0)
            kind, tone, change, request := predict(links, page, text.offset, add(text.offset, text.length),
                                                   active, interrupting, checking, occupied)
            evidence := mload(add(mload(64), 64))
        }
        // An active subject already knows how to listen without losing the
        // thread. A correction needs an actual interpretation to retract.
        if (request == 1 || (request == 3 && state >= CLOSED && state < RETRACTED)) tone = Tone.Space;
        else if (request == 2 && tone != Tone.Space) tone = Tone.Listen;
        if (!checking && (tone == Tone.Repair || (occupied && tone == Tone.Listen))) tone = Tone.None;
    }

    function passage(uint256 slot) private view returns (string memory line) {
        address page = weights;
        assembly ("memory-safe") {
            extcodecopy(page, 0, add(157, shl(1, slot)), 4)
            let offset := shr(240, mload(0))
            let size := sub(and(shr(224, mload(0)), 65535), offset)
            line := mload(64)
            mstore(line, size)
            extcodecopy(page, add(line, 32), add(offset, 1), size)
            mstore(64, add(line, and(add(size, 63), not(31))))
        }
    }

    function follow(bytes calldata text, Part last, uint256 kind) private view returns (Part part) {
        // Cadence covers short fragments, even a single word like 'why'.
        // Longer contextual objections, disclosures and requests have
        // their own learned labels and should not restart the opening.
        uint256 family = last == Part.Listen || last == Part.Heard ? 4 :
            last == Part.Opening || last == Part.Ask || last == Part.Wonder ? 3 : 5;
        uint256 move = Cadence.predict(moves, text, family);
        if (move >= 14) return Part.None;
        if (move == 5) part = Part.Listen;
        else if (move == 3) part = Part.Reason;
        else if (move == 11) part = Part.Example;
        else if (move == 10 || move == 7) part = Part.Ask;
        else if (kind > 10) part = Part(kind - 9);
        else if (move == 2) {
            // A direct yes/no question about Aemaeth can ask about literal
            // capabilities, even after a figurative conversation.
            bytes8 start = bytes8(text) | 0x2020202020202020;
            if (kind == 0 && (start == "are you " || bytes7(start) == "do you " ||
                start == "can you ")) return Part.None;
            part = Part.View;
        } else if (move == 8) part = Part.Challenge;
        else if (move == 6 || move == 9 || move == 12 || move == 13) part = Part.Heard;
        else if (move == 1 || kind != 0) part = Part.Detail;
        if (part == Part.Ask && (last == Part.Heard || last == Part.Ask)) return Part.Wonder;
        if (part == Part.None || part != last) return part;
        if (last == Part.Heard) return Part.Listen;
        if (last == Part.Listen) return Part.Heard;
        if (last == Part.Detail || last == Part.Challenge) return Part.Example;
        return Part.Detail;
    }

    // Ten subject slots have four unused parts each, and index 1007
    // has all 28 parts free (14 per pair bit). Preserve the ordinary
    // subjects and the journal's follow bit across emotional updates.
    function mark(uint256 state, bool continuing) private pure returns (uint256) {
        uint256 i = state - 1;
        if (i < 40) {
            return Grounding.tag(FIRST + i % 5, Grounding.Part(11 + i / 10), continuing, i % 10 >= 5);
        }
        i -= 40;
        return Grounding.tag(FIRST + 5, Grounding.Part(1 + i % 14), continuing, i >= 14);
    }

    function readThread(uint256 cue, uint256 index) private pure returns (uint256 state, uint256 topic, Part last) {
        // Grounded topics start at one. An anchored zero and its pair
        // bit carry the two extra conversations without taking a lesson.
        if (index == 0 && anchored(cue)) {
            uint256 part = uint256(Grounding.cursor(cue));
            if (part <= uint256(Part.Wonder)) return (0, cue & 0x1000 == 0 ? 20 : 21, Part(part));
        }
        if (index >= FIRST && index <= FIRST + 5) {
            uint256 part = uint256(Grounding.cursor(cue));
            bool pair = cue & 0x1000 != 0;
            if (index == FIRST + 5) return (40 + part + (pair ? 14 : 0), 0, Part.None);
            topic = index - FIRST + 1 + (pair ? 5 : 0);
            if (part > 10) return (topic + 10 * (part - 11), 0, Part.None);
            return (0, topic, Part(part));
        }
        // Only the immediately preceding voice move counts. The profile's
        // older mood alone is not permission to reopen a conversation.
        uint256 mood = (cue >> 64) & 7;
        if (mood >= 1 && mood <= 3 && uint8(cue) == 11 + mood) {
            state = mood == 1 ? 7 : mood == 2 ? 5 : 6;
        } else if (index == 1016) state = 9; // Rapport: loneliness
    }

    function checkIn(Tone tone, uint256 state) private view returns (uint256, string memory) {
        uint256 root = state > 0 && state < CLOSED ? (state - 1) % ROOTS + 1 : 0;
        uint256 next = uint256(tone);
        uint256 variant = state == 0 ? 0 : 1;
        if (tone == Tone.Space) {
            next = CLOSED;
            if (state == CLOSED || state == CLOSED + 1) {
                variant = state == CLOSED ? 2 : 3;
                if (state == CLOSED) next++;
            }
        } else if (tone == Tone.Repair) {
            next = RETRACTED;
            if (state == RETRACTED) variant = 2;
        } else if (tone == Tone.Listen) {
            next = root == 0 ? UNNAMED : root + LISTENING * ROOTS;
            if (state == next) {
                variant = 2;
                if (root == 0) next++;
            } else if (state == UNNAMED + 1) variant = 3;
        } else if (root == next) {
            variant = state == root ? 2 : 3;
            if (state == root) next += ROOTS;
        }
        return (mark(next, state != 0), passage(100 + 4 * (uint256(tone) - 1) + variant));
    }

    function track(Change change, uint256 state) private view returns (uint256, string memory) {
        uint256 value = uint256(change);
        if (change >= Change.Sad) {
            uint256 named = value - uint256(Change.Sad);
            if (state == 0 && change == Change.Lonely)
                return (Grounding.tag(1016, Grounding.Part.Notice, false, false), passage(195));
            // Naming the same feeling again adds detail; it does not
            // undo an earlier change or a request to just listen.
            if (state != 0 && state < CLOSED && (state - 1) % ROOTS == 4 + named)
                return track(Change.Detail, state);
            return (mark(5 + named, state != 0), passage((state == 0 ? 191 : 196) + named));
        }
        if (state >= CLOSED) {
            // No inferred feeling survives a correction or a request to stop.
            uint256 slot = state == RETRACTED ? 214 : state < RETRACTED ? 215 : 213;
            return (mark(state, true), passage(slot));
        }
        uint256 root = (state - 1) % ROOTS + 1;
        uint256 phase = (state - 1) / ROOTS;
        uint256 base = 128 + (root - 1) * 7;
        if (change == Change.Recall) {
            string memory first = passage(base);
            return (mark(state, true), phase == 0 ? first : string.concat(first, passage(200 + phase)));
        }
        if (change == Change.Detail) {
            return (mark(state, true), passage(phase == LISTENING ? 216 : base + 6));
        }
        // “Still the same” can refer to the improvement just reported.
        // Do not turn it back into the initial level of distress.
        if (change == Change.Same && phase > 1) return (mark(state, true), passage(207));
        return (mark(root + value * ROOTS, true), passage(phase == value ? 206 + value : base + value));
    }

    function answer(bytes calldata text, uint256 cue) external view returns (uint256 tag, string memory) {
        uint256 index = anchored(cue) ? Grounding.index(cue) : 0;
        (uint256 state, uint256 prior, Part last) = readThread(cue, index);
        bool checking = state != 0 && index >= FIRST && index <= FIRST + 5;
        (uint256 kind, Tone tone, Change change, uint256 evidence) =
            classify(text, prior != 0, prior == 0 && discussing(cue), checking, uint16(cue) != 0, state);
        if (evidence & 128 != 0) {
            // A possible first-person emergency is not a change in the
            // previous feeling. Do not carry that inference forward.
            if (evidence & 32 != 0) return (mark(UNNAMED, state != 0), passage(217));
            return (0, "");
        }
        // Boundaries outrank changes. Leave the rapport reader's own
        // listening turn intact so it can still offer advice if asked.
        if (change >= Change.Space) {
            if (change == Change.Space || tone == Tone.None) tone = Tone(uint256(change) - 8);
            change = Change.None;
        }
        // "Bad day, no questions" is still a boundary. A repeated request
        // gets the short acknowledgement, never another joke or a probe.
        if (kind == 22) {
            if (state >= CLOSED) return checkIn(Tone.Space, state);
            return (mark(CLOSED, state != 0), passage(242));
        }
        if (index == 1016 && tone == Tone.Listen) tone = Tone.None;
        if (tone == Tone.Space || tone == Tone.Listen ||
            (tone == Tone.Repair && change < Change.Sad)) return checkIn(tone, state);
        if (state != 0 && change == Change.Recall) return track(change, state);
        if (change >= Change.Sad && (state != 0 || (tone == Tone.None && kind == 0 && !discussing(cue))))
            return track(change, state);
        if (state > 0 && state < CLOSED && change != Change.None && change < Change.Sad && kind == 0 &&
            (change != Change.Detail || (tone == Tone.None && index != 1016))) return track(change, state);
        if (state != 0 && tone == Tone.None && kind == 0 && index != 1016) {
            uint256 move = Cadence.predict(moves, text, 4);
            // A request for a reason isn't consent to reopen a closed subject.
            if (state >= CLOSED && state < RETRACTED && move == 3) return track(Change.Recall, state);
            if ((state >= UNNAMED || (state > LISTENING * ROOTS && state < CLOSED)) &&
                (move == 1 || move == 5 || move == 6 || move == 7 || move == 9 || move == 12 || move == 13)) {
                tone = Tone.Listen;
            } else if (move == 6 && (state == 2 || state == ROOTS + 2)) tone = Tone.Unsure;
            else if (move == 8 && state < CLOSED) tone = Tone.Repair;
            else if (state < CLOSED && evidence & 32 != 0 && evidence & 95 != 0 &&
                     text[text.length - 1] != '?' && (move == 1 || move == 9 || move == 0))
                return track(Change.Detail, state);
        }
        if (tone != Tone.None) return checkIn(tone, state);
        // Narrow openings share the existing shrine, horizon, goodness
        // and affection threads. An explicit wish is not a request to grant one.
        if (kind >= 16 && kind <= 19) {
            uint256 shared = kind == 16 ? 1 : kind == 17 ? 7 : kind == 18 ? 6 : 5;
            tag = Grounding.tag(FIRST + (shared-1) % 5, Grounding.Part.Notice, shared == prior, shared > 5);
            return (tag, passage(218 + kind - 16));
        }
        uint256 topic = kind == 20 || kind == 21 || (kind > 0 && kind <= 10) ? kind : prior;
        if (topic == 0) return (0, "");
        Part part = Part.Opening;
        if (topic == prior) {
            part = follow(text, last, kind > 15 ? 0 : kind);
            if (part == Part.None) return (0, "");
        }
        if (topic >= 20) {
            tag = Grounding.tag(0, Grounding.Part(uint256(part)), topic == prior, topic == 21);
            return (tag, passage(222 + (topic - 20) * 10 + uint256(part) - 1));
        }
        tag = Grounding.tag(FIRST + (topic-1) % 5, Grounding.Part(uint256(part)), topic == prior, topic > 5);
        return (tag, passage((topic - 1) * 10 + uint256(part) - 1));
    }
}
