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
        bool malformed;
        assembly ("memory-safe") {
            let n := 0
            for {} and(data, 63) { data := shr(6, data) } {
                let c := and(data, 63)
                if iszero(eq(c, 32)) {
                    c := or(c, 64)
                    if iszero(lt(sub(or(c, 32), 97), 26)) { malformed := 1 break }
                }
                if eq(n, 29) { malformed := 1 break }
                mstore8(add(add(value, 32), n), c)
                n := add(n, 1)
            }
            mstore(value, n)
            rest := shr(6, data)
        }
        if (malformed) revert InvalidContext();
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
        // First three fields of Facts, separated by an empty six-bit lane.
        // Capture and decode both bound their combined length to 29.
        assembly ("memory-safe") {
            let shift := 67
            for { let p := f } lt(p, add(f, 96)) { p := add(p, 32) } {
                let at := mload(p)
                let end := add(at, mload(at))
                for {} lt(at, end) { shift := add(shift, 6) } {
                    at := add(at, 1)
                    data := or(data, shl(shift, and(mload(at), 63)))
                }
                shift := add(shift, 6)
            }
        }
    }

    // Each alternative fits in one word (longest: 21 bytes). A prompt can
    // contain 128 short clauses, so compare a whole suffix at a time.
    function followsAny(bytes memory text, uint256 start, bytes memory options) private pure returns (bool found) {
        assembly ("memory-safe") {
            let ones := 0x0101010101010101010101010101010101010101010101010101010101010101
            let low := mul(ones, 127)
            let tail := mload(add(text, start))
            for { let end := mload(options) } end {} {
                let chunk := mload(add(options, end))
                let x := xor(chunk, mul(ones, 124))
                // Mark the high bit of each '|' byte. Count the bytes to the
                // right of the last marker, capped by the remaining length.
                let bars := not(or(or(add(and(x, low), low), x), low))
                let mask := and(not(low), sub(and(bars, sub(0, bars)), 1))
                let n := shr(248, mul(ones, shr(7, mask)))
                if gt(n, end) { n := end }
                if iszero(gt(n, start)) {
                    let diff := and(xor(tail, chunk), not(shl(5, ones)))
                    if iszero(shl(sub(256, shl(3, n)), diff)) {
                        if eq(start, n) { found := 1 break }
                        let c := or(and(mload(add(text, sub(start, n))), 255), 32)
                        if iszero(lt(sub(c, 97), 26)) { found := 1 break }
                    }
                }
                if eq(n, end) { break }
                end := sub(end, add(n, 1))
            }
        }
    }

    function copy(bytes memory text, uint256 start, uint256 end) private pure returns (bytes memory result) {
        result = new bytes(end - start);
        assembly ("memory-safe") { mcopy(add(result, 32), add(add(text, 32), start), sub(end, start)) }
    }

    function wordStart(bytes memory text, uint256 end) private pure returns (uint256) {
        assembly ("memory-safe") {
            for {} end { end := sub(end, 1) } {
                let lower := or(and(mload(add(text, end)), 255), 32)
                if iszero(lt(sub(lower, 97), 26)) { break }
            }
        }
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
        bool course = tags & (1 << 85) != 0 || (end + 6 <= text.length && followsAny(text, end + 6, "with "));
        if (end > 5 && followsAny(text, end, "today")) end -= 6;
        else if (end > 15 && followsAny(text, end, "on the way home")) end -= 16;
        if (end > 10 && followsAny(text, end, "for dinner|for supper|for brunch")) { end -= 11; course = true; }
        else if (followsAny(text, end, "for lunch") && end > 9) { end -= 10; course = true; }
        else if (followsAny(text, end, "for breakfast") && end > 13) { end -= 14; course = true; }
        uint256 start = wordStart(text, end);
        if (end == start || end - start > 8 || followsAny(text, end, "a|an")) return false;
        uint256 at = start;
        uint8 color;
        if (start > 0 && text[start - 1] == " ") {
            uint256 before = wordStart(text, start - 1);
            color = shade(text, before, start - 1);
            if (color != 0) at = before;
        }
        if (followsAny(text, at, "an ")) at -= 3;
        else if (followsAny(text, at, "a ")) at -= 2;
        else if (followsAny(text, at, "some ")) at -= 5;
        if (!followsAny(text, at, "ate |eat |eating |having ") &&
            !(course && followsAny(text, at, "had "))) return false;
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
                    i + 7 <= text.length && followsAny(text, i + 7, "is my ")) {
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
                    followsAny(text, i + 6, "with ") && eat(f, text, i, tags)) {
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
            if (until > 8 && followsAny(text, until, "instead")) until -= 8;
            uint256 first = wordStart(text, until);
            if (first < until && text[first] >= "A" && text[first] <= "Z" && followsAny(text, first, "call me "))
                end = until;
        }
        while (end > 0 && (text[end-1] == "." || text[end-1] == "!" || text[end-1] == " ")) --end;
        if (tags & 2048 != 0) {
            if (end > 10 && followsAny(text, end, "by the way")) end -= 11;
            else if (end > 3 && followsAny(text, end, "btw")) end -= 4;
        }
        uint256 start = wordStart(text, end);
        if (start == end) return 0;
        bool replacing = start >= 12 && followsAny(text, start, "instead of ");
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
            uint256 until = end > 4 && followsAny(text, end, "now") ? end - 4 : end;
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
        if (previous == 36 && followsAny(text, end, "myself") && end > 7) {
            end -= 7;
            start = wordStart(text, end);
            tags |= 8;
        }
        if (tags & 8 != 0) {
            uint8 c = shade(text, start, end);
            if (c == 0) return 0;
            if (followsAny(text, start, "i prefer the color |i prefer the colour ") ||
                (tags & 256 != 0 && tags & 16 != 0 && followsAny(text, start, "is ")) ||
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
        else if (followsAny(text, at, "light ")) at -= 6;
        if (followsAny(text, at, "really ")) at -= 7;
        if (followsAny(text, at, "a ")) at -= 2;
        if (followsAny(text, at, "was ")) at -= 4;
        else if (followsAny(text, at, "is ")) at -= 3;
        else if (at != 0) return false;
        if (at != 0 && !followsAny(text, at, "it ") && !followsAny(text, at, bytes.concat(foodName(f.meal), " ")))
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

    function append(bytes memory text, bytes memory prefix, bytes memory value) private pure {
        assembly ("memory-safe") {
            let p := add(add(text, 32), mload(text))
            mcopy(p, add(prefix, 32), mload(prefix))
            p := add(p, mload(prefix))
            mcopy(p, add(value, 32), mload(value))
            p := add(p, mload(value))
            mstore8(p, 46)
            mstore8(add(p, 1), 32)
            mstore(text, sub(p, add(text, 30)))
        }
    }

    // One allocation: six prefixes and separators, 29 profile characters,
    // a meal (15), a color (6) and a mood (10) fit in 192 bytes.
    function summary(Facts memory f) private pure returns (bytes memory text) {
        text = new bytes(192);
        assembly ("memory-safe") { mstore(text, 0) }
        if (f.name.length != 0) append(text, "You go by ", f.name);
        if (f.place.length != 0) append(text, "You mentioned ", f.place);
        if (f.pet.length != 0) append(text, "Your pet is called ", f.pet);
        if (f.meal != 0) append(text, "You told me about your ", meal(f));
        if (f.favorite != 0) append(text, "Your favorite color is ", colorName(f.favorite));
        if (f.mood != 0) append(text, "You sounded ", moodName(f.mood));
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
