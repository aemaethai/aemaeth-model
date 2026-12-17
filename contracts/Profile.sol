// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Cues} from "./Cues.sol";

/// The caller carries a single word. No transcript, address or contract storage.
/// Low to high: dialogue (16), meal (40), two colors (4 each), mood (3),
/// then three case-preserving strings separated by zeroes (six bits each).
library Profile {
    struct Facts {
        bytes name;
        bytes place;
        bytes pet;
        uint40 meal;
        uint8 color;
        uint8 favorite;
        uint8 mood;
    }

    uint8 internal constant PLACE = 63;
    uint8 internal constant PET = 66;
    uint8 internal constant PREFERENCE = 69;
    uint8 internal constant MOOD = 72;
    uint8 internal constant GATHERED = 74;
    uint8 internal constant FORGET = 75;
    uint8 internal constant NO_ROOM = 76;
    uint8 internal constant PET_CHAT = 77;
    uint8 internal constant ACHIEVEMENT = 87;
    error InvalidContext();

    function letter(bytes1 c) private pure returns (bool) {
        uint8 lower = uint8(c) | 32;
        return lower >= 97 && lower <= 122;
    }

    function field(uint256 data) private pure returns (bytes memory value, uint256 rest) {
        value = new bytes(29);
        uint256 n;
        while (data & 63 != 0) {
            uint8 c = uint8(data & 63);
            if (c != 32) c |= 64;
            if (n == 29 || (c != 32 && !letter(bytes1(c)))) revert InvalidContext();
            value[n++] = bytes1(c);
            data >>= 6;
        }
        assembly ("memory-safe") { mstore(value, n) }
        rest = data >> 6;
    }

    function decode(uint256 state) internal pure returns (Facts memory f) {
        f.meal = uint40(state >> 16);
        f.color = uint8(state >> 56) & 15;
        f.favorite = uint8(state >> 60) & 15;
        f.mood = uint8(state >> 64) & 7;
        uint256 data = (state & ~(Cues.ALTERNATE | Cues.HOOK)) >> 67;
        if (data != 0) (f.name, data) = field(data);
        if (data != 0) (f.place, data) = field(data);
        if (data != 0) (f.pet, data) = field(data);
        if (data != 0 || f.name.length + f.place.length + f.pet.length > 29) revert InvalidContext();
    }

    function encode(Facts memory f) internal pure returns (uint256 data) {
        data = (uint256(f.meal) << 16) | (uint256(f.color) << 56) |
            (uint256(f.favorite) << 60) | (uint256(f.mood) << 64);
        if (f.name.length + f.place.length + f.pet.length == 0) return data;
        bytes memory fields = bytes.concat(f.name, hex"00", f.place, hex"00", f.pet);
        // At most 29 letters plus the two field separators fit in a profile.
        unchecked {
            for (uint256 i; i < fields.length; ++i) data |= (uint256(uint8(fields[i])) & 63) << (67 + i * 6);
        }
    }

    function precedes(bytes memory text, uint256 start, bytes memory phrase) private pure returns (bool) {
        if (start < phrase.length) return false;
        // All indices are below start, a validated cursor into the prompt.
        unchecked {
            uint256 at = start - phrase.length;
            if (at > 0 && letter(text[at-1])) return false;
            for (uint256 i; i < phrase.length; ++i) {
                if ((uint8(text[at+i]) | 32) != (uint8(phrase[i]) | 32)) return false;
            }
            return true;
        }
    }

    // Match alternatives backwards without allocating each one separately.
    // The separator isn't part of a phrase, even when the input contains it.
    function followsAny(bytes memory text, uint256 start, bytes memory options) private pure returns (bool) {
        uint256 end = options.length;
        unchecked {
            while (end > 0) {
                uint256 at = start;
                bool matchWord = true;
                while (end > 0 && options[--end] != "|") {
                    if (matchWord && (at == 0 || (uint8(text[--at]) | 32) != (uint8(options[end]) | 32)))
                        matchWord = false;
                }
                if (matchWord && (at == 0 || !letter(text[at - 1]))) return true;
            }
        }
        return false;
    }

    function copy(bytes memory text, uint256 start, uint256 end) private pure returns (bytes memory result) {
        result = new bytes(end - start);
        assembly ("memory-safe") { mcopy(add(result, 32), add(add(text, 32), start), sub(end, start)) }
    }

    function wordStart(bytes memory text, uint256 end) private pure returns (uint256) {
        unchecked { while (end > 0 && letter(text[end - 1])) --end; }
        return end;
    }

    // Name and place capture require a declaration, not a guess from the topic.
    function named(bytes memory text, uint256 start, bool asked, bool unfamiliar) private pure returns (bool) {
        bool proper = unfamiliar && text[start] >= "A" && text[start] <= "Z";
        return (asked && start == 0) || ((proper || asked) &&
            followsAny(text, start, unicode"i’m |im |i am |i'm ")) ||
            followsAny(text, start, unicode"my nickname is |i go by |my name’s |my name's |call me |my name is |my name is actually |i actually go by |i'm called |i’m called ");
    }

    function home(bytes memory text, uint256 start, uint256 end) private pure returns (bytes memory result) {
        for (uint256 i; i < 3; ++i) {
            if (start == 0 || start == end || text[start - 1] != " ") break;
            // "I'm in Bristol" can answer a location question. Require a
            // proper name: "I'm in trouble" is not a new home address.
            if (text[start] >= "A" && text[start] <= "Z" &&
                followsAny(text, start, unicode"i’m in |im in |i am in |i'm in "))
                return copy(text, start, end);
            if (followsAny(text, start, unicode"i currently live in |i now live in |i grew up in |i am based in |i’m based in |i'm based in |i am from |im from |i’m from |i'm from |i just moved to |i moved to |i live in ")) {
                // A lowercase generic description ("a city", "the mountains") isn't a name.
                if (i == 0 || (text[start] >= "A" && text[start] <= "Z")) return copy(text, start, end);
                break;
            }
            start = wordStart(text, start - 1);
        }
    }

    // Colors are shared by two independent facts. Fixed-width entries keep
    // their stored representation to four bits rather than a second string.
    bytes private constant COLORS = "red   green blue  yellowblack white purpleorangepink  brown gold  gray  grey  violetteal  ";

    function colorName(uint8 color) private pure returns (bytes memory) {
        bytes memory palette = COLORS;
        uint256 end = uint256(color) * 6;
        uint256 start = end - 6;
        while (palette[end - 1] == " ") --end;
        return copy(palette, start, end);
    }

    function shade(bytes memory text, uint256 start, uint256 end) private pure returns (uint8) {
        uint256 size = end - start;
        if (size < 3 || size > 6) return 0;
        bytes memory palette = COLORS;
        // The last six-byte row ends at palette.length and size <= 6.
        unchecked {
            for (uint256 i; i < palette.length; i += 6) {
                uint256 j;
                while (j < size && (uint8(text[start + j]) | 32) == uint8(palette[i + j])) ++j;
                if (j == size && (j == 6 || palette[i + j] == " ")) return uint8(i / 6 + 1);
            }
        }
        return 0;
    }

    function foodName(uint40 word) private pure returns (bytes memory value) {
        value = new bytes(8);
        uint256 n;
        while (word != 0) {
            uint8 c = uint8(word & 31);
            if (c == 0 || c > 26) revert InvalidContext();
            value[n++] = bytes1(96 + c);
            word >>= 5;
        }
        assembly ("memory-safe") { mstore(value, n) }
    }

    function meal(Facts memory f) internal pure returns (bytes memory) {
        bytes memory food = foodName(f.meal);
        if (f.color == 0) return food;
        return bytes.concat(colorName(f.color), " ", food);
    }

    function eat(Facts memory f, bytes memory text, uint256 end, uint256 tags) private pure returns (bool) {
        // "Had" alone can also refer to a dream. Require a familiar food,
        // a meal time or a description of what came with it.
        bool course = tags & (1 << 85) != 0 || (end + 6 <= text.length && precedes(text, end + 6, "with "));
        if (end > 5 && precedes(text, end, "today")) end -= 6;
        else if (end > 15 && precedes(text, end, "on the way home")) end -= 16;
        if (end > 10 && followsAny(text, end, "for dinner|for supper|for brunch")) { end -= 11; course = true; }
        else if (precedes(text, end, "for lunch") && end > 9) { end -= 10; course = true; }
        else if (precedes(text, end, "for breakfast") && end > 13) { end -= 14; course = true; }
        uint256 start = wordStart(text, end);
        if (end == start || end - start > 8 || followsAny(text, end, "a|an")) return false;
        uint256 at = start;
        uint8 color;
        if (start > 0 && text[start - 1] == " ") {
            uint256 before = wordStart(text, start - 1);
            color = shade(text, before, start - 1);
            if (color != 0) at = before;
        }
        if (precedes(text, at, "an ")) at -= 3;
        else if (precedes(text, at, "a ")) at -= 2;
        else if (precedes(text, at, "some ")) at -= 5;
        if (!followsAny(text, at, "ate |eat |eating |having ") &&
            !(course && precedes(text, at, "had "))) return false;
        uint40 item;
        while (end > start) item = (item << 5) | (uint8(text[--end]) & 31);
        f.meal = item;
        f.color = color;
        return true;
    }

    function capture(Facts memory f, bytes memory text, uint256 tags, uint8 previous, bool asked, bool unfamiliar)
        internal pure returns (uint8)
    {
        // A detail may precede an aside or a second declaration. Never
        // interpret the greeting before a comma as the requested name.
        uint8 saved;
        bool meal = (previous == 47 || previous == 48) && f.meal != 0 && tags & 32 == 0;
        if (tags & (2048 | 64 | 128 | 256 | 4) != 0 || meal || previous == 36 || previous == PREFERENCE + 2) {
            for (uint256 i; i + 1 < text.length; ++i) {
                if (i == 0 || !letter(text[i-1])) continue;
                // A color can have a qualifier after it. A mid-clause word
                // is never a new name, even after "what do I go by ...".
                if (tags & ((1 << 102) | 256 | 32) == ((1 << 102) | 256) && text[i] == " " &&
                    i + 7 <= text.length && precedes(text, i + 7, "is my ")) {
                    uint8 c = shade(text, wordStart(text, i), i);
                    if (c != 0) { f.favorite = c; saved = PREFERENCE; }
                }
                if (meal && text[i] == " " && tags & 8 != 0) {
                    uint256 start = wordStart(text, i);
                    uint8 c = shade(text, start, i);
                    if (c != 0 && mealColor(f, text, start, c)) saved = 48;
                    continue;
                }
                if (tags & (4 | 32 | 2) == 4 && text[i] == " " && i + 6 <= text.length &&
                    precedes(text, i + 6, "with ") && eat(f, text, i, tags)) {
                    saved = f.color == 0 ? 47 : 48;
                    continue;
                }
                if (text[i] != "," && text[i] != "." && text[i] != "!" && text[i] != ";" && text[i] != "?") continue;
                uint8 value = captureValue(f, text, i, tags, previous, asked, unfamiliar);
                if (value == NO_ROOM) return value;
                if (value != 0) saved = value;
            }
        }
        uint8 current = captureValue(f, text, text.length, tags, previous, asked, unfamiliar);
        // Store a preceding declaration, but let a separate question
        // determine the reply rather than just echoing the new fact.
        return current == 0 && (tags & 32 == 0 || (saved == 46 && text[text.length-1] != "?")) ? saved : current;
    }

    function captureValue(Facts memory f, bytes memory text, uint256 end, uint256 tags, uint8 previous,
                          bool asked, bool unfamiliar) private pure returns (uint8)
    {
        // A bare name must be the whole response, not an introductory clause.
        bool whole = end == text.length;
        asked = asked && whole;
        // "Can you call me Ada?" is a request, unlike "Did you call me Ada?"
        // and "What did I ask you to call me?". Only unwrap this one form.
        if (end != 0 && text[end - 1] == "?" && tags & ((1 << 75) | 32) == 1 << 75) {
            uint256 until = end - 1;
            if (until > 8 && precedes(text, until, "instead")) until -= 8;
            uint256 first = wordStart(text, until);
            if (first < until && text[first] >= "A" && text[first] <= "Z" && precedes(text, first, "call me "))
                end = until;
        }
        while (end > 0 && (text[end-1] == "." || text[end-1] == "!" || text[end-1] == " ")) --end;
        if (tags & 2048 != 0) {
            if (end > 10 && precedes(text, end, "by the way")) end -= 11;
            else if (end > 3 && precedes(text, end, "btw")) end -= 4;
        }
        uint256 start = wordStart(text, end);
        if (start == end) return 0;
        bool replacing = start >= 12 && precedes(text, start, "instead of ");
        if (replacing || (end > 7 && followsAny(text, end, "instead|for now"))) {
            end = replacing ? start - 12 : end - 8;
            start = wordStart(text, end);
            if (start == end) return 0;
        }
        if (named(text, start, asked, unfamiliar) ||
            (f.name.length != 0 && text[start] >= "A" && text[start] <= "Z" &&
             followsAny(text, start, unicode"typo. it’s |typo, it’s |typo. it's |typo, it's |make that |rather you called me "))) {
            if (end - start > 20 || end - start + f.place.length + f.pet.length > 29) return NO_ROOM;
            bool first = f.name.length == 0;
            f.name = copy(text, start, end);
            return first ? 27 : 46;
        }
        if (tags & 64 != 0) {
            uint256 until = end > 4 && precedes(text, end, "now") ? end - 4 : end;
            bytes memory place = home(text, until == end ? start : wordStart(text, until), until);
            if (place.length != 0) {
                if (place.length + f.name.length + f.pet.length > 29) return NO_ROOM;
                f.place = place;
                return PLACE;
            }
        }
        bool petReply = previous == PET_CHAT || previous == PET + 2;
        bool proper = text[start] >= "A" && text[start] <= "Z";
        if ((tags & 128 != 0 || petReply) && (followsAny(text, start, unicode"named |called |name is |name's |name’s ") ||
            (proper && ((whole && unfamiliar && petReply && start == 0) ||
                (tags & 32 == 0 && (followsAny(text, start, "is |named him |named her ") ||
                 (tags & (1 << 101) != 0 && followsAny(text, start, "dog |cat |puppy |kitten |pet |bird |rabbit ")))))))) {
            if (end - start + f.name.length + f.place.length > 29) return NO_ROOM;
            f.pet = copy(text, start, end);
            return PET;
        }
        // "Tell me what I ate earlier" must not store "earlier" as food.
        if (tags & (2 | 4 | 32) == 4 && eat(f, text, end, tags))
            return f.color == 0 ? 47 : 48;
        // Some colors also name technical topics (e.g. the Yellow Paper).
        // Only an explicit preference or a reply describing a meal binds one.
        if (previous == 36 && precedes(text, end, "myself") && end > 7) {
            end -= 7;
            start = wordStart(text, end);
            tags |= 8;
        }
        if (tags & 8 != 0) {
            uint8 c = shade(text, start, end);
            if (c == 0) return 0;
            if (followsAny(text, start, "i prefer the color |i prefer the colour ") ||
                (tags & 256 != 0 && tags & 16 != 0 && precedes(text, start, "is ")) ||
                ((previous == 36 || previous == PREFERENCE + 2) && (start == 0 ||
                 followsAny(text, start, unicode"mine is |mine's |mine’s |i like |go for |i prefer ")))) {
                f.favorite = c;
                return PREFERENCE;
            }
            if (f.meal != 0 && (previous == 47 || previous == 48) &&
                tags & 32 == 0 && mealColor(f, text, start, c)) return 48;
        }
        return 0;
    }

    function mealColor(Facts memory f, bytes memory text, uint256 at, uint8 c) private pure returns (bool) {
        if (followsAny(text, at, "sort of |kind of ")) at -= 8;
        if (followsAny(text, at, "bright |golden |mostly |almost ")) at -= 7;
        else if (followsAny(text, at, "dark |deep |pale |it's ")) at -= 5;
        else if (precedes(text, at, "light ")) at -= 6;
        if (precedes(text, at, "really ")) at -= 7;
        if (precedes(text, at, "a ")) at -= 2;
        if (precedes(text, at, "was ")) at -= 4;
        else if (precedes(text, at, "is ")) at -= 3;
        else if (at != 0) return false;
        if (at != 0 && !precedes(text, at, "it ") && !precedes(text, at, bytes.concat(foodName(f.meal), " ")))
            return false;
        f.color = c;
        return true;
    }

    function rememberMood(Facts memory f, uint8 topic) internal pure {
        if (topic >= 11 && topic <= 14) f.mood = topic - 10;
        else if (topic == 40) f.mood = 5;
        else if (topic == 60) f.mood = 6;
        else if (topic == 6) f.mood = 7;
        else if (topic == ACHIEVEMENT) f.mood = 1;
    }

    function moodName(uint8 mood) private pure returns (bytes memory) {
        // The three-bit mood uses slices 0..7, with slice 0 empty.
        bytes9 offsets = hex"0000050f161b20242a";
        return copy("happya bit downanxiousboredtiredcalmlonely", uint8(offsets[mood]), uint8(offsets[mood + 1]));
    }

    // The model supplies the framing words. Include only facts actually present.
    function summary(Facts memory f) private pure returns (bytes memory text) {
        if (f.name.length != 0) text = bytes.concat("You go by ", f.name, ". ");
        if (f.place.length != 0) text = bytes.concat(text, "You mentioned ", f.place, ". ");
        if (f.pet.length != 0) text = bytes.concat(text, "Your pet is called ", f.pet, ". ");
        if (f.meal != 0) text = bytes.concat(text, "You told me about your ", meal(f), ". ");
        if (f.favorite != 0) text = bytes.concat(text, "Your favorite color is ", colorName(f.favorite), ". ");
        if (f.mood != 0) text = bytes.concat(text, "You sounded ", moodName(f.mood), ". ");
        if (text.length != 0) assembly ("memory-safe") { mstore(text, sub(mload(text), 1)) }
    }

    function recall(Facts memory f, uint8 topic, bytes[3] memory slots) internal pure returns (uint8) {
        if (topic == PLACE || topic == PLACE + 1) slots[2] = f.place;
        else if (topic == PET || topic == PET + 1) slots[2] = f.pet;
        else if (topic == PREFERENCE || topic == PREFERENCE + 1) {
            if (f.favorite != 0) slots[2] = colorName(f.favorite);
        } else if (topic == MOOD) slots[2] = moodName(f.mood);
        else if (topic == GATHERED) slots[2] = summary(f);
        else return topic;
        return slots[2].length == 0 ? topic + 1 : topic;
    }
}
