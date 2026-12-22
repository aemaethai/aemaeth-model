// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ModelPage} from "../../../model/contracts/Pages.sol";
import {Discourse} from "./Discourse.sol";
import {Contrast} from "./Contrast.sol";
import {Exchange} from "./Exchange.sol";
import {Cadence} from "./Cadence.sol";
import {Focus} from "./Focus.sol";
import {Phrasing} from "./Phrasing.sol";
import {Grounding} from "./Grounding.sol";

// Comparisons have zero in all three temporary profile bits. A nonzero
// cursor in that namespace can carry a ten-bit conversational subject.
function anchored(uint256 cue) pure returns (bool) {
    return cue & 0x6080 == 0x2080 && cue >> 253 != 0;
}

function discussing(uint256 cue) pure returns (bool) {
    return cue & 0x6080 == 0x6080 || anchored(cue);
}

// One row per theme, in dialogue.clauses order. Question choices and
// suggestion indices survive a detour without storing any generated prose.
uint256 constant DISCUSS = 18432;
uint256 constant FIELDS = 29;
uint256 constant SUBJECTS = 105;

// The six permutations of the question cycle occupy cursors 1..6.
// Cursor 7 on a normal subject is reserved for the cross-topic reader.
function threaded(uint256 cue) pure returns (bool) {
    uint256 index = cue & 127;
    return cue >> 253 == 7 && cue & 0x6080 == 0x6080 && index != 0 && index <= SUBJECTS;
}

function threadIndex(uint256 cue) pure returns (uint256) {
    return ((cue & 127) - 1) * 32 + ((cue >> 8) & 31);
}

// Read the subject from the whole story, but let the closing sentence
// ask for an opinion, a practical step or just a listener. Require a
// space after the stop so a decimal or domain name isn't a boundary.
function closingSentence(bytes calldata text) pure returns (bytes calldata) {
    for (uint256 i = text.length; i > 1;) {
        unchecked { --i; }
        if (text[i] > 0x20 || i + 3 >= text.length) continue;
        bytes1 c = text[i - 1];
        if (c == '.' || c == '!' || c == '?') return text[i:];
    }
    return text;
}

// The next 18 low-byte codes use the three temporary high bits as a
// subject extension instead of a question cycle. Profile bits stay intact.
function companionCue(uint256 cue) pure returns (bool) {
    uint256 index = cue & 127;
    return cue & 0x6080 == 0x6080 && index > SUBJECTS && index <= SUBJECTS + 18;
}

function discussionLabel(uint256 subject, uint256 part) pure returns (uint256) {
    return DISCUSS + (subject - 1) * FIELDS + part;
}

/// Select a subject, a conversational move and a possible span from the
/// caller. The word decoder, not this contract, generates both clauses.
contract OpenTalk {
    address private immutable subjects;
    address private immutable moves;
    address private immutable focus;
    address private immutable phrases;
    address private immutable exchanges;
    address private immutable companions;
    address private immutable rapport;

    uint256 private constant THEMES = 72;
    uint256 private constant SITUATIONS = THEMES + 8;
    uint256 private constant OPEN = 25;
    uint256 private constant FRAMES = DISCUSS + SUBJECTS * FIELDS;
    uint256 private constant BRIDGES = FRAMES + (SUBJECTS - THEMES) * 3;
    uint256 private constant EPISODES = 144;
    uint256 private constant REPLIES = BRIDGES + 5;
    uint256 private constant PERSONAL = REPLIES + 16 * EPISODES;
    // Grounded subjects 1008..1023 use the same fourteen-position cursor.
    uint256 private constant BASE = 1007;
    enum Turn { None, Opening, Reason, Detail, Example, View, Question, Wonder, Listen,
                Heard, Unsure, Repair, Step, Benefit, Other }

    constructor(address spans, address actions, address styles, address readings, address scenarios,
                address personalTurns, bytes memory links) {
        require(links.length != 0 && links.length % 20 == 0 && styles.code.length == 501 &&
                readings.code.length > 1 && readings.code.length % 20 == 1 &&
                scenarios.code.length > 1 && scenarios.code.length % 20 == 1 &&
                personalTurns.code.length > 1 && personalTurns.code.length % 20 == 1 &&
                spans.code.length > 1 && actions.code.length == 561);
        companions = scenarios;
        rapport = personalTurns;
        exchanges = readings;
        subjects = address(new ModelPage(links));
        phrases = styles;
        moves = actions;
        focus = spans;
    }

    struct Plan {
        uint256 first;
        uint256 second;
        uint256 tag;
        uint256 start;
        uint256 end;
    }

    // Any ordering of three questions is a cycle with a chosen starting
    // point and direction. Remember both in three bits across other moves.
    function question(Plan memory p, uint256 base, uint256 scores, uint256 seed) private pure {
        uint256 cycle = p.tag >> 253;
        uint256 k;
        uint256 reverse;
        if (cycle == 0) {
            k = Phrasing.choose(scores >> 32, seed >> 16, 0);
            uint256 second = Phrasing.choose(scores >> 32, seed >> 32, 1 << k);
            if (second != (k + 1) % 3) reverse = 1;
        } else {
            reverse = cycle > 3 ? 1 : 0;
            k = (cycle + reverse) % 3;
        }
        p.tag = uint16(p.tag) | ((1 + k + 3 * reverse) << 253);
        p.second = base + 3 + k;
    }

    function opening(bytes calldata text, uint256 scores, uint256 seed) private view returns (uint256) {
        uint256 move = Cadence.predict(moves, closingSentence(text), 0);
        if (move == 2) return 6;
        if (move == 4) return uint16(scores) > uint16(scores >> 16) ? 9 : 8;
        if (move == 5) return 11;
        return Phrasing.choose(scores >> 80, seed, 0);
    }

    // A recommendation, its explanation and its worked example refer to
    // the same idea. A bare "another" must advance even after "why?".
    function suggestion(uint256 part) private pure returns (uint256) {
        if (part == 8 || part == 9) return part - 7;
        if (part == 17) return 3;
        if (part >= 14 && part <= 16) return part - 13;
        if (part >= 26 && part <= 28) return part - 25;
        return 0;
    }

    // Context feature IDs in cadence.STATES. Short utterances get an
    // extra set of votes conditioned on the previous answer family.
    function family(uint256 last) private pure returns (uint256) {
        if (last == 18 || (last >= 26 && last <= 28)) return 2;
        if (suggestion(last) != 0) return 1;
        if (last < 6 || last == 20) return 3;
        if (last == 11 || last >= 29) return 4;
        if (last == 6 || last == 7 || last == 19 || last == 24) return 5;
        return 0;
    }

    function continueTurn(Plan memory p, uint256 subject, uint256 cue, uint256 move, bytes calldata text)
        private view
    {
        if (move >= 14) {
            // A new invitation or a goodbye must release the old subject.
            p.first = BRIDGES + move - 11;
            p.tag = move == 14 ? (uint256(1) << 253) | 0x60 : 0x60;
            return;
        }
        uint256 base = discussionLabel(subject, 0);
        uint256 last = (cue >> 8) & 31;
        uint256 idea = suggestion(last);
        uint256 part;
        p.tag = (cue & (uint256(7) << 253)) | 0xe080 | subject;
        if (move == 5 || ((last == 11 || last >= 29) &&
            (move == 6 || move == 7 || move == 9 || move == 12 || move == 13))) {
            // Keep listening across disclosures. An explicit request for
            // help or a different perspective can still end this mode.
            part = last == 11 ? 29 : last >= 29 ? 29 + (last - 28) % 3 : 11;
        } else if (move == 4) {
            part = idea == 1 ? 9 : idea == 2 ? 17 : 8;
        } else if (move == 11) {
            if (idea != 0 && last < 26) part = 25 + idea;
            else part = last == 18 ? 10 : 18;
        } else if (move == 2) {
            part = last == 6 || last == 7 ? 19 : 6;
        } else if (move == 3 || move == 1) {
            if (idea != 0) {
                part = last >= 14 && last <= 16 ? 25 + idea : 13 + idea;
            } else if (last == 6) part = 7;
            else if (last == 19) part = 24;
            else if (move == 3 && last < 6) part = 25;
            else if (last == 10) part = 18;
            else if (last == 18) part = 19;
            else part = 10;
        } else if (move == 6) part = last == 20 ? 12 : 20;
        else if (move == 8) part = 13;
        else if (move == 12 && last != 21) part = 21;
        else if (move == 13 && last != 22) part = 22;
        else if (move == 9 && last != 23) part = 23;
        else {
            // Let the other person answer. Do not restart the opening or
            // append an unrelated personal claim to a question.
            question(p, base, Phrasing.rank(phrases, subject, text), uint256(keccak256(text)));
            part = p.second - base;
            p.second = 0;
        }
        p.first = part < FIELDS ? base + part : BRIDGES + part - FIELDS;
        p.tag |= part << 8;
    }

    // The speech-act bank is independent of the subject. Map indirect
    // contributions and requests for wording onto the matching dialogue move.
    function intent(bytes calldata text, uint256 move) private view returns (uint256) {
        // "What should I say?" is both a request for advice and for an
        // actual line to use. Prefer the demonstration over another plan.
        if (move != 0 && move != 4 && move != 9) return move;
        uint256 role = Cadence.predict(moves, text, Cadence.SPEECH);
        if (role == 9 || role == 12) return 11;
        if (move != 0) return move;
        if (role == 7 || role == 13) return 9;
        if (role == 11) return 4;
        if (role == 14) return 2;
        return role;
    }

    function episode(uint256 index, uint256 part, bool follow, bool nextIsSecond)
        private pure returns (uint256 label, uint256 tag)
    {
        label = REPLIES + 16 * index + part;
        tag = 0x6080 | (SUBJECTS + 1 + (index >> 3)) | ((index & 7) << 253) | (part << 8);
        if (follow) tag |= 0x8000;
        if (nextIsSecond) tag |= 0x1000;
    }

    function introduce(uint256 index, bytes calldata text, bool beforeLessons)
        private view returns (uint256, uint256)
    {
        uint256 role = Cadence.predict(moves, text, Cadence.SPEECH);
        if (beforeLessons && role == 0) {
            // A personal account can be descriptive rather than a request.
            // Otherwise a high topic score alone can't displace a lesson.
            bytes32 prefix = bytes32(text) | bytes32(type(uint256).max / 255 * 32);
            bool disclosure = direct(prefix) && text[text.length - 1] != '?';
            uint256 action = Cadence.predict(moves, text, 0);
            if (action >= 14 || (action == 0 && !disclosure)) return (0, 0);
        }
        if (role == 2) return episode(index, 4, false, false);
        if (role == 5) return episode(index, 15, false, false);
        if (role == 9 || role == 12) return episode(index, 8, false, true);
        uint256 scores = Phrasing.rank(phrases, SUBJECTS + 1 + index, text);
        uint256 part = role == 4 ? (uint16(scores) > uint16(scores >> 16) ? 9 : 6)
            : Phrasing.choose(scores >> 80, uint256(keccak256(text)), 4);
        return episode(index, part, false, part == 6);
    }

    function respond(uint256 index, uint256 cue, uint256 move, bytes calldata text)
        private view returns (uint256, uint256)
    {
        uint256 last = (cue >> 8) & 15;
        bool nextIsSecond = cue & 0x1000 != 0;
        uint256 part;
        if (move == 5 || (last == 15 && (move == 6 || move == 7 || move == 9 || move == 12 || move == 13))) {
            (uint256 label, uint256 tag) = episode(index, 15, true, nextIsSecond);
            if (last == 15) label = BRIDGES + uint256(keccak256(text)) % 3;
            return (label, tag);
        }
        // Suggestions occupy 6 and 9. Each is immediately followed by
        // its rationale and example. Retain the choice across an aside.
        if (move == 4) {
            part = nextIsSecond ? 9 : 6;
        } else if (move == 11) {
            part = last >= 8 && last <= 10 ? 11 : 8;
        } else if (move == 3 || move == 1) {
            if (last >= 6 && last <= 11) {
                part = last >= 9 ? 10 : 7;
                if (part == last) ++part;
            } else if (last == 4) part = 5;
            else part = last == 12 ? 4 : 12;
        } else if (move == 2) part = last == 4 ? 12 : 4;
        else if (move == 6 || move == 8 || move == 12) part = last == 14 ? 3 : 14;
        else if (move == 10 || move == 7 || last == 13) {
            uint256 scores = Phrasing.rank(phrases, SUBJECTS + 1 + index, text);
            uint256 used = last == 2 ? 1 : last == 3 ? 2 : 0;
            part = 2 + Phrasing.choose(scores >> 32, uint256(keccak256(text)), 4 | used);
        } else part = 13;
        if (part >= 6 && part <= 11) nextIsSecond = part <= 8;
        return episode(index, part, true, nextIsSecond);
    }

    function compare(address contrasts, bytes calldata text, uint256 state) external view returns (uint256) {
        return Contrast.predict(contrasts, text, state);
    }

    function replyTo(Turn last, uint256 move) private pure returns (Turn) {
        if (move == 5) return last == Turn.Listen ? Turn.Heard : Turn.Listen;
        if (move == 6) return last == Turn.Unsure ? Turn.Listen : Turn.Unsure;
        if (move == 8) return last == Turn.Repair ? Turn.Listen : Turn.Repair;
        if (move == 7 && last == Turn.Listen) return Turn.Heard;
        if (move == 10 || move == 7) return last == Turn.Question ? Turn.Wonder : Turn.Question;
        if (move == 2) return last == Turn.View ? Turn.Detail : Turn.View;
        if (move == 11) return last == Turn.Example ? Turn.Detail : Turn.Example;
        if (move == 4) return last == Turn.Step || last == Turn.Benefit ? Turn.Other : Turn.Step;
        if (move == 1 || move == 3) {
            if (last == Turn.Step) return Turn.Benefit;
            if (last == Turn.Opening && move == 3) return Turn.Reason;
            if (last == Turn.Question || last == Turn.Wonder) return move == 3 ? Turn.View :
                last == Turn.Question ? Turn.Wonder : Turn.Question;
            if (last == Turn.Detail) return Turn.Example;
            if (last == Turn.Example) return Turn.View;
            return Turn.Detail;
        }
        if (move == 9 || move == 12 || move == 13) return last == Turn.Heard ? Turn.Listen : Turn.Heard;
        return Turn.None;
    }

    function reflect(bytes calldata text, uint256 cue) external view returns (uint256, uint256) {
        uint256 index = anchored(cue) ? Grounding.index(cue) : 0;
        uint256 prior = index > BASE ? index - BASE : 0;
        uint256 kind = Exchange.infer(rapport, text, false, true, prior).kind;
        // A request just to listen should keep an existing speaker's subject.
        if (kind == 16 && prior == 0 && (cue & 0x80 != 0 || cue & 0xa0e0 == 0x60)) return (0, 0);
        uint256 topic = kind > 0 && kind <= 16 ? kind : prior;
        if (topic == 0) return (0, 0);
        Turn part = Turn.Opening;
        if (prior != 0 && (topic == prior || kind == 16)) {
            topic = prior;
            Turn last = Turn(uint256(Grounding.cursor(cue)));
            uint256 family = last == Turn.Step || last == Turn.Other ? 1 :
                last == Turn.Listen || last == Turn.Heard ? 4 :
                last == Turn.Opening || last == Turn.Question || last == Turn.Wonder ? 3 : 5;
            uint256 move = Cadence.predict(moves, text, family);
            if (move >= 14) return (BRIDGES + move - 11, move == 14 ? (uint256(1) << 253) | 0x60 : 0x60);
            if (kind == 16) move = 5;
            // The joint reader also learns from complete answers. Cadence
            // owns fragments such as "why?" and requests tied to a prior act.
            if (kind > 16 && (move == 0 || move == 9))
                move = uint8(bytes9(hex"090608050a0403020b")[kind - 17]);
            if (move == 0 && text.length >= 12) {
                // An answer to our question may be unlike any of the
                // examples for this subject. Consult the narrative reader
                // before interpreting its imagery as a writing request.
                bytes32 prefix = bytes32(text) | bytes32(type(uint256).max / 255 * 32);
                bool personal = text.length >= 24 && firstPerson(prefix);
                if (family == 3 && text[text.length - 1] != '?' && (kind == prior || personal ||
                    Cadence.predict(moves, text, Cadence.NARRATIVE) != 0 ||
                    Exchange.read(exchanges, text, true).kind == OPEN)) move = 9;
                else move = intent(text, 0);
            }
            if (move == 0 && kind == prior) move = 1;
            part = replyTo(last, move);
            if (part == Turn.None) return (0, 0);
        }
        uint256 label = PERSONAL + (topic - 1) * 14 + uint256(part) - 1;
        return (label, Grounding.tag(BASE + topic, Grounding.Part(uint256(part)), topic == prior, false));
    }

    function companion(bytes calldata text, uint256 cue) external view returns (uint256, uint256) {
        if (companionCue(cue)) {
            uint256 index = (((cue & 127) - SUBJECTS - 1) << 3) | (cue >> 253);
            uint256 last = (cue >> 8) & 15;
            uint256 state = last >= 6 && last <= 11 ? (last == 8 || last == 11 ? 2 : 1)
                : last == 15 ? 4 : last < 4 ? 3 : 5;
            uint256 move = Cadence.predict(moves, text, state);
            if (move >= 14) return (BRIDGES + move - 11, move == 14 ? (uint256(1) << 253) | 0x60 : 0x60);
            if (move == 0) {
                uint256 proposal = Discourse.predict(companions, text, false, 240);
                if (proposal > EPISODES) return (0, 0);
                if (proposal != 0 && proposal != index + 1) return introduce(proposal - 1, text, false);
                move = intent(text, 0);
                if (move == 0 && proposal == 0) {
                    // A reply may be about a new detail, not a new
                    // subject. Require positive evidence before staying.
                    if (text.length < 24 || text[text.length - 1] == '?' ||
                        Exchange.read(exchanges, text, false).kind != OPEN) return (0, 0);
                    move = 9;
                }
            } else if (text.length >= 12) move = intent(text, move);
            return respond(index, cue, move, text);
        }
        // Recognize an invitation to give a personal answer before a
        // content word sends it to the much more expensive voice decoder.
        uint256 subject = Discourse.predict(companions, text, false, 240);
        if (subject == 0 || subject > EPISODES) return (0, 0);
        return introduce(subject - 1, text, true);
    }

    // Keep the two calibrated bands in sync with discourse._select.
    function firstPerson(bytes32 p) private pure returns (bool) {
        return bytes2(p) == 'i ' || bytes2(p) == "i'" || bytes3(p) == 'my ' || bytes3(p) == 'we ';
    }

    function direct(bytes32 p) private pure returns (bool) {
        return firstPerson(p) || bytes7(p) == 'do you ' || bytes9(p) == 'have you ' || bytes10(p) == 'would you ' ||
            bytes7(p) == 'can we ' || bytes9(p) == 'could we ';
    }

    function begin(Plan memory p, uint256 subject, uint256 kind, bytes calldata text) private view {
        uint256 scores = Phrasing.rank(phrases, subject, text);
        uint256 seed = uint256(keccak256(text));
        uint256 base = discussionLabel(subject, 0);
        uint256 lead = opening(text, scores, seed);
        p.first = base + lead;
        p.tag = 0x6080 | subject | (lead << 8);
        if (lead >= 8) return;
        if (kind != 0) {
            p.second = FRAMES + 3 * (kind - 1) + ((seed >> 16) % 3);
        } else question(p, base, scores, seed);
    }

    // A detail in an answer can have a different conversational role
    // without changing the subject of the user's next "why?" or "any ideas?".
    function detail(Plan memory p, uint256 previous, uint256 cue, Exchange.Reading memory r, bytes calldata text)
        private view
    {
        if (r.end == 0 || (cue >> 8) & 31 == 23) {
            continueTurn(p, previous, cue, 9, text);
            return;
        }
        p.start = r.start;
        p.end = r.end;
        p.tag = (cue & (uint256(7) << 253)) | 0xe080 | previous | (23 << 8);
        uint256 subject = r.kind == 0 || r.kind == OPEN ? previous : SITUATIONS + r.kind;
        uint256 index = uint256(keccak256(text)) % 3;
        p.second = FRAMES + 3 * (subject - THEMES - 1) + index;
    }

    // The second gate competes against literal object and task readers,
    // not just against lessons. Both paths share the topic and its cursor.
    function discussion(bytes calldata text, uint256 cue) external view returns (Plan memory p) {
        uint256 previous;
        bool switching = discussing(cue);
        if (switching) {
            // Only ordinary discussions use these seven bits as a theme.
            // A second mention must not restart the question/idea cycle.
            if (anchored(cue)) {
                if (Grounding.cursor(cue) == Grounding.Part.Support) return p;
            } else if (companionCue(cue)) {
                if ((cue >> 8) & 15 == 15) return p;
            } else if (!threaded(cue) && cue & 127 != 0 && cue & 127 <= SUBJECTS) {
                if (family((cue >> 8) & 31) == 4) return p;
                previous = cue & 127;
            }
        }
        uint256 subject = Discourse.priority(subjects, text, switching);
        if (subject == 0 || subject == previous) return p;
        if (previous != 0 && Cadence.predict(moves, text, Cadence.NARRATIVE + previous) != 0) return p;
        begin(p, subject, 0, text);
    }

    function plan(bytes calldata text, uint256 cue, bool grounded) external view returns (Plan memory p) {
        if (text.length == 0 || text.length > 256) return p;
        uint256 previous = cue & 0x6080 == 0x6080 ? cue & 127 : 0;
        if (previous > SUBJECTS || threaded(cue)) previous = 0;
        // A pending clarification must first be accepted or declined.
        if (cue & 0xa0e0 == 0x2060) return p;
        uint256 move;
        if (previous != 0) {
            uint256 last = (cue >> 8) & 31;
            move = Cadence.predict(moves, text, family(last));
            if (move == 0 && text.length >= 12) {
                // A long disclosure can drown out a short request or run
                // past the move reader's word limit. Only rescue explicit
                // requests, never a guess about a new subject.
                bytes calldata ending = closingSentence(text);
                if (ending.length != text.length) {
                    uint256 ask = Cadence.predict(moves, ending, family(last));
                    if (ask == 2 || ask == 4 || ask == 5 || ask == 11) move = ask;
                }
                if (move == 0 && Cadence.predict(moves, text, Cadence.NARRATIVE + previous) != 0) move = 9;
            }
            if (text.length >= 12) move = intent(text, move);
            if (move != 0 && (move != 9 || last == 11 || last >= 29 || text.length < 24 || previous <= SITUATIONS)) {
                continueTurn(p, previous, cue, move, text);
                return p;
            }
        }
        Exchange.Reading memory r = Exchange.read(exchanges, text, move == 9 && previous == SUBJECTS);
        if (move == 9) {
            detail(p, previous, cue, r, text);
            return p;
        }
        bytes32 prefix = bytes32(text) | bytes32(type(uint256).max / 255 * 32);
        bool personal = direct(prefix);
        // A first-person setup followed by a separate question often gives
        // context for a lesson. For a longer statement, require independent
        // narrative evidence before overriding that handoff.
        bool narrative = text.length >= 32 && text[text.length - 1] != '?';
        // Explicit interests and invitations already supply their own
        // precise spans. A less structured account needs both a trustworthy
        // intent and a topic, or it should stay with the lesson reader.
        bool specific = r.kind > 0 && r.kind < OPEN;
        bool story = r.kind == OPEN && (narrative || personal) && r.end != 0;
        if (grounded && previous == 0) {
            if (!personal) specific = specific && r.margin >= 48;
            story = story && personal && narrative;
        }
        uint256 frame;
        if (grounded && previous == 0 && !specific && !story) {
            bool eligible = personal || bytes12(prefix) == 'what do you ' || bytes10(prefix) == "let's talk" ||
                bytes9(prefix) == 'how do i ' || bytes10(prefix) == 'how can i ' ||
                bytes14(prefix) == 'what should i ';
            for (uint256 i; eligible && i + 1 < text.length; ++i) {
                if (text[i] == '.' || text[i] == '?' || text[i] == '!') eligible = false;
            }
            if (!eligible) {
                if (!narrative) return p;
                frame = Cadence.predict(moves, text, Cadence.NARRATIVE);
                if (frame == 0) return p;
            }
        }
        // Don't read the incidental nouns in a factual question as a
        // request for advice. An explicit speech act can still redirect it.
        if (grounded && previous == 0 && !specific && !story && text[text.length - 1] == '?' &&
            Cadence.predict(moves, text, Cadence.SPEECH) == 0) return p;
        uint256 subject = Discourse.predict(subjects, text, personal, THEMES);
        // Strong first-person framing can turn a familiar factual subject
        // into a disclosure. An ordinary request about it is still a lesson.
        bool competing = grounded && previous == 0 && subject == 0;
        uint256 kind;
        (kind, p.start, p.end) = Focus.extract(focus, text, competing);
        if (competing && kind > 5) return p;
        if (kind == 7 && previous == 0 && (cue & 0x80 != 0 || cue & 0xa0e0 == 0x60)) return p;
        if (subject == 0 && kind != 0) subject = THEMES + kind;
        // A story or joke encore belongs to the voice that offered it.
        bool encore = uint8(cue) < 90 && cue >> 254 != 0;
        if (!grounded && previous == 0 && !encore && text.length >= 12) {
            // Only use the broader band if the existing readers didn't
            // find a subject. Sign-offs and resets belong to the voice.
            bool fallbackOnly = subject == 0 && !specific;
            uint256 alternative = Discourse.predict(companions, text, fallbackOnly, 240);
            if (alternative != 0 && Cadence.predict(moves, text, 0) < 14) {
                if (alternative <= EPISODES) {
                    (p.first, p.tag) = introduce(alternative - 1, text, false);
                    return p;
                }
                if (fallbackOnly) {
                    subject = alternative - EPISODES;
                    if (subject > THEMES) subject += 8;
                }
            }
        }
        if (previous > SITUATIONS && kind == 7 && r.kind == OPEN) {
            // A hypothetical in an ongoing game or proposal can be a
            // counteroffer, not an invitation to forget the whole exchange.
            continueTurn(p, previous, cue, 9, text);
            return p;
        }
        // Prefer a supported theme or a learned narrative over an
        // unspecific invitation to elaborate.
        if (subject == 0 && story && narrative && frame == 0)
            frame = Cadence.predict(moves, text, Cadence.NARRATIVE);
        if (subject == 0 && (specific || (story && frame == 0))) {
            if (previous != 0 && (r.kind == OPEN || previous == SITUATIONS + r.kind)) {
                if (previous <= SITUATIONS) continueTurn(p, previous, cue, 9, text);
                else detail(p, previous, cue, r, text);
                return p;
            }
            subject = SITUATIONS + r.kind;
            p.start = r.start;
            p.end = r.end;
            kind = r.end == 0 ? 0 : subject - THEMES;
        }
        if (subject == 0 && narrative) {
            if (frame == 0) frame = Cadence.predict(moves, text, Cadence.NARRATIVE);
            if (frame == 0) return p;
            // Keep the original subject for elaboration. A clear invitation
            // or hypothetical can instead introduce a new discussion.
            if (previous != 0 && frame != 6 && frame != 7) {
                continueTurn(p, previous, cue, frame == 4 ? 12 : frame == 5 ? 13 : 9, text);
                return p;
            }
            subject = THEMES + frame;
        }
        if (subject == 0) return p;
        if (subject == previous && kind == 0) {
            continueTurn(p, subject, cue, 9, text);
            return p;
        }
        begin(p, subject, kind, text);
    }
}
