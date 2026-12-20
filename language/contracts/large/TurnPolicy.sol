// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {read} from "../Imagination.sol";

/// Two sparse heads distinguish what the caller wants from what they are
/// telling us. Both can abstain; neither is a replacement for the fact reader.
library TurnPolicy {
    uint256 private constant NONE = 24;
    uint256 private constant ACTIONS = 283;
    uint256 private constant ADVICE = 10;
    uint256 private constant WIN = 14;
    uint256 private constant SETBACK = 15;
    uint256 private constant REFLECT = 19;
    uint256 private constant SHARE = 20;

    struct Turn {
        uint256 count;
        uint256[14] words;
    }

    function vote(bytes memory links, uint256 bank, uint256 key) private view returns (uint256) {
        uint256 bucket = key >> 20;
        uint256 slot = bank + 1 + (bucket >> 4);
        uint256 offsets = read(links, slot);
        uint256 shift = 16 * (15 - (bucket & 15));
        uint256 end = shift == 0 ? read(links, slot+1) >> 240 : uint16(offsets >> (shift-16));
        for (uint256 i = uint16(offsets >> shift); i < end; ++i) {
            uint256 row = read(links, bank + 258 + i);
            if (row >> 224 == key) return uint224(row);
        }
        return 0;
    }

    function scan(bytes calldata input) private pure returns (Turn memory turn) {
        for (uint256 i; i < input.length; ++i) {
            uint256 start = i;
            uint256 key = 2166136261;
            assembly ("memory-safe") {
                for {} lt(i, input.length) { i := add(i, 1) } {
                    let c := byte(0, calldataload(add(input.offset, i)))
                    if iszero(or(lt(sub(or(c, 32), 97), 26), lt(sub(c, 48), 10))) { break }
                    key := and(mul(xor(key, or(c, 32)), 16777619), 0xffffffff)
                }
            }
            if (start == i) continue;
            if (turn.count == 14) { turn.count = 0; break; }
            turn.words[turn.count++] = key;
        }
    }

    function classify(bytes memory links, uint256 bank, Turn memory turn, uint256 previous,
                      uint256 parents, bool active) private view returns (uint256)
    {
        uint256 scores = read(links, bank);
        uint256 last;
        bool unfamiliar;
        // Bias + 14 words + 13 adjacent pairs + an ending. Even with the
        // invitation prior, 29 * 17 + 9 fits in each unsigned nine-bit lane.
        for (uint256 i; i < turn.count; ++i) {
            uint256 key = turn.words[i];
            uint256 word = vote(links, bank, key);
            if (word == 0 && parents == 0) {
                // Don't mistake a new factual term for a modifier of "more".
                if (!active || unfamiliar || turn.count < 4) return NONE;
                if (read(links, bank - 256 + uint8(key >> 8)) & (1 << uint8(key)) != 0) return NONE;
                unfamiliar = true;
            }
            scores += word;
            if (last != 0) scores += vote(links, bank, uint32(last * 16777619 ^ key ^ 0x9e3779b9));
            last = key;
        }
        scores += vote(links, bank, last ^ 0xdecafb03);
        uint256 best;
        uint256 second;
        uint256 action;
        for (uint256 i; i < NONE; ++i) {
            uint256 value = scores & 511;
            if (parents != 0 && previous == (parents >> (3*i)) & 7) value += 9;
            if (value > best) { second = best; best = value; action = i; }
            else if (value > second) second = value;
            scores >>= 9;
        }
        uint256 margin = previous == 0 && action >= 8 ? turn.count : 1;
        if (parents != 0) margin = previous == 0 ? 7 : 2;
        if (best < scores + margin || best < second + 2) return NONE;
        if (unfamiliar && (best < scores + 9 || best < second + 5)) return NONE;
        return action;
    }

    // Let the profile expert do the actual capture and validation. A name
    // or meal may itself be a very strong answer to a social invitation.
    function declaration(bytes32 p, bytes calldata input) internal pure returns (bool) {
        if (bytes8(p) == 'call me ' || bytes11(p) == 'my name is ' || bytes10(p) == "my name's " ||
            bytes8(p) == 'i go by ' || bytes11(p) == "i'm called " || bytes10(p) == 'i live in ' ||
            bytes10(p) == 'i am from ' || bytes9(p) == "i'm from " || bytes10(p) == 'my dog is ' ||
            bytes10(p) == 'my cat is ' || bytes10(p) == 'my pet is ' || bytes6(p) == 'i ate ' ||
            bytes11(p) == "i'm eating " || bytes12(p) == 'i am eating ') return true;
        if (bytes6(p) != 'i had ') return false;
        for (uint256 i = 6; i + 10 <= input.length; ++i) {
            if (input[i] != ' ') continue;
            bytes32 meal = bytes32(input[i:]) | bytes32(type(uint256).max / 255 * 32);
            if (bytes10(meal) == ' for lunch' || bytes11(meal) == ' for dinner' ||
                bytes11(meal) == ' for brunch' || bytes11(meal) == ' for supper' ||
                bytes14(meal) == ' for breakfast') return true;
        }
        return false;
    }

    function preference(bytes32 p) internal pure returns (bool) {
        return bytes7(p) == 'i like ' || bytes7(p) == 'i love ' || bytes8(p) == 'i enjoy ' ||
            bytes8(p) == "i'm into" || bytes9(p) == 'my hobby ' || bytes15(p) == 'i want to learn';
    }

    function respond(uint256 situation, uint256 kind) private pure returns (uint256) {
        uint256 state = situation | (kind == 2 ? 32 : 0);
        return (state << 12) | (2432 + 5*situation + kind);
    }

    function predict(bytes memory links, uint256 base, bytes calldata input, uint256 context)
        internal view returns (uint256)
    {
        // Leave confirmations and story continuations with their owners.
        if (context & 0xa0e0 == 0x2060 || uint8(context) >= 90 && uint8(context) < 96) return 0;
        bytes32 prefix = bytes32(input) | bytes32(type(uint256).max / 255 * 32);
        if (declaration(prefix, input)) return 4095;
        Turn memory turn = scan(input);
        if (turn.count == 0) return 0;
        bool active = context & 0xa0e0 == 0x60 || context & 0x80 != 0;
        uint256 previous = active ? context >> 253 : 0;
        // A multiword interest without an invitation can name something
        // entirely new. Let the span reader see it before guessing a hobby.
        if (!active && turn.count > 3 && preference(prefix)) return 0;
        uint256 situation = NONE;
        uint256 parents = read(links, base + 26);
        if (context & 0x80 != 0 && context & 0xe0 != 0xe0) {
            situation = previous | ((context >> 2) & 24);
            previous = (parents >> (3*situation)) & 7;
        }
        uint256 action = classify(links, base + ACTIONS, turn, previous, 0, active);
        if (situation != NONE) {
            if (action == ADVICE) return respond(situation, 3);
            if (action == REFLECT) return respond(situation, 2);
            // "Why?" after our choice means explain the choice, not the lesson.
            if (action == 2 && context & 0x8000 != 0) return respond(situation, 4);
        }
        // A fragment can answer an invitation, but must not invent one.
        // A clear request (including advice or a change of subject) wins.
        bool mood = action == WIN || action == SETBACK;
        if ((action == NONE || action == SHARE || mood) &&
            (previous != 0 || preference(prefix)) && input[input.length-1] != '?') {
            // A question about the day must not turn bad news into good
            // news. Only a specific, compatible event can refine a mood.
            uint256 topic = classify(links, base + read(links, base + 25), turn, mood ? 0 : previous, parents, active);
            if (topic != NONE && (!mood || ((parents >> (3*topic)) & 7) == (action == WIN ? 7 : 2)))
                return respond(topic, topic == situation ? 1 : 0);
            if (action == SHARE && situation != NONE) return respond(situation, 1);
        }
        if (action == NONE || (action < 8 && (!active || context & 0x1f1f < 2))) return 0;
        if (action >= REFLECT && action <= 22 && previous == 0) return 0;
        return uint16(read(links, base + 1 + action) >> (16 * previous));
    }
}
