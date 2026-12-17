// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Full 32-bit FNV keys, signed votes, ordered rules and association edges.
/// The immutable page streams are produced by router.py.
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
        int256[] values;
        uint256 tags;
    }

    // STOP, class count, 128 common votes, five short rows, 257 uint24
    // boundaries. A nonmatching key skips its entire payload in one step.
    function add(bytes memory page, uint32 key, Scores memory out) private pure returns (bool found) {
        assembly ("memory-safe") {
            let base := add(page, 32)
            let range := mload(add(add(page, 289), mul(3, byte(28, key))))
            let p := add(base, and(shr(24, range), 0xffffff))
            let limit := add(base, and(range, 0xffffff))
            let suffix := 0
            let target := and(key, 0xffffff)
            for {} lt(p, limit) {} {
                let header := shr(232, mload(p))
                let code := and(header, 15)
                let delta := shr(4, header)
                p := add(p, 3)
                let size := sub(code, 4)
                if lt(code, 5) { size := 0 }
                if eq(code, 15) {
                    let extra := byte(0, mload(p))
                    p := add(p, 1)
                    delta := or(shl(3, delta), shr(5, extra))
                    size := and(extra, 31)
                }
                suffix := add(suffix, delta)
                if gt(suffix, target) { break }
                if eq(suffix, target) {
                    if iszero(size) {
                        p := add(add(base, 258), mul(code, 5))
                        size := byte(0, mload(p))
                        p := add(p, 1)
                    }
                    // One-byte dictionary references or literal 15-bit votes.
                    // Even a zero vote marks the feature as familiar.
                    let end := add(p, size)
                    for {} lt(p, end) {} {
                        let pair := shr(240, mload(p))
                        p := add(p, 2)
                        if gt(pair, 0x7fff) {
                            pair := shr(240, mload(add(add(base, 2), shl(1, and(shr(8, pair), 127)))))
                            p := sub(p, 1)
                        }
                        let id := shr(8, pair)
                        switch id
                        case 127 {
                            let tags := add(out, 32)
                            mstore(tags, or(mload(tags), shl(and(pair, 255), 1)))
                        }
                        default {
                            let at := add(add(mload(out), 32), shl(5, id))
                            mstore(at, add(mload(at), signextend(0, pair)))
                        }
                    }
                    found := 1
                    break
                }
                p := add(p, size)
            }
        }
    }

    // Each list contains bit positions, not masks. Test required bits first:
    // most rules miss on the first byte. An empty prior list accepts any turn.
    function decide(bytes memory page, uint256 end, uint256 tags, uint8 prior) internal pure returns (uint8 result) {
        assembly ("memory-safe") {
            result := 255
            let limit := sub(add(page, end), 2)
            let next := sub(limit, and(mload(add(page, end)), 65535))
            for {} lt(next, limit) {} {
                let p := add(next, 4)
                let head := mload(p)
                let yes := add(p, and(shr(16, head), 255))
                let no := add(yes, and(shr(8, head), 255))
                next := add(no, and(head, 255))
                for {} lt(p, yes) {} {
                    p := add(p, 1)
                    if iszero(and(tags, shl(and(mload(p), 255), 1))) { p := 0 break }
                }
                if iszero(p) { continue }
                for {} lt(p, no) {} {
                    p := add(p, 1)
                    if and(tags, shl(and(mload(p), 255), 1)) { p := 0 break }
                }
                if iszero(p) { continue }
                if lt(p, next) {
                    for {} lt(p, next) {} {
                        p := add(p, 1)
                        if eq(and(mload(p), 255), and(prior, 255)) { p := 0 break }
                    }
                    if p { continue }
                }
                result := and(shr(24, head), 255)
                break
            }
        }
    }

    // Two 36-bit entries per nine bytes: 24-bit suffix, 12-bit concept.
    function concept(bytes memory page, uint256 root, uint32 key) private pure returns (uint256 term) {
        assembly ("memory-safe") {
            term := 0xffff
            let base := add(page, root)
            let range := mload(add(add(base, 4), shl(1, byte(28, key))))
            let end := mul(9, and(range, 65535))
            let target := and(key, 0xffffff)
            for { let p := mul(9, and(shr(16, range), 65535)) } lt(p, end) { p := add(p, 9) } {
                let entry := mload(add(add(base, 519), shr(1, p)))
                entry := shr(shl(2, iszero(and(p, 1))), entry)
                let suffix := and(shr(12, entry), 0xffffff)
                if eq(suffix, target) { term := and(entry, 4095) break }
                if gt(suffix, target) { break }
            }
        }
    }

    // Both classifiers split on non-ASCII-alphanumerics. Consume one
    // separator after each word so predict can still see punctuation.
    function word(bytes memory text, uint256 cursor, uint256 prefix)
        private pure returns (uint256 next, uint32 hash, uint256 size, uint256 flags)
    {
        assembly ("memory-safe") {
            hash := 2166136261
            next := cursor
            for {} lt(next, mload(text)) {} {
                next := add(next, 1)
                let chunk := mload(add(text, next))
                let c := and(chunk, 255)
                if lt(sub(c, 65), 26) { c := add(c, 32) }
                if iszero(lt(sub(c, 97), 26)) {
                    if iszero(lt(sub(c, 48), 10)) {
                        if size { break }
                        continue
                    }
                    flags := or(flags, shl(254, 1))
                }
                if and(eq(size, 1), and(eq(c, 120), eq(byte(30, chunk), 48))) {
                    flags := or(flags, shl(255, 1))
                }
                if lt(size, prefix) { hash := and(mul(xor(hash, c), 16777619), 0xffffffff) }
                size := add(size, 1)
            }
        }
    }

    // Match both ordinary word pairs and (previous chapter, word) pairs.
    // Virtual nodes occupy the beginning of the first bitset word and have
    // no outgoing edges, so they never need entries in the work list.
    function associate(bytes memory page, bytes memory prompt, uint8 prior)
        internal pure returns (uint8 topic, uint256 best, bool contextual)
    {
        uint256 root;
        uint256 graph;
        uint256 classes;
        uint256[16] memory seen; // all 4096 possible 12-bit concepts
        assembly ("memory-safe") {
            // Terminal cue offset, graph class count, 257 lexicon boundaries,
            // packed lexicon and the 128-entry edge prefix table.
            root := add(1, and(mload(add(page, 1054)), 0xffffff))
            classes := and(mload(add(page, root)), 255)
            let words := and(mload(add(add(page, root), 514)), 65535)
            graph := add(add(add(page, root), 802), shr(1, add(mul(words, 9), 1)))
        }
        // A 256-byte prompt contains at most 128 words. Ignore repeated
        // aliases and keep the order of the first occurrence of each term.
        uint256[128] memory terms;
        uint256 count;
        seen[0] = 1 << classes;
        if (prior < classes) seen[0] |= 1 << prior;
        uint256 cursor;
        while (cursor < prompt.length) {
            uint32 hash;
            uint256 size;
            (cursor, hash, size,) = word(prompt, cursor, 256);
            if (size == 0) break;
            uint256 term = concept(page, root, hash);
            if (term == type(uint16).max) continue;
            assembly ("memory-safe") {
                let slot := add(seen, shl(5, shr(8, term)))
                let bit := shl(and(term, 255), 1)
                if iszero(and(mload(slot), bit)) {
                    mstore(slot, or(mload(slot), bit))
                    mstore(add(terms, shl(5, count)), term)
                    count := add(count, 1)
                }
            }
        }
        if (count == 0) return (UNKNOWN, 0, false);
        uint256[128] memory scores;
        uint256 linked;
        uint256 second;
        // The group pointer addresses the first bit of sixteen adjacent
        // rows. Read backwards for the preceding lengths (in bits).
        assembly ("memory-safe") {
            function rowRange(index, term) -> start, end {
                let pointer := mload(add(sub(index, 29), mul(3, shr(4, term))))
                let p := add(index, and(pointer, 0xffffff))
                end := shl(3, p)
                let n := and(term, 15)
                for {} 1 { n := sub(n, 1) } {
                    let size := and(mload(sub(p, 32)), 255)
                    p := sub(p, 1)
                    if gt(size, 239) {
                        size := or(shl(8, and(size, 15)), and(mload(sub(p, 32)), 255))
                        p := sub(p, 1)
                    }
                    start := end
                    end := add(start, size)
                    if iszero(n) { break }
                }
            }
            // Neighbors take 8, 12 or 16 bits. A prefix then selects a
            // five-bit weight and whether to reuse the preceding topic.
            // Decode in order even when the neighbor isn't in the prompt.
            function edge(p, table, last) -> next, other, id, weight {
                let bits := shl(and(p, 7), mload(shr(3, p)))
                other := byte(0, bits)
                let width := 8
                if gt(other, 223) {
                    width := 12
                    other := add(224, byte(0, shl(4, bits)))
                    if eq(shr(252, bits), 15) {
                        width := 16
                        other := and(shr(240, bits), 4095)
                    }
                }
                bits := shl(width, bits)
                let entry := mload(add(table, shl(1, shr(249, bits))))
                let size := byte(0, entry)
                let symbol := byte(1, entry)
                if iszero(size) {
                    size := 13
                    symbol := and(shr(243, bits), 63)
                }
                next := add(p, add(width, size))
                weight := shl(2, and(symbol, 31))
                id := last
                if iszero(and(symbol, 32)) {
                    id := shr(249, shl(size, bits))
                    next := add(next, 7)
                }
            }
            let previous := and(prior, 255)
            let end := add(terms, shl(5, count))
            for { let i := terms } lt(i, end) { i := add(i, 32) } {
                let p, limit := rowRange(graph, mload(i))
                let id := 0
                for {} lt(p, limit) {} {
                    let other, weight
                    p, other, id, weight := edge(p, sub(graph, 256), id)
                    if iszero(and(mload(add(seen, shl(5, shr(8, other)))), shl(and(other, 255), 1))) { continue }
                    if and(eq(other, previous), lt(previous, classes)) { linked := or(linked, shl(id, 1)) }
                    let at := add(scores, shl(5, id))
                    let value := add(mload(at), weight)
                    mstore(at, value)
                    switch gt(value, best)
                    case 1 {
                        if iszero(eq(id, topic)) { second := best }
                        topic := id
                        best := value
                    }
                    default {
                        if and(iszero(eq(id, topic)), gt(value, second)) { second := value }
                    }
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
        Scores memory out = Scores(new int256[](uint8(page[1])), 0);
        uint32 previous;
        uint256 words;
        uint256 i;
        unchecked {
            while (i < prompt.length) {
                uint32 hash;
                uint256 length;
                uint256 flags;
                (i, hash, length, flags) = word(prompt, i, prefix);
                if (length == 0) break;
                if (flags & HEX_INPUT != 0) return (UNKNOWN, HEX_INPUT, 0, 0);
                out.tags |= flags;
                if (!add(page, hash, out) && length > 2) ++unfamiliar;
                // A social filler does not break a learned pair. Bit 15
                // belongs to consensus in History.
                if (prefix == 5 && out.tags & (1 << 15) != 0) {
                    out.tags &= ~(uint256(1) << 15);
                    continue;
                }
                if (previous != 0) add(page, previous * 31 + hash, out);
                // Preserve the final punctuation + " axeos" pair.
                bool boundary = ((1 << 46) | (1 << 63) | (1 << 33)) & (1 << uint8(prompt[i-1])) != 0;
                previous = prefix == 5 && boundary && i + 6 < prompt.length ? 0 : hash;
                ++words;
            }
        }
        // History learns a separate vote for a term used as the entire question.
        if (words == 1 && prefix == 256) add(page, ~previous, out);
        // Scores have at most two short lists of int8 votes per prompt
        // byte. The largest sum and the margin both fit in int32.
        assembly ("memory-safe") {
            let values := mload(out)
            let end := add(values, shl(5, mload(values)))
            best := signextend(3, 0x80000000)
            let second := best
            for { let p := values } lt(p, end) { p := add(p, 32) } {
                let score := mload(add(p, 32))
                switch sgt(score, best)
                case 1 {
                    second := best
                    best := score
                    topic := shr(5, sub(p, values))
                }
                default { if sgt(score, second) { second := score } }
            }
            if or(slt(best, signextend(3, minimum)), slt(sub(best, second), signextend(3, margin))) {
                topic := 255
            }
            tags := mload(add(out, 32))
        }
    }
}
