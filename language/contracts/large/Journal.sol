// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Profile} from "../../../model/contracts/Profile.sol";
import {Dialogue} from "../../../model/contracts/Dialogue.sol";
import {Pages, Weights} from "../../../model/contracts/Pages.sol";
import {Recall} from "./Recall.sol";
import {OpenTalk, anchored, discussing, discussionLabel, companionCue, threaded, threadIndex} from "./OpenTalk.sol";
import {Composer, composing, listening} from "./Composer.sol";
import {Weave, currentMove, woven} from "./Weave.sol";
import {TurnPolicy} from "./TurnPolicy.sol";
import {LessonRequests} from "./Conversation.sol";
import {Experts} from "../Experts.sol";
import {writing} from "../Imagination.sol";

interface LanguageEngine {
    function voice() external view returns (Pages);
    function study(uint256 topic, uint256 part) external view returns (string memory);
}

/// Workshop answers supersede ordinary V1 responses, but not a reset,
/// introduction or size request. Use V1's own classifier and cue pages
/// without paying for a whole discarded neural generation on this path.
contract VoiceGate {
    function classify(Pages voice, string calldata message, uint256 context)
        external view returns (string memory, uint256)
    {
        bytes memory cues = Weights.read(voice.directory().code, true);
        (uint8 topic,,, uint256 next) = Dialogue.prepare(bytes(message), context, cues);
        if (topic == Profile.FORGET) return voice.chat(message, context);
        return ("", next);
    }
}

/// Resolve memory requests and carry the private decoder cursor between turns.
/// Nothing is keyed by msg.sender or persisted to storage.
contract Journal is LessonRequests {
    error InvalidMemory();
    address private immutable classifier;
    address private immutable supplement;
    address private immutable titles;
    address private immutable contrasts;
    OpenTalk private immutable speaker;
    Composer private immutable composer;
    Weave private immutable weaver;
    VoiceGate private immutable gate = new VoiceGate();
    uint256 private immutable pairCount;
    uint256 private constant CAP = 1024;
    uint256 private constant HEADER = 160;
    uint256 private constant PROFILE = (type(uint256).max >> 3) & ~uint256(65535);
    uint256 private constant TOPICS = (1 << 80) - 1;
    uint256 private constant FIRST = 80;
    uint256 private constant QUIZ = 90;
    uint256 private constant ASIDE = 100;
    uint256 private constant STARTED = 1 << 120;
    uint256 private constant ASKED = 1 << 121;
    uint256 private constant PAUSED = 1 << 122;
    uint256 private constant INVITATION = 123;
    // One extra bit for each of eight recent lessons and the first
    // lesson. Old 1 KiB histories have all nine flags clear.
    uint256 private constant PAIRS = 127;
    uint256 private constant PAIR_TAG = 0x2080;
    // Keep track of ideas already offered on the current personal thread,
    // independent of its most recent question and any intervening lesson.
    uint256 private constant OFFERED = PAIRS + 9;

    // Last two exchanges, opening exchange, our last question, then eight
    // durable personal observations and the most recent social invitation.
    uint256 private constant QUESTION = 6;
    uint256 private constant INTEREST = 7;
    uint256 private constant GOAL = 8;
    uint256 private constant JOB = 9;
    uint256 private constant EVENT = 10;
    uint256 private constant NOTE = 11;
    uint256 private constant FOOD = 12;
    uint256 private constant MUSIC = 13;
    uint256 private constant HOBBY = 14;
    uint256 private constant STORY = 15;

    struct Book {
        uint256 cue;
        // Solvers and generated stories can borrow unused profile bits.
        // Keep a clean profile for returning to a lesson from either one.
        uint256 profile;
        uint256 path;
        bytes[16] lines;
    }

    constructor(address weights, address extra, address subjects, address links, OpenTalk voice, Composer writer,
                Weave editor, uint256 count) {
        if (weights.code.length != 24576 || extra.code.length < 2 || subjects.code.length < 2051 ||
            links.code.length < 2 || address(voice).code.length == 0 || address(writer).code.length == 0 ||
            count == 0 || count > 1024) revert InvalidMemory();
        speaker = voice;
        composer = writer;
        weaver = editor;
        classifier = weights;
        supplement = extra;
        titles = subjects;
        contrasts = links;
        pairCount = count;
    }

    function workshop(string calldata message, uint256 context) external view returns (string memory, uint256) {
        return gate.classify(LanguageEngine(msg.sender).voice(), message, context);
    }

    // These readers learned English words. Numbers alone belong to the
    // arithmetic solver, never to a conversation or a memory request.
    function verbal(bytes calldata input) private pure returns (bool found) {
        assembly ("memory-safe") {
            let end := add(input.offset, input.length)
            for { let i := input.offset } lt(i, end) { i := add(i, 1) } {
                if lt(sub(or(byte(0, calldataload(i)), 32), 97), 26) { found := 1 break }
            }
        }
    }

    function select(bytes calldata input, uint256 cue) external view returns (string memory, uint256) {
        if (!verbal(input)) return ("", 0);
        LanguageEngine decoder = LanguageEngine(msg.sender);
        // Chronology questions can mention both chains without asking
        // for a comparison. Direct disagreement preserves the old subject.
        bool eligible = !TurnPolicy.declaration(bytes32(input) | bytes32(type(uint256).max / 255 * 32), input);
        OpenTalk.Plan memory opening;
        if (eligible && (input.length >= 4 || anchored(cue))) {
            (uint256 topic, string memory response) = composer.personal(input, cue);
            if (bytes(response).length != 0) {
                if (topic != 0) return (response, topic);
                if (discussing(cue)) {
                    if (!threaded(cue) && currentMove(cue) == 0) cue |= 0x8000;
                } else if (subject(cue) == 0) cue = 0x74ff; // Standalone disagreement.
                return (response, cue);
            }
            if (topic != 0) return (decoder.study(topic, 0), lesson(topic));
            if (anchored(cue) && cue & 0x1000 != 0) {
                (string memory reply, uint256 tag) = composer.revisit(input, cue);
                if (tag != 0) return (reply, tag);
            }
            (uint256 passage, uint256 next) = speaker.reflect(input, cue);
            if (passage != 0) return (decoder.study(0, passage), next);
            // A longer turn can introduce an unrelated subject even when
            // it sounds like an answer. Keep short replies and explicit
            // listening with the current reader.
            if ((uint8(cue) < 90 || (input.length >= 24 && discussing(cue) && !listening(cue))) &&
                input.length >= 12 && !TurnPolicy.preference(bytes32(input) | bytes32(type(uint256).max / 255 * 32))) {
                opening = speaker.discussion(input, cue);
                if (opening.tag != 0) {
                    (, uint256 request) = lessonRequest(input);
                    if (request != 0) opening.tag = 0;
                }
            }
        }
        if (eligible && (input.length >= 24 || woven(cue) || threaded(cue))) {
            (string memory line, uint256 mark) = weaver.answer(input, cue, opening.tag != 0);
            if (mark != 0) return (line, mark);
        }
        if (opening.tag != 0) return render(input, opening);
        uint256 state;
        if (cue & PAIR_TAG == PAIR_TAG && !discussing(cue)) {
            uint256 previous = subject(cue) - 1024;
            if (previous >= pairCount) revert InvalidMemory();
            state = 1 + 4 * previous + ((cue >> 5) & 3);
        }
        uint256 code = speaker.compare(contrasts, input, state);
        if (code == 0) {
            // Let an established conversation answer a follow-up before
            // the writing expert interprets a figurative phrase as fiction.
            bool active = companionCue(cue);
            if (!active && (input.length < 12 || discussing(cue) || subject(cue) != 0 ||
                cue & 0xa0e0 == 0x2060 || uint8(cue) >= 90)) return ("", 0);
            if (!eligible) return ("", 0);
            (, uint256 mode) = lessonRequest(input);
            if (mode != 0) return ("", 0);
            if (!active) {
                (string memory opening, uint256 stateTag) = composer.opening(input);
                if (stateTag != 0) return (opening, stateTag);
            }
            (uint256 label, uint256 tag) = speaker.companion(input, cue);
            if (label == 0) return ("", 0);
            return (decoder.study(0, label), tag);
        }
        uint256 index = (code - 1) >> 2;
        uint256 kind = (code - 1) & 3;
        if (index >= pairCount) revert InvalidMemory();
        return (decoder.study(1024 + index, kind), lesson(1024 + index) | (kind << 5));
    }

    // Only a learned slot can copy text. Its bounds refer to this caller's
    // original calldata, not the normalized words or a previous speaker.
    function insert(bytes memory clause, bytes calldata span) private pure returns (bytes memory out) {
        uint256 at;
        while (at < clause.length && clause[at] != '@') ++at;
        if (at == clause.length) revert InvalidMemory();
        out = new bytes(clause.length + span.length - 1);
        assembly ("memory-safe") {
            let dst := add(out, 32)
            let src := add(clause, 32)
            mcopy(dst, src, at)
            calldatacopy(add(dst, at), span.offset, span.length)
            mcopy(add(add(dst, at), span.length), add(add(src, at), 1), sub(mload(clause), add(at, 1)))
        }
    }

    function talk(bytes calldata input, uint256 cue, bool grounded) external view returns (string memory, uint256) {
        if (!verbal(input)) return ("", 0);
        bool active = composing(cue) || anchored(cue);
        if (active) {
            (string memory text, uint256 state) = composer.speak(input, cue, grounded);
            if (state != 0) return (text, state);
        }
        OpenTalk.Plan memory p = speaker.plan(input, cue, grounded);
        // Prefer precise existing threads. Before a generic invitation
        // or an abstention, try composing a source-conditioned answer.
        uint256 kind = p.tag & 127;
        bool broad = p.tag == 0 || kind == 105 || (kind >= 73 && kind <= 80);
        // On an unfamiliar subject a new detail can be more informative
        // than the previous theme. A specific request keeps its own reader.
        if (listening(cue) || (broad && !active && !companionCue(cue) && input.length >= 12 &&
            input[input.length - 1] != '?' && !TurnPolicy.preference(bytes32(input) | bytes32(type(uint256).max / 255 * 32)))) {
            (string memory text, uint256 state, uint256 start, uint256 end) = composer.hear(input, cue);
            if (state != 0) {
                if (end != 0) text = string(insert(bytes(text), input[start:end]));
                return (text, state);
            }
        }
        // Only replace a generic invitation here, never a specific topic.
        // No plan means the voice and lesson readers still have a turn.
        if (broad && p.tag != 0 && !active && !companionCue(cue) && input.length >= 16 &&
            !TurnPolicy.preference(bytes32(input) | bytes32(type(uint256).max / 255 * 32))) {
            (string memory text, uint256 state) = composer.situation(input, true);
            if (state != 0) return (text, state);
        }
        if (!active && (p.tag == 0 || (!discussing(cue) && broad))) {
            // A topic switch needs stronger evidence than a fresh opening.
            bool competing = grounded || p.tag != 0 || subject(cue) != 0 || discussing(cue);
            (string memory text, uint256 state) = composer.speak(input, cue, competing);
            if (state != 0) return (text, state);
        }
        if (p.tag == 0) return ("", 0);
        return render(input, p);
    }

    function render(bytes calldata input, OpenTalk.Plan memory p) private view returns (string memory, uint256) {
        LanguageEngine decoder = LanguageEngine(msg.sender);
        string memory lead;
        if (p.first != 0) lead = decoder.study(0, p.first);
        if (p.second == 0) return (lead, p.tag);
        bytes memory next = bytes(decoder.study(0, p.second));
        if (p.end != 0) next = insert(next, input[p.start:p.end]);
        if (p.first == 0) return (string(next), p.tag);
        return (string.concat(lead, " ", string(next)), p.tag);
    }

    // The relaxed reader can fill a gap, but must not spend the gas that
    // V1 needs to deliver a personal response or preempt a confirmation.
    function clarify(Experts expert, bytes calldata input, uint256 hint, uint256 next)
        external view returns (string memory, uint256)
    {
        if (uint16(hint) == 0 && input.length >= 16 && verbal(input)) {
            (string memory text, uint256 tag) = composer.situation(input, false);
            if (tag != 0) return (text, (next & PROFILE) | tag);
        }
        return (expert.clarify(input, hint), (next & ~uint256(65535)) | 0x2000 | lesson(uint16(hint)));
    }

    function frame(bytes calldata input) external pure returns (uint256 start, uint256 end, uint256 mode) {
        bytes calldata part;
        (part, mode) = lessonRequest(input);
        assembly ("memory-safe") { start := sub(part.offset, input.offset) }
        end = start + part.length;
    }

    // A versioned checksum detects truncation and accidental corruption.
    // It is NOT authentication. Context and quotes are controlled by the caller.
    function open(bytes calldata data) private pure returns (Book memory b) {
        if (data.length == 0) return b;
        if (data.length < HEADER || data.length > CAP ||
            bytes32(data) != (keccak256(data[32:]) ^ bytes32("Aemaeth/chat/1"))) revert InvalidMemory();
        b.cue = uint256(bytes32(data[32:]));
        b.profile = uint256(bytes32(data[64:]));
        b.path = uint256(bytes32(data[96:]));
        uint256 waiting = (b.path >> INVITATION) & 15;
        if (b.profile & ~PROFILE != 0 || b.path >> (OFFERED + 3) != 0 ||
            waiting > HOBBY || (waiting != 0 && waiting < INTEREST))
            revert InvalidMemory();
        uint256 sizes = uint256(bytes32(data[128:]));
        uint256 pos = HEADER;
        for (uint256 i; i < 16; ++i) {
            uint256 n = uint16(sizes);
            sizes >>= 16;
            if (pos + n > data.length) revert InvalidMemory();
            if (n != 0) b.lines[i] = data[pos:pos+n];
            pos += n;
        }
        if (pos != data.length) revert InvalidMemory();
    }

    // Reserve a useful prefix for each occupied slot before distributing
    // the remaining space in recency order. Never cut a UTF-8 sequence.
    function seal(Book memory b) private pure returns (bytes memory out) {
        uint256 spare = CAP - HEADER;
        for (uint256 i; i < 16; ++i) {
            uint256 n = b.lines[i].length;
            spare -= n < 32 ? n : 32;
        }
        out = new bytes(CAP);
        uint256 pos = HEADER;
        uint256 sizes;
        for (uint256 i; i < 16; ++i) {
            bytes memory text = b.lines[i];
            uint256 n = text.length;
            if (n == 0) continue;
            bool clip = n > spare + 32;
            if (clip) {
                n = spare + 29;
                while (n != 0 && uint8(text[n]) & 192 == 128) --n;
            }
            assembly ("memory-safe") { mcopy(add(add(out, 32), pos), add(text, 32), n) }
            pos += n;
            if (clip) {
                out[pos++] = '.';
                out[pos++] = '.';
                out[pos++] = '.';
                n += 3;
            }
            if (n > 32) spare -= n - 32;
            sizes |= n << (16*i);
        }
        assembly ("memory-safe") {
            mstore(out, pos)
            mstore(add(out, 64), mload(b))
            mstore(add(out, 96), mload(add(b, 32)))
            mstore(add(out, 128), mload(add(b, 64)))
            mstore(add(out, 160), sizes)
            mstore(add(out, 32), xor(keccak256(add(out, 64), sub(pos, 32)), "Aemaeth/chat/1"))
        }
    }

    function subject(uint256 cue) private pure returns (uint256) {
        if (discussing(cue) || (cue & 0xa0e0 != 0x60 && cue & 0x80 == 0)) return 0;
        uint256 id = ((cue >> 8) & 31) * 32 + (cue & 31);
        return cue & PAIR_TAG == PAIR_TAG ? 1024 + id : id;
    }

    function lesson(uint256 id) private pure returns (uint256) {
        return (((id >> 5) & 31) << 8) | (id >= 1024 ? PAIR_TAG : 96) | (id & 31);
    }

    function topicAt(uint256 path, uint256 i) private pure returns (uint256) {
        return ((path >> (10*i)) & 1023) | (((path >> (PAIRS+i)) & 1) << 10);
    }

    function visit(Book memory b, uint256 id) private pure {
        if (id < 2) return;
        uint256 flag = id >> 10;
        if (topicAt(b.path, 0) == 0) b.path |= ((id & 1023) << FIRST) | (flag << (PAIRS+8));
        b.path &= ~PAUSED;
        if (id == topicAt(b.path, 0)) return;
        uint256 flags = (((b.path >> PAIRS) << 1) | flag) & 255;
        b.path = (b.path & ~(TOPICS | (uint256(255) << PAIRS))) |
            ((b.path << 10) & TOPICS) | (id & 1023) | (flags << PAIRS);
    }

    function title(uint256 id) private view returns (string memory) {
        if (id >= 1024) return LanguageEngine(msg.sender).study(id, 4);
        address page = titles;
        uint256 bounds;
        assembly ("memory-safe") {
            extcodecopy(page, 0, add(1, shl(1, id)), 4)
            bounds := shr(224, mload(0))
        }
        uint256 start = bounds >> 16;
        uint256 end = uint16(bounds);
        if (start < 2050 || end <= start) revert InvalidMemory();
        bytes memory name = new bytes(end - start);
        assembly ("memory-safe") { extcodecopy(page, add(name, 32), add(start, 1), sub(end, start)) }
        return string(name);
    }

    function recap(uint256 path) private view returns (string memory answer) {
        if (topicAt(path, 0) == 0) return "We haven't picked a lesson yet. What would you like to explore?";
        for (uint256 i = 8; i > 0; --i) {
            uint256 id = topicAt(path, i-1);
            if (id > 1) answer = string.concat(answer, bytes(answer).length == 0 ? "We talked about " : ", then ", title(id));
        }
        return string.concat(answer, ".");
    }

    function quoted(bytes memory text, bool mine) private pure returns (string memory) {
        if (text.length == 0) return "I don't have that part of our conversation in this chat.";
        return string.concat(mine ? 'My reply was: "' : 'You said: "', string(text), '"');
    }

    function summary(Book memory b) private pure returns (string memory result) {
        bytes[3] memory slots;
        Profile.recall(Profile.decode(b.profile), Profile.GATHERED, slots);
        result = string(slots[2]);
        for (uint256 i = INTEREST; i <= HOBBY; ++i) {
            if (b.lines[i].length == 0) continue;
            result = string.concat(result, bytes(result).length == 0 ? "" : " ", quoted(b.lines[i], false));
        }
        if (bytes(result).length == 0) return "I don't have any personal details yet. What should I call you?";
    }

    // Explicit first-person statements are remembered as statements, not
    // facts about the world. A new statement replaces the previous value.
    function field(bytes32 p) private pure returns (uint256) {
        if (bytes14(p) == 'remember that ' || bytes14(p) == 'remember this:' ||
            bytes18(p) == 'please remember th' || bytes11(p) == 'my note is ') return NOTE;
        if (bytes12(p) == 'i work as a ' || bytes13(p) == 'i work as an ' || bytes10(p) == 'my job is ' ||
            bytes10(p) == 'i work at ' || bytes11(p) == 'i work for ' || bytes17(p) == 'my occupation is ') return JOB;
        if (bytes12(p) == 'my hobby is ' || bytes14(p) == 'my hobbies are' || bytes17(p) == 'my favorite hobby' ||
            bytes18(p) == 'my favourite hobby') return HOBBY;
        if (bytes16(p) == 'my favorite food' || bytes17(p) == 'my favourite food' ||
            bytes16(p) == 'my favorite meal' || bytes17(p) == 'my favourite meal') return FOOD;
        if (bytes16(p) == 'my favorite song' || bytes17(p) == 'my favourite song' ||
            bytes17(p) == 'my favorite music' || bytes18(p) == 'my favourite music' ||
            bytes16(p) == 'my favorite band' || bytes17(p) == 'my favourite band') return MUSIC;
        if (bytes16(p) == 'i want to learn ' || bytes18(p) == "i'd like to learn " ||
            bytes15(p) == 'i want to study' || bytes13(p) == "i'm learning " || bytes14(p) == 'i am learning ' ||
            bytes11(p) == 'my goal is ' || bytes10(p) == 'i plan to ' || bytes11(p) == 'i dream of ') return GOAL;
        if (bytes7(p) == 'i like ' || bytes7(p) == 'i love ' || bytes8(p) == 'i enjoy ' ||
            bytes9(p) == "i'm into " || bytes18(p) == 'i am interested in' || bytes17(p) == "i'm interested in") return INTEREST;
        return 0;
    }

    function personal(uint256 slot, uint256 kind) private view returns (string memory) {
        return LanguageEngine(msg.sender).study(1, 3 * (slot - INTEREST) + kind);
    }

    function recall(Book memory b, uint256 op) private view returns (string memory) {
        if (op == 1 || op == 2) return quoted(b.lines[op-1], op == 2);
        if (op == 3 || op == 22) return quoted(b.lines[op == 3 ? 4 : 5], op == 22);
        if (op == 20 || op == 21) return quoted(b.lines[op-18], op == 21);
        if (op == 16) return quoted(b.lines[QUESTION], true);
        if (op == 24) return recap(b.path);
        if (op == 12) return summary(b);
        if (op >= 7 && op <= 15) {
            uint256 slot = op < 12 ? op : op - 1;
            if (slot == INTEREST && b.lines[slot].length == 0 && b.lines[HOBBY].length != 0) slot = HOBBY;
            if (slot == HOBBY && b.lines[slot].length == 0 && b.lines[INTEREST].length != 0) slot = INTEREST;
            if (b.lines[slot].length == 0) {
                b.path |= slot << INVITATION;
                return personal(slot, 2);
            }
            return quoted(b.lines[slot], false);
        }
        if (op == 23 || (op == 6 && discussing(b.cue))) {
            uint256 aside = (b.path >> ASIDE) & 0x7ffff;
            if (aside == 0) return "I don't have an earlier personal conversation here. How was your day?";
            b.cue = b.profile | uint16(aside) | ((aside >> 16) << 253);
            if (b.lines[STORY].length == 0) return quoted(b.lines[QUESTION], true);
            if (discussing(b.cue)) return quoted(b.lines[STORY], false);
            return string.concat(quoted(b.lines[STORY], false), " What happened next?");
        }
        uint256 id = topicAt(b.path, op == 4 ? 1 : op == 5 ? 8 : 0);
        if (op == 6 && b.path & PAUSED != 0) id = 0;
        if (op == 18) {
            id = (b.path >> QUIZ) & 1023;
            if (id < 2) return "We haven't started a quiz. Choose a topic and say 'quiz me'.";
        }
        if (id < 2) return "I don't have that lesson in our chat yet. Shall we start with Ethereum or Bitcoin?";
        uint256 part = op < 17 ? 0 : op - 16;
        if (id >= 1024 && part != 0)
            return "For this comparison I can show an example, explain the overlap or help you choose.";
        string memory result = LanguageEngine(msg.sender).study(id, part);
        if (bytes(result).length == 0) return "I don't have an exercise for that lesson. Try another subject.";
        if (op == 17) b.path = (b.path & ~(uint256(1023) << QUIZ)) | (id << QUIZ) | ASKED;
        if (op == 18) b.path &= ~ASKED;
        b.cue = b.profile | lesson(id);
        visit(b, id);
        return result;
    }

    function rememberSuggestions(Book memory b, string memory answer, uint256 cue)
        private view returns (string memory, uint256)
    {
        // A challenge keeps an existing idea live; it isn't a request
        // to replace an already offered suggestion with a different one.
        if (cue == (b.cue | 0x8000)) return (answer, cue);
        if (companionCue(cue) || composing(cue) || anchored(cue) || listening(cue) || woven(cue) || threaded(cue)) {
            b.path &= (1 << OFFERED) - 1;
            return (answer, cue);
        }
        uint256 used = b.path >> OFFERED;
        if (cue & 0x8000 == 0) used = 0;
        b.path &= (1 << OFFERED) - 1;
        uint256 part = (cue >> 8) & 31;
        if (part == 8 || part == 9 || part == 17) {
            uint256 index = part == 17 ? 2 : part - 8;
            if (used == 7) used = 0;
            // A request interrupted by feedback may have lost the compact
            // cursor. Only regenerate if it would repeat an earlier idea.
            if (used & (1 << index) != 0) {
                do { index = (index + 1) % 3; } while (used & (1 << index) != 0);
                part = index == 2 ? 17 : index + 8;
                cue = (cue & ~uint256(0x1f00)) | (part << 8);
                answer = LanguageEngine(msg.sender).study(0, discussionLabel(cue & 127, part));
            }
            used |= 1 << index;
        }
        b.path |= used << OFFERED;
        return (answer, cue);
    }

    function observe(Book memory b, uint256 next, bytes calldata message, uint256 slot) private pure {
        uint256 before = b.cue;
        b.cue = next;
        if (next & 0x80 != 0 || (next & 0x80e0 != 0x8060 && !writing(next)))
            b.profile = next & PROFILE;
        visit(b, subject(next));
        bool discussion = discussing(next);
        if (!discussion && next & PAIR_TAG == PAIR_TAG) return;
        bool situation = next & 0x80 != 0 && next & 0xe0 != 0xe0;
        bool invitation = next & 0xa0e0 == 0x60 && next >> 253 != 0;
        if (!invitation && !situation && !discussion) return;
        if (invitation && next >> 253 == 1) {
            if (subject(next) == 0) b.path |= PAUSED;
            b.path &= ~(uint256(0x7ffff) << ASIDE);
            delete b.lines[STORY];
            return;
        }
        uint256 aside = uint16(next) | ((next >> 253) << 16);
        b.path = (b.path & ~(uint256(0x7ffff) << ASIDE)) | (aside << ASIDE);
        if (discussion) {
            if (currentMove(next) != 0) {
                if (currentMove(next) != currentMove(before)) b.lines[STORY] = message;
            } else if (next & 0x8000 == 0) {
                // A revisit or a view on existing suggestions uses a
                // non-opening phase with its follow bit clear.
                if (threaded(next)) {
                    uint256 index = threadIndex(next);
                    if (index >= 3120 || (index < 2880 && index % 6 >= 3)) return;
                }
                b.lines[STORY] = message;
            }
            return;
        }
        // A reciprocal question, a request for help or a reason isn't a
        // fresh personal statement and must not replace the user's story.
        if (situation && (next ^ before) & ~PROFILE != 0 && next & 0x8000 == 0 && before & 0x8000 == 0) {
            b.lines[STORY] = message;
            if (next & 0xe0 != 0xc0 && ((next >> 253) | ((next >> 2) & 24)) < 14) b.lines[EVENT] = message;
            else if (slot == 0 && before >> 253 == 5) b.lines[HOBBY] = message;
        }
    }

    function exchange(Book memory b, bytes calldata input, bytes memory output) private pure {
        b.lines[2] = b.lines[0];
        b.lines[3] = b.lines[1];
        b.lines[0] = input;
        b.lines[1] = output;
        if (b.path & STARTED == 0) {
            b.lines[4] = input;
            b.lines[5] = output;
            b.path |= STARTED;
        }
        if (output.length != 0 && output[output.length-1] == '?') b.lines[QUESTION] = output;
    }

    function save(Book memory b, bytes calldata input, string memory answer, uint256 slot) private pure returns (bytes memory) {
        if (slot != 0) b.lines[slot] = input;
        exchange(b, input, bytes(answer));
        return seal(b);
    }

    // A nonempty answer completes the turn here. Otherwise the entry
    // runs its private decoder and passes the result back to record().
    function prepare(bytes calldata input, bytes calldata context)
        external view returns (string memory answer, bytes memory next, uint256 cue, uint256 slot)
    {
        Book memory b = open(context);
        bytes32 p = bytes32(input) | bytes32(type(uint256).max / 255 * 32);
        bool clearing = bytes7(p) == 'forget ' || bytes6(p) == 'clear ' || bytes14(p) == 'please forget ' ||
            bytes13(p) == 'please clear ' || bytes9(p) == 'new chat ';
        uint256 waiting = (b.path >> INVITATION) & 15;
        bool statement = input.length != 0 && input[input.length-1] != '?' && !clearing;
        if (statement) slot = field(p);
        uint256 op;
        bool fragment;
        if (slot == 0 && !clearing && verbal(input)) {
            bool invited = statement && (waiting != 0 || b.path & ASKED != 0);
            (op, fragment) = Recall.predict(classifier, supplement, invited ? titles : address(0), input);
        }
        // A bare yes/no answers only the immediately preceding quiz. The
        // solution remains available by explicit request after a detour.
        if (b.path & ASKED != 0 && ((fragment && op == 0) ||
            bytes13(p) == 'my answer is ' || bytes10(p) == 'my answer:' ||
            bytes12(p) == "i don't know" || bytes8(p) == 'i think ' ||
            (input.length == 3 && bytes3(p) == 'yes') || (input.length == 2 && bytes2(p) == 'no')))
            op = 18;
        b.path &= ~((uint256(15) << INVITATION) | ASKED);
        if (fragment && op == 0) slot = waiting;
        if (op != 0) {
            answer = recall(b, op);
        } else if (fragment || slot == NOTE || slot == JOB || slot == MUSIC || slot == FOOD) {
            answer = personal(slot, b.lines[slot].length == 0 ? 0 : 1);
        } else {
            cue = b.cue;
            if (clearing && bytes9(p) == 'new chat ') return ("Let's start fresh. What shall we talk about?", "", 0, 0);
            // Recover an interrupted thread without treating a new named
            // question as an answer to the last personal invitation.
            if (!discussing(cue) && subject(cue) == 0 && b.path & PAUSED == 0 && topicAt(b.path, 0) > 1 &&
                (bytes12(p) == 'tell me more' || bytes16(p) == 'another example ' || bytes9(p) == 'go deeper'))
                cue = b.profile | lesson(topicAt(b.path, 0));
            if (slot == 0 && !clearing && !discussing(cue) && b.path & (0x1000 << ASIDE) != 0) {
                uint256 saved = (b.path >> ASIDE) & 0x7ffff;
                uint256 aside = uint16(saved) | ((saved >> 16) << 253);
                if (anchored(aside) && !TurnPolicy.declaration(p, input)) {
                    uint256 tag;
                    (answer, tag) = composer.revisit(input, aside);
                    if (tag != 0) cue = b.profile | tag;
                }
            }
            if (bytes(answer).length == 0) return ("", "", cue, slot);
            // A revisited anchored conversation is already resolved.
            observe(b, cue, input, slot);
        }
        next = save(b, input, answer, slot);
    }

    function record(bytes calldata input, bytes calldata context, string memory answer, uint256 cue, uint256 slot)
        external view returns (string memory, bytes memory)
    {
        if (cue == 0 && (bytes17(bytes(answer)) == "I'll start fresh." ||
            bytes27(bytes(answer)) == "I've let go of the details.")) return (answer, "");
        Book memory b = open(context);
        b.path &= ~((uint256(15) << INVITATION) | ASKED);
        if (woven(cue) && cue & 0x8000 != 0 && currentMove(cue) == 0 && woven(b.cue)) {
            string memory linked = weaver.bind(b.lines[STORY], input, b.cue, cue);
            if (bytes(linked).length != 0) answer = linked;
        }
        // A bare statement of taste isn't a request for a factual
        // lesson. Keep the trained personal reaction when applicable.
        bool preference = slot == INTEREST || slot == HOBBY;
        if (slot != 0 && (cue & 0xa0e0 == 0x2060 || uint8(cue) < 96 ||
            (preference && cue & 0x80 == 0))) {
            answer = personal(slot, b.lines[slot].length == 0 ? 0 : 1);
            // A new personal detail ends a generated story. Its temporary
            // subject bits must not become a remembered profile or a sequel.
            cue = writing(b.cue) ? b.profile : b.cue;
        }
        if (discussing(cue) && (slot == 0 || cue != b.cue)) {
            (answer, cue) = rememberSuggestions(b, answer, cue);
        }
        observe(b, cue, input, slot);
        return (answer, save(b, input, answer, slot));
    }
}
