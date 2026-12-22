// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Cadence} from "./Cadence.sol";
import {Composer, eventTag, listening} from "./Composer.sol";
import {Current} from "./Current.sol";
import {Loom} from "./Loom.sol";
import {discussing, threaded} from "./OpenTalk.sol";
import {Sequence} from "./Sequence.sol";
import {TurnPolicy} from "./TurnPolicy.sol";

// Discussion theme zero has no lesson. Combine five topic bits and three
// cursor bits: 1..20 tone/role, 21..116 move, 117..125 edit, 128..247 event.
function codeOf(uint256 cue) pure returns (uint256) {
    return (cue >> 8) & 31 | ((cue >> 253) << 5);
}

function woven(uint256 cue) pure returns (bool) {
    uint256 code = codeOf(cue);
    return cue & 0x60ff == 0x6080 && ((code > 0 && code <= 125) || (code >= 128 && code <= 247));
}

// For these moves bit 15 selects the alternative, not a generic follow-up.
// The next turn can then shorten or explain the same proposal.
function currentMove(uint256 cue) pure returns (uint256) {
    uint256 code = codeOf(cue);
    return cue & 0x60ff == 0x6080 && code > 20 && code <= 116 ? code - 20 : 0;
}

contract Weave {
    address private immutable policy;
    address private immutable words;
    address private immutable layer;
    address private immutable vocabulary;
    address private immutable moves;
    uint256 private immutable threshold;
    Composer private immutable composer;
    Loom private immutable loom;
    uint256 private constant CHOOSE = 21;
    uint256 private constant DRAFT = 22;
    uint256 private constant TITLE = 23;

    constructor(address turns, address embeddings, address convolution, address clauses, address cadence,
                Composer writer, Loom reader) {
        require(turns.code.length > 1 && turns.code.length % 20 == 1 &&
                embeddings.code.length > 1 && embeddings.code.length % 20 == 1 &&
                convolution.code.length == 23553 && clauses.code.length == 201 &&
                cadence.code.length == 561);
        policy = turns;
        words = embeddings;
        layer = convolution;
        vocabulary = clauses;
        threshold = uint8(pageAt(0).code[21]);
        moves = cadence;
        composer = writer;
        loom = reader;
    }

    function pageAt(uint256 index) private view returns (address page) {
        address dir = vocabulary;
        assembly ("memory-safe") {
            extcodecopy(dir, 0, add(1, mul(index, 20)), 20)
            page := shr(96, mload(0))
        }
    }

    function lineAt(address page, uint256 at, uint256 width) private view returns (bytes memory line) {
        line = new bytes(width);
        assembly ("memory-safe") {
            extcodecopy(page, add(line, 31), at, width)
            mstore(line, and(mload(line), 255))
        }
    }

    function specific(uint256 key, uint256 column) private view returns (bytes memory) {
        return lineAt(pageAt(1 + (key - 1) / 73), 1 + 336 * ((key - 1) % 73) + 112 * column, 112);
    }

    function eventLine(uint256 code, uint256 column) private view returns (string memory) {
        uint256 i = code - 128;
        return string(lineAt(pageAt(6 + i / 60), 1 + 384 * (i % 60) + 96 * column, 96));
    }

    function state(uint256 code) private pure returns (uint256) {
        return 0x6080 | ((code & 31) << 8) | ((code >> 5) << 253);
    }

    function parts(uint256 code) private pure returns (uint256 tone, uint256 variant) {
        if (code >= 117 && code <= 125) return (CHOOSE + (code-117) / 3, (code-117) % 3);
        if (code != 0 && code <= 20) {
            // A story needs the exact referent type, but only a broad
            // feeling for a subsequent request for advice or comfort.
            return (code <= 5 ? 1 : code <= 10 ? 7 : code <= 15 ? 11 : 5, 1 + (code-1) % 5);
        }
    }

    function moveLine(uint256 move, uint256 column) private view returns (string memory) {
        uint256 i = move - 1;
        return string(lineAt(pageAt(8 + i / 48), 17 + 496 * (i % 48) + 120 * column, 120));
    }

    function revision(uint256 move, uint256 column) private view returns (string memory) {
        // The final 96 rows of the first clause page: alternate rationale,
        // short first answer, short second answer. Offset 0 is STOP.
        uint256 start = 24576 - 208*(97-move);
        if (column == 0) return string(lineAt(pageAt(0), start, 96));
        return string(lineAt(pageAt(0), start+96+56*(column-1), 56));
    }

    function separator(bytes1 c) private pure returns (bool) {
        return c == '.' || c == '!' || c == '?' || c == ',' || c == ':' || c == ';' || c == '"';
    }

    function respond(Current.Reading memory r, bytes calldata text, uint256 prior)
        private view returns (string memory, uint256)
    {
        uint256 mark = state(20 + r.move);
        if (prior == r.move) return (moveLine(r.move, 1), mark | 0x8000);
        string memory line = moveLine(r.move, 0);
        bytes memory phrase = bytes(line);
        for (uint256 j; j < phrase.length; ++j) {
            if (phrase[j] != '@') continue;
            // Quote the complete clause containing the strongest support
            // for this move. Never truncate a word to squeeze it in.
            uint256 a = r.pivot;
            uint256 b = r.pivot;
            while (a > 0 && !separator(text[a-1])) --a;
            while (b < text.length && !separator(text[b])) ++b;
            while (a < b && text[a] == ' ') ++a;
            while (b > a && text[b-1] == ' ') --b;
            if (b-a < 5 || b-a > 96) return (moveLine(r.move, 1), mark | 0x8000);
            return (fill('', phrase, string.concat('"', string(text[a:b]), '"')), mark);
        }
        return (line, mark);
    }

    function clause(bytes memory page, uint256 index) private pure returns (string memory) {
        uint256 bounds;
        assembly ("memory-safe") { bounds := shr(224, mload(add(add(page, 54), shl(1, index)))) }
        uint256 start = 1 + (bounds >> 16);
        uint256 end = 1 + uint16(bounds);
        require(end <= page.length);
        bytes memory line = new bytes(end - start);
        assembly ("memory-safe") { mcopy(add(line, 32), add(add(page, 32), start), mload(line)) }
        return string(line);
    }

    function lower(bytes calldata text) private pure returns (bytes32) {
        return bytes32(text) | bytes32(type(uint256).max / 255 * 32);
    }

    function recast(bytes calldata phrase) private pure returns (string memory) {
        bytes32 p = lower(phrase);
        if (phrase.length > 3 && bytes3(p) == 'my ') return string.concat('your ', string(phrase[3:]));
        if (phrase.length > 4 && bytes4(p) == 'our ') return string.concat('your ', string(phrase[4:]));
        if (phrase.length > 5 && bytes5(p) == 'your ') return string.concat('my ', string(phrase[5:]));
        bytes memory result = phrase;
        if (bytes4(p) == 'the ' || bytes2(p) == 'a ' || bytes3(p) == 'an ' || bytes5(p) == 'that ' ||
            bytes5(p) == 'this ' || bytes4(p) == 'her ' || bytes4(p) == 'his ' || bytes6(p) == 'their ')
            result[0] |= 0x20;
        return string(result);
    }

    function complete(bytes calldata text, Sequence.Span memory s) private pure returns (bool) {
        if (s.end <= s.start) return false;
        if (s.start != 0 && (text[s.start-1] == "'" || text[s.start-1] == '-')) return false;
        if (s.end < text.length && (text[s.end] == "'" || text[s.end] == '-')) return false;
        for (uint256 j = s.start; j < s.end; ++j) {
            bytes1 c = text[j];
            if (c == '?' || c == '!' || c == '.' || c == '"' || c == ';' || c == ':') return false;
        }
        return true;
    }

    function relate(uint256 tone, uint256 role, string memory focus, uint256 seed, uint256 key)
        private view returns (string memory)
    {
        // When the head has a more specific reading, respond to its
        // properties rather than just asking about the category of object.
        if (key != 0 && tone == 1) return fill("", specific(key, seed % 3 == 0 ? 1 : 0), focus);
        bytes memory page = pageAt(0).code;
        uint256 option = seed % 6;
        if (role == 1) {
            if (tone == 13 || tone == 14 || tone == 17) option = 4;
            else if (tone == 6 || tone == 2) option = 1;
            else if (tone == 16) option = 2;
            else if (tone == 18) option = 0;
        }
        if (role == 2 && tone == 6) option = 3;
        if (role == 3 && tone == 5) option = 3;
        if (role == 4 && tone >= 10 && tone <= 17) option = 0;
        bytes memory line = bytes(clause(page, 60 + 6*(role-1) + option));
        if (tone == 1 && role == 4) return fill('', line, focus);
        string memory lead = clause(page, 3*(tone-1) + (seed >> 32) % 3);
        return fill(string.concat(lead, " "), line, focus);
    }

    function fill(string memory lead, bytes memory line, string memory focus) private pure returns (string memory) {
        uint256 i;
        while (line[i] != '@') ++i;
        bytes memory answer = new bytes(bytes(lead).length + line.length + bytes(focus).length - 1);
        assembly ("memory-safe") {
            let start := add(answer, 32)
            mcopy(start, add(lead, 32), mload(lead))
            let p := add(start, mload(lead))
            mcopy(p, add(line, 32), i)
            p := add(p, i)
            mcopy(p, add(focus, 32), mload(focus))
            mcopy(add(p, mload(focus)), add(add(line, 33), i), sub(mload(line), add(i, 1)))
        }
        return string(answer);
    }

    function transform(uint256 task, bytes calldata text, Sequence.Span memory s, uint256 variant)
        private pure returns (string memory)
    {
        if (!complete(text, s) || s.end - s.start > 128) return '';
        bytes calldata span = text[s.start:s.end];
        bytes32 p = lower(span);
        if (task == CHOOSE) {
            uint256 split;
            for (uint256 i = 1; i + 4 < span.length; ++i) {
                if (span[i] == ' ' && bytes4(lower(span[i:])) == ' or ') {
                    if (split != 0) return '';
                    split = i;
                }
            }
            if (split == 0) return '';
            string memory a = string(span[:split]);
            string memory b = string(span[split+4:]);
            if (variant & 1 != 0) (a, b) = (b, a);
            return string.concat('My vote: "', a, '." Did you feel relieved, or were you hoping I\'d say "', b, '"?');
        }
        if (task == DRAFT) {
            if (s.start < 6) return '';
            if (bytes2(p) != 'i ' && bytes2(p) != "i'" && bytes3(p) != 'we ' && bytes3(p) != "we'") return '';
            bytes memory message = span;
            if (bytes1(p) == 'i') message[0] = 'I';
            else message[0] = variant == 1 ? bytes1('W') : bytes1('w');
            if (variant == 0) return string.concat('I\'d keep it simple: "Hey, ', string(message), '. Thanks for understanding."');
            if (variant == 1) return string.concat('Maybe: "I wanted you to hear this from me. ', string(message), '. Can we talk?"');
            return string.concat('A shorter version: "Just a heads-up: ', string(message), '."');
        }
        // Asking what something is called isn't a request to invent a name.
        if (span.length > 72 || bytes17(lower(text)) == 'what do you call ') return '';
        // Do not drop a qualification on the subject or title only the
        // first half of a longer question. Politeness and request frames
        // can follow a complete noun phrase.
        bytes32 tail = lower(text[s.end:]);
        if (text.length - s.end > 3 && bytes7(tail) != ' please' && bytes7(tail) != ' for me' &&
            bytes7(tail) != ' a name' && bytes8(tail) != ' a title' && bytes5(tail) != ' what') return '';
        for (uint256 i; i < span.length; ++i) if (span[i] == ',') return '';
        if (span.length > 7 && bytes7(lower(span[span.length-7:])) == ' please') span = span[:span.length-7];
        for (uint256 i; i + 7 < span.length; ++i) {
            if (span[i] == ' ' && bytes7(lower(span[i:])) == ' about ') {
                span = span[i+7:];
                break;
            }
        }
        string memory topic = recast(span);
        if (variant == 0) return string.concat('How about "The Secret Life of ', topic, '"? I like the hint of a second life.');
        if (variant == 1) return string.concat('"Meanwhile, Back at the Ministry of ', topic, '." Very official. Very suspicious.');
        return string.concat('I\'d go with "A Field Guide to ', topic, '." It sounds like something worth discovering.');
    }

    function follow(bytes calldata text, uint256 cue) private view returns (string memory, uint256) {
        uint256 code = codeOf(cue);
        if (code >= 128) {
            uint256 request = Cadence.predict(moves, text, 3);
            uint256 column;
            if (request == 3) column = 2;
            else if (request == 2 || request == 1 || request == 4) column = 3;
            else if (request == 10) column = 1;
            else if (request != 5) return ('', 0);
            return (eventLine(code, column), state(code) | 0x8000);
        }
        uint256 action = currentMove(cue);
        if (action != 0) {
            uint256 request = Cadence.predict(moves, text, action <= 40 ? 3 : 1);
            uint256 tag = state(code) | (cue & 0x8000);
            if (request == 3) return (cue & 0x8000 == 0 ? moveLine(action, 2) : revision(action, 0), tag);
            if (request == 10) return (moveLine(action, 3), tag);
            if (request == 5) return (moveLine(48, 0), tag);
            if (request == 1 || request == 2 || request == 4 || request == 11)
                return (moveLine(action, 1), tag | 0x8000);
            return ('', 0);
        }
        (uint256 tone, uint256 role) = parts(code);
        uint256 move = Cadence.predict(moves, text, tone >= CHOOSE ? 1 : 3);
        if (tone >= CHOOSE) {
            if (move == 3) {
                string memory why = tone == CHOOSE ? "Sometimes hearing a choice out loud tells you which one you actually wanted." :
                    tone == DRAFT ? "I'd say what you need plainly so they don't have to guess what you're asking." :
                    "I like a familiar phrase with one detail that's out of place. It makes me want to know the story.";
                return (why, state(code) | 0x8000);
            }
            if (move != 1 && move != 4 && move != 11) return ('', 0);
            string memory next = tone == CHOOSE ? "I'd try the other option if the first one didn't feel right." :
                tone == DRAFT ? "Keep the request, but drop the explanation. Let them ask if they need more." :
                "Try naming it after the smallest detail that makes it yours.";
            return (next, state(code - role + (role + 1) % (tone == CHOOSE ? 2 : 3)) | 0x8000);
        }
        if (move == 3) return (clause(pageAt(0).code, 89 + role), state(code) | 0x8000);
        if (tone == 1 && move == 5) return ("I'm listening. You can tell me the rest in your own time.", state(code) | 0x8000);
        if (move == 1 || move == 2 || move == 4 || move == 5 || move == 10 || move == 11) {
            uint256 eventId = uint8(pageAt(0).code[tone]);
            (string memory answer, uint256 tag,,) = composer.hear(text, eventTag(eventId, 0, true));
            if (tag != 0) return (answer, tag);
        }
        return ('', 0);
    }

    function answer(bytes calldata text, uint256 cue, bool competing) external view returns (string memory, uint256) {
        bool active = woven(cue);
        uint256 code = active ? codeOf(cue) : 0;
        uint256 prior = currentMove(cue);
        bytes32 opening = lower(text);
        if (text.length > 256 || listening(cue) || TurnPolicy.preference(opening) ||
            bytes12(opening) == 'my favorite ' || bytes13(opening) == 'my favourite ' ||
            bytes17(opening) == 'would you rather ') return ('', 0);
        bool inThread = threaded(cue);
        if (inThread || competing) {
            if (!inThread && (discussing(cue) || text[text.length-1] == '?')) return ('', 0);
            (string memory reply, uint256 tag,) = loom.answer(text, cue, competing);
            if (competing || tag != 0) return (reply, tag);
        }
        Current.Reading memory r;
        if (prior != 0) {
            r = Current.read(policy, text, pageAt(8 + (prior-1) / 48), (prior-1) % 48);
            if (r.move == 46 && r.strength >= r.floor)
                return (revision(prior, 1 + ((cue >> 15) & 1)), state(code) | (cue & 0x8000));
        }
        if (active && text.length <= 56) {
            (string memory reply, uint256 tag) = follow(text, cue);
            if (tag != 0) return (reply, tag);
        }
        if (!active && text.length < 24) return ('', 0);
        if (prior == 0) r = Current.read(policy, text, address(0), 0);
        if (r.count == 0) return ('', 0);
        if (r.move > 40 && r.strength >= r.floor) {
            if (prior != 0 && (r.move == 45 || r.move == 47)) return (moveLine(prior, 1), state(code) | 0x8000);
            // Short feedback only makes sense inside an existing thread.
            if (r.kind == 24 && active && r.move <= 48) return respond(r, text, prior);
            // Direct advice needs stronger support than a listening turn.
            // For activities and reflections, two strong lexical matches
            // can also rescue an otherwise weak conversational invitation.
            if (r.move > 48 && r.kind == 24 && (r.personal || r.strength >= 2*r.floor) &&
                2*r.strength >= 3*r.floor) return respond(r, text, prior);
            if (r.move > 80 && r.kind == 0 && r.requestMargin > -int256(r.floor/2) &&
                int256(r.strength) + r.requestMargin >= int256(5*r.floor/2)) return respond(r, text, prior);
        }
        (uint256 priorTone, uint256 priorRole) = parts(code);
        if (r.kind == 0 && priorTone != 0 && priorTone < CHOOSE) {
            bytes32 prefix = lower(text);
            if (bytes3(prefix) == 'he ' || bytes4(prefix) == 'she ' || bytes5(prefix) == 'they ') r.kind = 1;
        }
        // Feedback on another expert's suggestion belongs to that expert.
        // Keep edit requests and unresolved pronouns with the span reader.
        bool story;
        string memory turn;
        uint256 mark;
        if (!inThread && (r.kind < CHOOSE || r.kind > TITLE)) {
            bool otherThread = !active && discussing(cue);
            if (otherThread && Cadence.predict(moves, text, 1) != 0) return ('', 0);
            // An answer to a pending choice can contain a vivid detail.
            // Let the original reader interpret statements in its thread.
            if ((!otherThread || r.question) && (priorRole == 0 || priorRole > 2)) {
                (turn, mark, story) = loom.answer(text, cue, false);
                if (mark != 0 && !story) return (turn, mark);
            }
        }
        if (r.kind == 0 || r.kind > TITLE) {
            if (!story || r.count < 8) return (turn, mark);
            // The invitation head is independent of the event predictor.
            // Use its span, not a weakly inferred emotion or assignment.
            r.kind = 1;
            r.move = 0;
        }
        uint256 task = r.kind >= CHOOSE ? r.kind - 20 : 0;
        Sequence.Span memory s = Sequence.locate(words, layer, task == 0 ? vocabulary : address(0), text, task);
        uint256 seed = uint256(keccak256(text));
        if (task != 0) {
            if (r.kind == TITLE && s.count < 10) return ('', 0);
            uint256 choice = r.kind == CHOOSE ? seed % 2 : 0;
            string memory edited = transform(r.kind, text, s, choice);
            if (bytes(edited).length == 0) return ('', 0);
            return (edited, state(117 + 3*(r.kind - CHOOSE) + choice));
        }
        // Let short disclosures, concise questions and existing invitation
        // protocols keep their own readers. Don't assume a mood from a noun.
        if (s.question || s.count < (active ? 4 : story ? 6 : 8)) return (turn, mark);
        uint256 base = r.kind == 5 || r.kind == 10 ? 15 : r.kind >= 11 && r.kind <= 15 ? 10 :
                       r.kind >= 7 && r.kind <= 9 ? 5 : 0;
        if ((priorRole == 1 || priorRole == 2) && priorTone < CHOOSE) {
            bytes32 p = lower(text);
            string memory pronoun;
            if (bytes3(p) == 'he ') pronoun = 'he';
            else if (bytes4(p) == 'she ') pronoun = 'she';
            else if (bytes5(p) == 'they ') pronoun = 'they';
            else if (bytes3(p) == 'it ' && priorRole == 2) pronoun = 'it';
            if (bytes(pronoun).length != 0) {
                string memory next = priorRole == 2 ? ' do next?' : ' make of it?';
                return (string.concat('What did ', pronoun, next), state(base + priorRole) | 0x8000);
            }
        }
        // Keep a specific person or animal available for a later pronoun
        // instead of switching subjects on a weak signal about the mood.
        bool actor = s.role == 1 || s.role == 2;
        if (mark != 0 && !(actor && s.count >= 13 && complete(text, s))) return (turn, mark);
        if (r.move > 0 && r.move <= 40 && r.strength >= (actor ? 3*r.floor/2 : r.floor))
            return respond(r, text, prior);
        if (s.count < (active || story ? 7 : 13)) return ('', 0);
        if (s.evidence >> 8 >= threshold) {
            uint256 eventCode = 127 + uint8(s.evidence);
            return (string.concat(eventLine(eventCode, 0), ' ', eventLine(eventCode, 1)), state(eventCode));
        }
        if (!complete(text, s) || (s.role == 5 && r.kind != 5 && r.kind != 10)) return ('', 0);
        return (relate(r.kind, s.role, recast(text[s.start:s.end]), seed, s.referent), state(base + s.role));
    }

    // Bind a pronoun to the user's earlier message or edit that text again.
    function bind(bytes calldata source, bytes calldata text, uint256 before, uint256 afterCue)
        external view returns (string memory)
    {
        (uint256 tone, uint256 cursor) = parts(codeOf(afterCue));
        (uint256 prior, uint256 role) = parts(codeOf(before));
        if (tone == 0 || prior == 0) return '';
        if (tone >= CHOOSE) {
            if (prior != tone || role == cursor) return '';
            return transform(tone, source, Sequence.locate(words, layer, address(0), source, tone-20), cursor);
        }
        if (role != cursor || prior >= CHOOSE) return '';
        Sequence.Span memory subject = Sequence.locate(words, layer, address(0), source, 0);
        if (subject.role != role || !complete(source, subject)) return '';
        if (tone == 1 && subject.referent != 0 && Cadence.predict(moves, text, 3) == 3) {
            return string(specific(subject.referent, 2));
        }
        if (subject.role > 2) return '';
        bytes32 p = lower(text);
        if (bytes3(p) != 'he ' && bytes4(p) != 'she ' && bytes5(p) != 'they ' && bytes3(p) != 'it ') return '';
        return relate(tone, subject.role, recast(source[subject.start:subject.end]), uint256(keccak256(text)), 0);
    }
}
