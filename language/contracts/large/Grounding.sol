// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Cadence} from "./Cadence.sol";
import {Discourse} from "./Discourse.sol";

/// Resolve the subject and the requested kind of response independently.
/// A four-bit move is enough to keep explanations and examples attached to
/// either suggestion, including through a journal detour. No profile fields
/// or output strings are stored by the contract.
library Grounding {
    // First fourteen nonzero values in grounding.FIELDS order.
    enum Part { None, Notice, Ask, View, Reason, Step, Benefit, Show, Second, Wonder,
                Play, Support, Detail, Point, Instance }

    function read(address directory, uint256 index, Part part) internal view returns (string memory) {
        // 17 fixed records per page. Each starts with a directory of
        // big-endian uint16 offsets. No segment crosses a page boundary.
        bytes memory result;
        uint256 slot = uint256(part) - 1;
        assembly ("memory-safe") {
            extcodecopy(directory, 0, add(1, mul(20, div(index, 17))), 20)
            let page := shr(96, mload(0))
            let base := add(1, mul(1445, mod(index, 17)))
            extcodecopy(page, 0, add(base, shl(1, slot)), 4)
            let start := shr(240, mload(0))
            let length := sub(and(shr(224, mload(0)), 65535), start)
            result := mload(64)
            mstore(result, length)
            extcodecopy(page, add(result, 32), add(base, start), length)
            mstore(64, add(result, and(add(length, 63), not(31))))
        }
        return string(result);
    }

    function family(Part last) private pure returns (uint256) {
        if (last == Part.Ask || last == Part.Wonder) return 3;
        if (last == Part.Show || last == Part.Instance) return 2;
        if (last == Part.Support) return 4;
        if (last == Part.Step || last == Part.Second || last == Part.Benefit || last == Part.Point) return 1;
        return 5;
    }

    function choose(Part last, uint256 move, uint256 role, bool question)
        private pure returns (Part lead, Part end)
    {
        uint256 prior = proposal(last);
        bool first = prior == 1;
        bool second = prior == 2;
        if (move == 5 || role == 5) return (last == Part.Support ? Part.Detail : Part.Support, Part.None);
        if (move == 10 || role == 10) return (last == Part.Ask ? Part.Wonder : Part.Ask, Part.None);
        if (move == 1 && (last == Part.Ask || last == Part.Wonder))
            return (last == Part.Ask ? Part.Wonder : Part.Ask, Part.None);
        if (move == 3 || role == 3 || move == 1 || role == 1) {
            if (first) return (last == Part.Benefit ? Part.Show : Part.Benefit, Part.None);
            if (second) return (last == Part.Point ? Part.Instance : Part.Point, Part.None);
            if (last == Part.View) return (Part.Reason, Part.None);
            if (last == Part.Reason || last == Part.Detail) return (Part.Notice, Part.None);
            return (Part.View, Part.Reason);
        }
        if (move == 11 || role == 9 || role == 12) {
            if (last == Part.Show || last == Part.Instance)
                return last == Part.Show ? (Part.Second, Part.Instance) : (Part.Step, Part.Show);
            return (second ? Part.Instance : Part.Show, Part.None);
        }
        if (role == 11) return (last == Part.Play ? Part.Detail : Part.Play, Part.None);
        if (move == 4 || role == 4) return (first ? Part.Second : Part.Step, Part.None);
        if (move == 2 || role == 2 || role == 14)
            return (last == Part.View ? Part.Reason : Part.View, Part.None);
        if (last == Part.Support) return (Part.Detail, Part.None);
        if (move == 6 || move == 8 || role == 6 || role == 8) return (Part.Support, Part.Wonder);
        if (question && role != 13 && role != 7) return (Part.View, Part.Reason);
        if (last == Part.None) return (Part.Notice, Part.Ask);
        if (last == Part.Wonder || last == Part.Detail) return (Part.View, Part.None);
        return (Part.Detail, Part.Wonder);
    }

    function index(uint256 cue) internal pure returns (uint256) {
        return (cue & 127) | ((cue >> 8) & 7) << 7;
    }

    // One part bit and the high three cue bits encode all 14 parts. Bit
    // twelve records that both ideas have actually been offered. The
    // journal already preserves these same bits across a lesson detour.
    function cursor(uint256 cue) internal pure returns (Part) {
        return Part((cue >> 253) + 7 * ((cue >> 11) & 1));
    }

    function tag(uint256 topic, Part part, bool follow, bool paired) internal pure returns (uint256) {
        uint256 token = uint256(part) - 1;
        return 0x2080 | (topic & 127) | ((topic >> 7) << 8) | ((token / 7) << 11) |
            ((1 + token % 7) << 253) | (follow ? 0x8000 : 0) | (paired ? 0x1000 : 0);
    }

    function proposal(Part part) internal pure returns (uint256) {
        if (part == Part.Step || part == Part.Benefit || part == Part.Show) return 1;
        if (part == Part.Second || part == Part.Point || part == Part.Instance) return 2;
        return 0;
    }

    function reply(bytes calldata text, uint256 cue, bool competing, address anchors, address thoughts,
                   address requests, address moves, uint256 count, uint256 offset)
        internal view returns (string memory, uint256)
    {
        uint256 previous;
        uint256 move;
        Part last;
        if (cue != 0) {
            previous = index(cue);
            if (previous <= offset || previous > offset + count) return ("", 0);
            last = cursor(cue);
            move = Cadence.predict(moves, text, family(last));
            if (move >= 14) return ("", 0);
        }
        uint256 topic;
        // A request for an explanation or a different idea refers to the
        // preceding move. An independent new statement may switch subjects.
        if (move == 0 || move == 9 || (offset != 0 && text.length >= 32)) {
            topic = Discourse.predict(anchors, text, !competing && previous == 0, count);
            if (topic != 0) topic += offset;
        }
        if (topic == 0 && previous == 0) return ("", 0);
        uint256 role = Cadence.predict(requests, text, 0);
        if (role == 0 && move == 0 && (topic == 0 || (competing && offset == 0))) return ("", 0);
        if (topic == 0) topic = previous;
        if (topic != previous) last = Part.None;
        bool question = text[text.length - 1] == '?';
        (Part lead, Part end) = choose(last, move, role, question);
        if (offset != 0 && last == Part.None) {
            // These openings answer a particular conversational need.
            // Don't respond to a question with a request for more details.
            if (question && lead == Part.Notice) end = Part.None;
            if (lead == Part.Step) end = Part.Benefit;
            if (lead == Part.View) end = Part.Reason;
        }
        string memory answer = read(thoughts, topic - 1, lead);
        if (end != Part.None) answer = string.concat(answer, " ", read(thoughts, topic - 1, end));
        Part next = end == Part.None ? lead : end;
        bool follow = topic == previous;
        bool paired = follow && (cue & 0x1000 != 0 || proposal(last) + proposal(next) == 3);
        return (answer, tag(topic, next, follow, paired));
    }
}
