// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {read} from "../Imagination.sol";
import {Profile} from "../../../model/contracts/Profile.sol";

/// Both contracts use the same action IDs. Only the journal needs the
/// request parser in its runtime; the entry keeps the original calldata.
abstract contract LessonRequests {
    uint256 internal constant DEPTH = 2053;
    uint256 internal constant EXAMPLE = 2055;
    uint256 internal constant MORE = 2056;

    // Deep requests are opt-in. Only remove a complete request frame;
    // a mention of a deep dive in an unrelated question is still content.
    function lessonRequest(bytes calldata input) internal pure returns (bytes calldata subject, uint256 mode) {
        bytes32 prefix = bytes32(input) | bytes32(type(uint256).max / 255 * 32);
        uint256 skip;
        if (bytes16(prefix) == 'walk me through ') skip = 16;
        else if (bytes15(prefix) == 'teach me about ') skip = 15;
        else if (bytes15(prefix) == 'deep dive into ') skip = 15;
        else if (bytes25(prefix) == 'give me a deep dive into ') skip = 25;
        else if (bytes18(prefix) == 'explain in detail ') skip = 18;
        else if (bytes11(prefix) == 'deep dive: ') skip = 11;
        else if (bytes14(prefix) == 'tell me about ' && input.length > 14) {
            for (uint256 i = 14; i < input.length; ++i) if (input[i] == ' ') return (input, 0);
            return (input[14:], 0);
        } else return namedRequest(input, prefix);
        if (skip >= input.length) return (input, 0);
        return (input[skip:], DEPTH);
    }

    // Let the learned turn stand for "about it" or "of that". An explicit
    // subject, including a personal one, is stronger evidence than "more".
    function namedRequest(bytes calldata input, bytes32 prefix) private pure returns (bytes calldata, uint256) {
        uint256 skip;
        if (bytes8(prefix) == 'can you ') skip = 8;
        else if (bytes10(prefix) == 'could you ' || bytes10(prefix) == 'would you ') skip = 10;
        else if (bytes7(prefix) == 'please ') skip = 7;
        prefix <<= skip * 8;
        if (bytes8(prefix) == 'tell me ' || bytes8(prefix) == 'give me ' || bytes8(prefix) == 'show me ') skip += 8;
        else if (bytes4(prefix) == 'say ') skip += 4;
        else if (bytes5(prefix) == 'give ') skip += 5;
        // bytes32 padding becomes spaces during case folding. A bare
        // "tell me" or "can you" may end before the apparent separator.
        if (skip >= input.length) return (input, 0);
        bytes32 frame = bytes32(input[skip:]) | bytes32(type(uint256).max / 255 * 32);
        uint256 mode;
        if (bytes11(frame) == 'more about ') { skip += 11; mode = MORE; }
        else if (bytes14(frame) == 'an example of ') { skip += 14; mode = EXAMPLE; }
        else if (bytes11(frame) == 'example of ') { skip += 11; mode = EXAMPLE; }
        else return (input, 0);
        if (skip >= input.length) return (input, 0);
        uint256 end = input.length;
        while (end > skip) {
            bytes1 c = input[end-1];
            if (c != '?' && c != '!' && c != '.' && c != ' ') break;
            --end;
        }
        if (end > skip + 7 && (bytes7(input[end-7:]) | bytes7(0x20202020202020)) == ' please') end -= 7;
        if (end <= skip) return (input, 0);
        bytes calldata subject = input[skip:end];
        bytes4 first = bytes4(subject) | bytes4(0x20202020);
        uint256 width;
        if (bytes2(first) == 'it') width = 2;
        else if (first == 'that' || first == 'this' || first == 'them') width = 4;
        if (width != 0 && (subject.length == width || subject[width] == ' ' || subject[width] == ','))
            return (input, 0);
        return (subject, mode);
    }

}

/// The caller owns the subject and profile. A longer request walks learned
/// lesson edges, never an answer supplied by the caller or an off-chain API.
abstract contract Conversation is LessonRequests {
    uint256 internal constant ACK = 2049;
    uint256 internal constant RECAP = 2051;
    uint256 internal constant NEXT = 2052;
    uint256 private constant PLAIN = 2054;
    uint256 internal constant SOCIAL = 2176;
    uint256 private constant DETAIL = 0x4000;
    uint256 private constant RESERVE = 420000;
    uint256 private constant TOKEN_GAS = 63500;

    function decode(bytes memory links, uint256 label) internal view virtual returns (string memory);
    function lesson(uint256 topic) internal pure virtual returns (uint256);

    // Eight (next topic, answer length, detail length) records per word.
    // A zero record cannot name a lesson, even with caller-forged context.
    function plan(bytes memory links, uint256 base, uint256 topic) internal view returns (uint256) {
        return uint32(read(links, base + (topic >> 3)) >> (32 * (7 - (topic & 7))));
    }

    // Tags 0x80, 0xa0 and 0xc0 each carry eight situations using the three
    // temporary bits above the profile. Bit 15 means we just answered "and
    // you?". Tag 0xe0 marks the first example. Neither uses the pending bit.
    function activeLesson(uint256 context) internal pure returns (bool) {
        return context & 0xa0e0 == 0x60 || context & 0x80 != 0;
    }

    // Keep the subject through an aside unless the user asked for a new one.
    function converse(bytes memory links, uint256 cue, uint256 context)
        internal view returns (string memory, uint256, uint256)
    {
        uint256 label = cue & 4095;
        uint256 state = cue >> 12;
        bool situation = label >= 2432;
        uint256 subject = activeLesson(context) && (situation || label & 15 != 0) ? context & 0x5f1f : 0;
        uint256 tag = situation ? 0x80 | ((state & 24) << 2) | ((state & 32) << 10) : 0x60;
        uint256 profile = Profile.encode(Profile.decode(context));
        return (decode(links, label), profile | subject | tag | (state << 253), 0);
    }

    function resume(bytes memory links, uint256 base, uint256 cue, uint256 context)
        internal view returns (string memory answer, uint256 next, uint256)
    {
        uint256 topic = ((context >> 8) & 31) * 32 + (context & 31);
        uint256 record = plan(links, base, topic);
        if (topic < 2 || record == 0) return ('', 0, 0);
        uint256 profile = Profile.encode(Profile.decode(context));
        if (cue < RECAP) return (decode(links, cue), context, 0);
        if (cue == RECAP) return (decode(links, topic * 2), profile | lesson(topic), 0);
        if ((cue == PLAIN || cue == EXAMPLE) && record >> 31 != 0) {
            bool second = cue == EXAMPLE && context & 0xe0 == 0xe0;
            uint256 label = second ? 6144 + topic : 4096 + topic * 2 + (cue - PLAIN);
            next = profile | lesson(topic) | (context & DETAIL);
            if (cue == EXAMPLE && !second) next |= 0x80;
            return (decode(links, label), next, 0);
        }
        bool more = context & DETAIL == 0;
        if (!more || cue == NEXT) {
            uint256 target = (record >> 16) & 1023;
            if (target != 0) { topic = target; more = false; }
            else if (!more) return ("That's as far as I know how to take that idea. What else are you curious about?", context, 0);
        }
        return discuss(links, base, topic, profile, more, cue == DEPTH);
    }

    function discuss(bytes memory links, uint256 base, uint256 topic, uint256 profile, bool detail, bool deep)
        internal view returns (string memory answer, uint256 next, uint256)
    {
        // Only a whole trained passage can be appended. Account for cold
        // page reads, leave gas to encode the return, and never loop back.
        uint256[4] memory seen;
        uint256 floor = gasleft();
        floor = (floor > 15000000 ? floor - 15000000 : 0) + RESERVE;
        while (topic != 0) {
            uint256 bit = 1 << (topic & 255);
            if (seen[topic >> 8] & bit != 0) break;
            uint256 record = plan(links, base, topic);
            uint256 length = detail ? uint8(record) : uint8(record >> 8);
            if (bytes(answer).length != 0 && gasleft() < floor + length * TOKEN_GAS) break;
            string memory part = decode(links, 2 * topic + (detail ? 1 : 0));
            answer = bytes(answer).length == 0 ? part : string.concat(answer, detail ? ' ' : '\n\n', part);
            next = profile | lesson(topic) | (detail ? DETAIL : 0);
            if (!deep) break;
            if (detail) {
                seen[topic >> 8] |= bit;
                topic = (record >> 16) & 1023;
            }
            detail = !detail;
        }
        return (answer, next, 0);
    }
}
