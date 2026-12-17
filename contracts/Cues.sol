// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Full 32-bit keys bucketed by their first byte. A three-byte suffix is
/// followed by (topic, int8 weight) pairs; bit 7 terminates each row.
library Cues {
    uint8 internal constant UNKNOWN = 255;
    uint256 internal constant HEX_INPUT = 1 << 255;
    uint256 internal constant NUMBER = 1 << 254;

    // Bit 253 follows the last of the 31 six-bit profile characters. For a
    // chapter with two meanings, retain which relation to compare across chains.
    uint256 internal constant ALTERNATE = 1 << 253;
    // The two remaining bits remember an interrupted joke or story. Unlike
    // the chapter pointer they expire on a switch to a different subject.
    uint256 internal constant HOOK = uint256(3) << 254;

    // The low byte is the latest answer. During small talk the next byte keeps
    // the last sourced subject (high bit set) or seven bits of sampling entropy.
    function focus(uint256 context) internal pure returns (uint8) {
        uint8 recent = uint8(context);
        if (recent < 128) recent = uint8(context >> 8);
        return recent >= 128 ? recent : 0;
    }

    struct Scores {
        int32[] values;
        uint256 tags;
    }

    // After STOP: class count and 257 uint24 offsets. The terminal offset
    // also points at the second (order-independent) classifier.
    function add(bytes memory page, uint32 key, Scores memory out) private pure returns (bool) {
        uint256 p;
        uint256 limit;
        assembly ("memory-safe") {
            let range := mload(add(add(page, 8), mul(3, shr(24, and(key, 0xffffffff)))))
            p := and(shr(24, range), 0xffffff)
            limit := and(range, 0xffffff)
        }
        while (p < limit) {
            uint24 suffix;
            assembly ("memory-safe") { suffix := and(mload(add(add(page, p), 3)), 0xffffff) }
            if (suffix > uint24(key)) return false;
            // Offsets are uint24. Each row ends with a high-bit marker
            // and a prompt contributes at most two int8 votes per byte.
            unchecked {
                p += 3;
                if (suffix == uint24(key)) {
                    for (;;) {
                        uint256 pair = u16(page, p);
                        uint256 which = (pair >> 8) & 127;
                        if (which == 127) out.tags |= 1 << (pair & 255);
                        else out.values[which] += int8(uint8(pair));
                        if (pair >= 32768) return true;
                        p += 2;
                    }
                }
            }
            // Skip a nonmatching row without unpacking its weights.
            assembly ("memory-safe") {
                for { } 1 { } {
                    let last := and(mload(add(add(page, p), 1)), 128)
                    p := add(p, 2)
                    if last { break }
                }
            }
        }
        return false;
    }

    function u16(bytes memory page, uint256 at) private pure returns (uint256 value) {
        assembly ("memory-safe") { value := and(mload(add(add(page, at), 2)), 65535) }
    }

    function u24(bytes memory page, uint256 at) private pure returns (uint256 value) {
        assembly ("memory-safe") { value := and(mload(add(add(page, at), 3)), 0xffffff) }
    }

    // Final uint16 length, then read the preceding fixed-width conditions.
    // Each row: result byte, mask, required bits and previous-topic bitset.
    // The writer guarantees that even the last mask ends before the footer.
    function decide(bytes memory page, uint256 end, uint256 tags, uint8 prior) internal pure returns (uint8 result) {
        assembly ("memory-safe") {
            result := 255
            let previous := shl(and(prior, 255), 1)
            let limit := add(add(page, 30), end)
            let p := sub(limit, and(mload(add(page, end)), 65535))
            for {} lt(p, limit) { p := add(p, 97) } {
                if eq(and(tags, mload(add(p, 1))), mload(add(p, 33))) {
                    if and(previous, mload(add(p, 65))) {
                        result := byte(0, mload(p))
                        break
                    }
                }
            }
        }
    }

    // Multiple inflections can point to one concept. Match it only once.
    function concept(bytes memory page, uint256 root, uint32 key) private pure returns (uint256) {
        // A uint24 graph base plus a uint16 offset always fits a word.
        unchecked {
            uint256 bucket = root + 2 * uint256(key >> 24);
            uint256 p = root + u16(page, bucket);
            uint256 end = root + u16(page, bucket + 2);
            for (; p < end; p += 5) {
                uint256 row;
                assembly ("memory-safe") { row := and(mload(add(add(page, p), 5)), 0xffffffffff) }
                if (row >> 16 == uint24(key)) return uint16(row);
                if (row >> 16 > uint24(key)) break;
            }
        }
        return type(uint16).max;
    }

    // Match both ordinary word pairs and (previous chapter, word) pairs.
    // Virtual nodes occupy the beginning of the first bitset word and have
    // no outgoing edges, so they never need entries in the work list.
    function associate(bytes memory page, bytes memory prompt, uint8 prior)
        internal pure returns (uint8 topic, uint256 best, bool contextual)
    {
        uint256 at = u24(page, 2 + 3 * 256);
        uint8 classes = uint8(page[at]);
        uint256 root;
        uint256 graph;
        uint256[] memory seen;
        uint256[] memory terms;
        uint256 count;
        // Prompts are at most 256 bytes. A nonempty term needs at least
        // one byte and a separator; the final term can end at the sentinel.
        unchecked {
            root = at + 1;
            graph = root + u16(page, root + 512);
            uint256 concepts = (root + u24(page, graph) - graph) / 3 - 1;
            seen = new uint256[]((concepts + 255) / 256);
            seen[0] = 1 << classes;
            if (prior < classes) seen[0] |= 1 << prior;
            terms = new uint256[]((prompt.length + 1) / 2);
            uint32 hash = 2166136261;
            bool inWord;
            for (uint256 i; i <= prompt.length; ++i) {
                uint8 c = i == prompt.length ? 0 : uint8(prompt[i]);
                // Unsigned subtraction wraps below the first ASCII character.
                if (c - 65 < 26) c += 32;
                if (c - 97 < 26 || c - 48 < 10) {
                    hash = (hash ^ c) * 16777619;
                    inWord = true;
                } else if (inWord) {
                    uint256 term = concept(page, root, hash);
                    if (term != type(uint16).max) {
                        uint256 bit = 1 << (term & 255);
                        if (seen[term >> 8] & bit == 0) {
                            seen[term >> 8] |= bit;
                            terms[count++] = term;
                        }
                    }
                    hash = 2166136261;
                    inWord = false;
                }
            }
        }
        if (count == 0) return (UNKNOWN, 0, false);
        uint256[] memory scores = new uint256[](classes);
        uint256 linked;
        uint256 second;
        // All offsets are 24-bit, terms are uint16. Each three-byte edge
        // contributes at most 124 once, even if the user repeats a word.
        unchecked {
            for (uint256 i; i < count; ++i) {
                uint256 row = graph + 3 * terms[i];
                uint256 end = root + u24(page, row + 3);
                for (uint256 p = root + u24(page, row); p < end; p += 3) {
                    // 12-bit neighbor ID, 7-bit class, 5-bit weight.
                    uint256 edge = u24(page, p);
                    uint256 other = edge >> 12;
                    if (seen[other >> 8] & (1 << (other & 255)) == 0) continue;
                    uint8 id = uint8((edge >> 5) & 127);
                    if (other == prior && prior < classes) linked |= 1 << id;
                    uint256 value = scores[id] += (edge & 31) << 2;
                    if (value > best) {
                        if (id != topic) second = best;
                        topic = id;
                        best = value;
                    } else if (id != topic && value > second) second = value;
                }
            }
        }
        if (best < second + 18) {
            // A tie can retain the subject but must not introduce a new one.
            if (prior >= classes || best < 100 || scores[prior] != best) return (UNKNOWN, 0, false);
            topic = prior;
        }
        contextual = linked & (1 << topic) != 0;
    }

    /// FNV-1a unigrams and adjacent pairs. The social model uses five-letter stems;
    /// history needs full words to distinguish, for instance, block from blockchain.
    function predict(bytes memory page, bytes memory prompt, uint256 prefix, int32 minimum, int32 margin)
        internal pure returns (uint8 topic, uint256 tags, int32 best, uint256 unfamiliar)
    {
        Scores memory out = Scores(new int32[](uint8(page[1])), 0);
        uint32 previous;
        uint32 hash = 2166136261;
        uint256 length;
        uint256 words;
        // The caller caps prompts at 256 bytes plus the two boundary
        // tokens. The 32-bit hashes and byte range checks wrap by design.
        unchecked {
            for (uint256 i; i <= prompt.length; ++i) {
                uint8 c = i == prompt.length ? 0 : uint8(prompt[i]);
                // Unsigned subtraction wraps below the first ASCII character.
                if (c - 65 < 26) c += 32;
                if (c - 97 < 26 || c - 48 < 10) {
                    // Leave identifiers, including malformed addresses, to the chain reader.
                    if (c == 120 && length == 1 && prompt[i - 1] == "0") return (UNKNOWN, HEX_INPUT, 0, 0);
                    if (c <= 57) out.tags |= NUMBER;
                    if (length < prefix) hash = (hash ^ c) * 16777619;
                    ++length;
                } else if (length > 0) {
                    if (!add(page, hash, out) && length > 2) ++unfamiliar;
                    // A social filler does not break a learned pair (e.g. "I'm
                    // honestly exhausted"). Bit 15 belongs to consensus in History.
                    if (prefix == 5 && out.tags & (1 << 15) != 0) {
                        out.tags &= ~(uint256(1) << 15);
                    } else {
                        if (previous != 0) add(page, previous * 31 + hash, out);
                        // "A call. You still there?" is not "call you".
                        // Preserve the final punctuation + " axeos" pair.
                        bool boundary = ((1 << 46) | (1 << 63) | (1 << 33)) & (1 << c) != 0;
                        previous = prefix == 5 && boundary && i + 7 < prompt.length ? 0 : hash;
                        ++words;
                    }
                    hash = 2166136261;
                    length = 0;
                }
            }
        }
        // History learns a separate vote for a term used as the entire question.
        if (words == 1 && prefix == 256) add(page, ~previous, out);
        best = type(int32).min;
        int32 second = best;
        // Both heads have 2..127 classes. Their top two int32 votes are
        // bounded by two int8 features per input byte and fit when subtracted.
        unchecked {
            for (uint8 j; j < out.values.length; ++j) {
                int32 value = out.values[j];
                if (value > best) { second = best; best = value; topic = j; }
                else if (value > second) second = value;
            }
            if (best < minimum || best - second < margin) topic = UNKNOWN;
        }
        return (topic, out.tags, best, unfamiliar);
    }
}
