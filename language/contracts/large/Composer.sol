// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Cadence} from "./Cadence.sol";
import {Discourse} from "./Discourse.sol";
import {Exchange} from "./Exchange.sol";
import {anchored} from "./OpenTalk.sol";
import {Grounding} from "./Grounding.sol";
import {Attention} from "./Attention.sol";
import {Oracle} from "./Oracle.sol";

// The last four discussion codes and five part bits identify a neighborhood.
// The profile stays untouched. The high three bits remember the last choice.
function composing(uint256 cue) pure returns (bool) {
    return cue & 0x6080 == 0x6080 && cue & 127 >= 124 && (cue >> 8) & 31 < 21;
}

// The first 84 rows of this namespace belong to the composer. The rest
// fit 25 disclosure types with 13 possible previous moves per type.
function listening(uint256 cue) pure returns (bool) {
    return cue & 0x60fc == 0x60fc && (cue >> 8) & 31 >= 21;
}

// Cursors 0..5 are questions, 6..8 opinions, 9..11 suggestions and 12 listening.
function eventTag(uint256 role, uint256 cursor, bool follow) pure returns (uint256) {
    uint256 code = 13 * (role - 1) + cursor;
    uint256 index = 84 + (code >> 3);
    return (follow ? 0xe0fc : 0x60fc) | (index & 3) | ((index >> 2) << 8) | ((code & 7) << 253);
}

/// A word and segment decoder. The distribution for a literal depends on the
/// preceding symbols. Semantic tokens also attend to the caller and to the
/// last emitted segment. Neither the text nor a reply ID comes from a server.
contract Composer {
    address private immutable topics;
    address private immutable moves;
    address private immutable pointers;
    address private immutable language;
    address private immutable grammar;
    address private immutable identity;
    Oracle private immutable oracle;
    address private immutable anchors;
    address private immutable thoughts;
    address private immutable requests;
    address private immutable listener;
    address private immutable intentions;
    address private immutable queries;
    address private immutable keys;
    uint256 private immutable subjects;
    uint256 private immutable situations;
    uint256 private immutable lessons;

    // In composition.ACTS order.
    enum Act { Share, View, Why, Step, Example, Ask, Listen, Reconsider, Build, More, Doubt }

    struct Generation {
        bytes lexicon;
        uint256 even;
        uint256 odd;
        uint256 seed;
        uint256 prior;
        uint256 choice;
        uint256 memoryCode;
        Act act;
    }

    constructor(address conditions, address decoder, address cadence, address spans, address persona,
                address projection, address segments, address acts, address events, address patterns,
                address attention, address memoryKeys, Oracle personalVoice, uint256 ids, uint256 count, uint256 cases) {
        require(persona.code.length > 1 && persona.code.length % 20 == 1 && ids != 0 &&
                conditions.code.length > 1 && conditions.code.length % 20 == 1 && decoder.code.length == 701 &&
                events.code.length > 1 && events.code.length % 20 == 1 &&
                cadence.code.length == 561 && spans.code.length > 1 && spans.code.length % 20 == 1);
        identity = persona;
        oracle = personalVoice;
        lessons = ids;
        require(projection.code.length > 1 && projection.code.length % 20 == 1 && acts.code.length == 141 &&
                patterns.code.length > 1 && patterns.code.length % 20 == 1 &&
                count > 255 && cases > 127 && cases < 256 && count + cases < 1002 &&
                segments.code.length == 1 + 20 * ((count + cases + 16) / 17));
        anchors = projection;
        thoughts = segments;
        requests = acts;
        listener = events;
        intentions = patterns;
        require(attention.code.length >= 531 && memoryKeys.code.length == 1 + 24 * (count + cases));
        queries = attention;
        keys = memoryKeys;
        subjects = count;
        situations = cases;
        topics = conditions;
        language = decoder;
        moves = cadence;
        pointers = spans;
        address first;
        assembly ("memory-safe") {
            extcodecopy(decoder, 0, 1, 20)
            first := shr(96, mload(0))
        }
        grammar = first;
    }

    // The first 21 classes name ten-bit lessons. A challenge questions
    // the inference without retracting it. The other three classes can
    // only open a conversation after more specific readers have declined.
    function personal(bytes calldata text, uint256 cue) external view returns (uint256 topic, string memory answer) {
        // A spoken oracle turn includes its own cursor. A lesson returns
        // only a label, and a disagreement has words but no replacement tag.
        (topic, answer) = oracle.answer(text, cue);
        if (topic != 0) return (topic, answer);
        uint256 kind = Exchange.intent(identity, text);
        if (kind != 25) return ((lessons >> (10 * kind)) & 1023, "");
        Generation memory g;
        g.act = Act.Doubt;
        g.seed = uint256(keccak256(text));
        return (0, generate(g, text[:0]));
    }

    // Four attention heads per immutable page. Source words have at least
    // three bytes, so at most 64 x 255 can accumulate in each 16-bit lane.
    function attend(Generation memory g, uint256 index, bytes calldata text) private view {
        address directory = language;
        bytes memory bank = new bytes(6143);
        g.lexicon = bank;
        assembly ("memory-safe") {
            extcodecopy(directory, 0, add(21, mul(20, shr(2, index))), 20)
            let table := add(bank, 32)
            extcodecopy(shr(96, mload(0)), table, add(1, mul(6143, and(index, 3))), 6143)
            let buckets := add(table, 2052)
            let rows := add(buckets, 257)
            let mask := div(not(0), 257)
            let even := 0
            let odd := 0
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
                let b := mload(add(buckets, shr(24, key)))
                let until := add(rows, mul(22, byte(1, b)))
                for { let row := add(rows, mul(22, byte(0, b))) } lt(row, until) { row := add(row, 22) } {
                    if eq(shr(224, mload(row)), key) {
                        let v := mload(add(row, 4))
                        even := add(even, and(shr(8, v), mask))
                        odd := add(odd, and(v, mask))
                        break
                    }
                }
            }
            mstore(add(g, 32), even)
            mstore(add(g, 64), odd)
        }
    }

    // Quantized additive attention. Neutral offsets are common to all
    // candidates. Break ties with the prefix seed, never with block data.
    function pick(Generation memory g, uint256 start, uint256 count, uint256 exclude)
        private pure returns (uint256 best)
    {
        uint256 high;
        for (uint256 k; k < count; ++k) {
            uint256 token = start + ((g.seed % count + k) % count);
            if (token == exclude) continue;
            uint256 lanes = token & 1 == 0 ? g.even : g.odd;
            uint256 value = 1 + uint256(uint16(lanes >> (240 - 16 * (token >> 1))));
            if (g.prior != 0) value += uint8(g.lexicon[1728 + 18 * (g.prior - 1) + token]);
            if (value > high) { best = token; high = value; }
        }
    }

    function segment(Generation memory g, uint256 field) private pure returns (uint256) {
        uint256 start = 3 * field;
        uint256 best = pick(g, start, 3, 18);
        uint256 last = g.memoryCode;
        if (last != 0 && last < 7) {
            // Advance on another suggestion or question. A rationale or
            // worked example borrows the suggestion's learned transition.
            if ((field == 2 && last >= 4) || (field == 4 && last < 4)) best = start + last % 3;
        }
        if (field == 2 || (field == 4 && g.choice < 4)) g.choice = (field == 2 ? 4 : 1) + best % 3;
        g.prior = best + 1;
        return 96 * best;
    }

    function u16(bytes memory page, uint256 off) private pure returns (uint256 n) {
        assembly ("memory-safe") { n := shr(240, mload(add(add(page, 32), off))) }
    }

    function generate(Generation memory g, bytes calldata quote) private view returns (string memory) {
        bytes memory page = grammar.code;
        bytes memory out = new bytes(320);
        // Grammar offsets exclude the STOP byte. There are two roots per
        // speech act, followed by the 240-entry literal dictionary.
        uint256 node = 1 + u16(page, 1 + 4 * uint256(g.act) + (quote.length > 0 ? 2 : 0));
        uint256 length;
        for (uint256 i; i < 64; ++i) {
            uint256 draw = g.seed % uint8(page[node + 1]);
            uint256 p = node + 2;
            while (uint8(page[p]) <= draw) p += 4;
            uint256 token = uint8(page[p + 1]);
            if (token == 0) {
                assembly ("memory-safe") { mstore(out, length) }
                return string(out);
            }
            // A new random variate only when the distribution branches or a
            // semantic choice is made. Single-successor text is forced.
            if (token >= 240 || uint8(page[node]) > 1) {
                uint256 seed = g.seed;
                assembly ("memory-safe") {
                    mstore(0, seed)
                    mstore(32, token)
                    seed := keccak256(0, 64)
                }
                g.seed = seed;
            }
            node = 1 + u16(page, p + 2);
            if (token == 246) {
                if (length + quote.length > out.length) revert();
                assembly ("memory-safe") { calldatacopy(add(add(out, 32), length), quote.offset, quote.length) }
                length += quote.length;
                continue;
            }
            if (token == 247) {
                out[length++] = '.';
                out[length++] = ' ';
                continue;
            }
            bytes memory source;
            uint256 pos;
            if (token < 240) {
                source = page;
                pos = 1 + u16(page, 45 + 2 * token);
            } else {
                source = g.lexicon;
                pos = segment(g, token & 7);
            }
            uint256 size = uint8(source[pos]);
            if (length + size > out.length) revert();
            assembly ("memory-safe") { mcopy(add(add(out, 32), length), add(add(source, 33), pos), size) }
            if (token >= 248 && out[length] >= 'a' && out[length] <= 'z') out[length] &= 0xdf;
            length += size;
        }
        revert(); // The training graph is acyclic and measured including EOS.
    }

    function action(uint256 move, uint256 speech, uint256 last, bool follow, bool question)
        private pure returns (Act)
    {
        if (move == 5 || speech == 5) return Act.Listen;
        if (move == 10 || speech == 10) return Act.Ask;
        if (move == 3 || speech == 3) return Act.Why;
        if (speech == 11) return Act.Build;
        if (move == 11 || speech == 9 || speech == 12) return Act.Example;
        if (move == 4 || speech == 4) return Act.Step;
        if (move == 2 || speech == 2 || speech == 14) return Act.View;
        if (last == 7) return Act.Listen;
        if (move == 6 || move == 8 || (follow && (speech == 6 || speech == 8))) return Act.Reconsider;
        if (move == 1 || speech == 1) return Act.More;
        if (question) return Act.View;
        return follow ? Act.More : Act.Share;
    }

    function phrase(Generation memory g, uint256 token) private pure returns (string memory) {
        bytes memory page = g.lexicon;
        uint256 at = 96 * token;
        bytes memory out = new bytes(uint8(page[at]));
        assembly ("memory-safe") { mcopy(add(out, 32), add(add(page, 33), at), mload(out)) }
        return string(out);
    }

    function respond(Generation memory g, bytes calldata text, uint256 role, uint256 last, uint256 move)
        private view returns (string memory answer, uint256 tag)
    {
        // The first window carries six paired questions and explanations.
        // In the second, each row of three alternatives is a different move.
        bool ask = move == 10 || (move == 1 && last < 6);
        bool why = move == 3 || (move == 1 && last < 9);
        bool first = ask || (why && last < 6);
        attend(g, 84 + 2 * (role - 1) + (first ? 0 : 1), text);
        uint256 token;
        uint256 cursor = last;
        if (ask) {
            token = pick(g, 6, 6, 6 + last);
            cursor = token - 6;
        } else if (why) {
            token = last < 6 ? 12 + last : last < 9 ? last - 3 : last;
        } else if (move == 2) {
            token = pick(g, 0, 3, last >= 6 ? last - 6 : 18);
            cursor = 6 + token;
        } else if (move == 4 || move == 1) {
            token = pick(g, 6, 3, last >= 9 ? last - 3 : 18);
            cursor = 3 + token;
        } else if (move == 11) {
            if (last < 9 || last == 12) {
                // No suggestion yet. Pair one with its worked example and
                // retain the suggestion for a subsequent "why?".
                token = pick(g, 6, 3, 18);
                return (string.concat(phrase(g, token), " ", phrase(g, token + 6)),
                        eventTag(role, token + 3, true));
            }
            token = 3 + last;
        } else if (move == 5) {
            token = pick(g, 15, 3, 18);
            cursor = 12;
        } else {
            return ("", 0);
        }
        return (phrase(g, token), eventTag(role, cursor, true));
    }

    function hear(bytes calldata text, uint256 cue)
        external view returns (string memory answer, uint256 tag, uint256 start, uint256 end)
    {
        Generation memory g;
        g.seed = uint256(keccak256(text));
        uint256 previous;
        uint256 last;
        bool sharing;
        if (listening(cue)) {
            uint256 index = (((cue >> 8) & 31) << 2) + (cue & 3);
            uint256 code = ((index - 84) << 3) | (cue >> 253);
            if (code >= 25 * 13) return ("", 0, 0, 0);
            previous = 1 + code / 13;
            last = code % 13;
            uint256 family = last < 6 ? 3 : last < 9 ? 5 : last < 12 ? 1 : 4;
            uint256 move = Cadence.predict(moves, text, family);
            if (move >= 14) return ("", 0, 0, 0);
            if (last == 12) {
                // A detail, setback or success can introduce a new story.
                // Let the disclosure reader update it before acknowledging.
                sharing = move == 9 || move == 12 || move == 13;
                if (move == 1 || move == 6 || move == 7) move = 5;
                else if (move == 3) move = 2;
            }
            if (move == 1 || move == 2 || move == 3 || move == 4 || move == 5 || move == 10 || move == 11) {
                (answer, tag) = respond(g, text, previous, last, move);
                return (answer, tag, 0, 0);
            }
        }
        Exchange.Reading memory r;
        if (text.length >= 12 && text[text.length - 1] != '?')
            r = Exchange.infer(listener, text, false, false, previous);
        if (r.kind == 0) {
            if (!sharing) return ("", 0, 0, 0);
            r.kind = previous;
        }
        if (last == 12) {
            // A new detail can shift the subject, not the request to listen.
            (answer,) = respond(g, text, r.kind, last, 5);
            return (answer, eventTag(r.kind, last, previous == r.kind), 0, 0);
        }
        bool follow = previous == r.kind;
        attend(g, 84 + 2 * (r.kind - 1), text);
        // The scanner declines unsafe quotations; the second set of
        // reactions doesn't require an insertion. Avoid echoing every turn.
        bool quote = r.end > r.start + 6 && (previous == 0 || g.seed % 3 == 0);
        uint256 opening = pick(g, quote ? 0 : 3, 3, 18);
        g.prior = opening + 1;
        uint256 question = pick(g, 6, 6, follow ? 6 + last : 18);
        answer = string.concat(phrase(g, opening), " ", phrase(g, question));
        tag = eventTag(r.kind, question - 6, follow);
        if (quote) { start = r.start; end = r.end; }
    }

    // An explicit invitation can introduce a new subject before an older
    // expert takes a single noun for an instruction, a story or a lesson.
    function opening(bytes calldata text) external view returns (string memory, uint256) {
        bytes32 p = bytes32(text) | bytes32(type(uint256).max / 255 * 32);
        if (bytes18(p) != 'can we talk about ' && bytes18(p) != 'can we chat about ' &&
            bytes21(p) != 'i want to talk about ' && bytes17(p) != "let's talk about " &&
            bytes21(p) != 'what do you think of ' && bytes24(p) != 'what do you think about ' &&
            bytes23(p) != 'ask me something about ') return ("", 0);
        return Grounding.reply(text, 0, false, anchors, thoughts, requests, moves, subjects, 0);
    }

    function revisit(bytes calldata text, uint256 cue) external view returns (string memory, uint256) {
        uint256 topic = Grounding.index(cue);
        if (text.length > 256 || topic == 0 || topic > subjects + situations) return ("", 0);
        uint256 last = Grounding.proposal(Grounding.cursor(cue));
        if (last == 0) return ("", 0);
        uint256 token = Attention.next(queries, keys, topic, last == 2, text);
        if (token == 0) return ("", 0);
        Grounding.Part part = token <= 3 ? Grounding.Part(token + 4) :
            token == 4 ? Grounding.Part.Second : token == 5 ? Grounding.Part.Point : Grounding.Part.Instance;
        return (Grounding.read(thoughts, topic - 1, part), Grounding.tag(topic, part, true, true));
    }

    function situation(bytes calldata text, bool competing) external view returns (string memory, uint256) {
        return Grounding.reply(text, 0, competing, intentions, thoughts, requests, moves, situations, subjects);
    }

    function speak(bytes calldata text, uint256 cue, bool grounded) external view returns (string memory, uint256) {
        if (text.length == 0 || text.length > 256 || cue & 0xa0e0 == 0x2060) return ("", 0);
        if (anchored(cue)) {
            if (Grounding.index(cue) > subjects)
                return Grounding.reply(text, cue, false, intentions, thoughts, requests, moves, situations, subjects);
            return Grounding.reply(text, cue, false, anchors, thoughts, requests, moves, subjects, 0);
        }
        bool active = composing(cue);
        Generation memory g;
        uint256 last = active ? cue >> 253 : 0;
        uint256 move;
        if (active || (!grounded && text.length < 64)) {
            uint256 family = last == 7 ? 4 : last >= 4 ? 1 : last != 0 ? 3 : active ? 5 : 0;
            move = Cadence.predict(moves, text, family);
            if (move >= 14) return ("", 0);
        }
        uint256 subject = Discourse.predict(topics, text, !grounded, 80);
        uint256 prior = active ? 1 + (((cue >> 8) & 31) << 2) + (cue & 3) : 0;
        if (subject == 0 && !active) {
            (string memory reply, uint256 tag) =
                Grounding.reply(text, 0, grounded, anchors, thoughts, requests, moves, subjects, 0);
            if (tag != 0) return (reply, tag);
        }
        uint256 outlook;
        if (subject == 0 && !grounded && move == 0) outlook = Exchange.intent(identity, text);
        if (!active && subject == 0) {
            if (outlook <= 21 || outlook == 25) return ("", 0);
            subject = 80 + outlook - 21;
        }
        uint256 speech = Cadence.predict(moves, text, Cadence.SPEECH);
        if (speech == 0 && outlook > 21) speech = outlook == 22 ? 13 : outlook == 23 ? 4 : 11;
        Exchange.Reading memory r;
        bool checked = active && subject == 0 && move == 0 && speech == 0;
        if (checked) {
            r = Exchange.read(pointers, text, false);
            if (r.kind == 0) return ("", 0);
        }
        if (active && (move != 0 || subject == 0)) subject = prior;
        bool follow = prior == subject;
        if (!follow) last = 0;
        g.memoryCode = last;
        g.act = action(move, speech, last, follow, text[text.length - 1] == '?');
        g.seed = uint256(keccak256(text)) ^ (last << 192);
        if (last >= 4 && last <= 6 && (g.act == Act.Why || g.act == Act.Example || g.act == Act.More)) {
            g.prior = 7 + last - 4;
            g.choice = last;
        }
        uint256 index = subject - 1;
        attend(g, index, text);
        if (!checked && text.length >= 22 && (g.act == Act.Share || g.act == Act.Listen ||
            g.act == Act.Reconsider || g.act == Act.More)) r = Exchange.read(pointers, text, true);
        string memory answer = generate(g, text[r.start:r.end]);
        uint256 memoryCode = g.act == Act.Listen ? 7 : g.choice;
        uint256 next = 0x60fc | (index & 3) | ((index >> 2) << 8) | (memoryCode << 253);
        return (answer, follow ? next | 0x8000 : next);
    }
}
