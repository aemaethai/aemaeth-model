// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ModelPage} from "../../model/contracts/Pages.sol";

/// Contrast two uncertain topics in a shared 1,024-channel semantic space.
/// Each bank has its own immutable directory: the entry's initcode and its
/// hot path need neither the extra page addresses nor the semantic weights.
contract Experts {
    address public immutable directory;
    uint256 private immutable count;
    uint256 private constant BUCKETS = 4096;
    uint256 private constant REVIEW_BUCKETS = 1024;
    uint256 private constant PAGE = 24575;
    error InvalidBank();

    constructor(bytes memory links) {
        if (links.length == 0 || links.length % 20 != 0) revert InvalidBank();
        uint256 header;
        assembly ("memory-safe") {
            extcodecopy(mload(add(links, 20)), 0, 1, 5)
            header := shr(216, mload(0))
        }
        uint256 size = header >> 16;
        count = uint16(header);
        uint256 n = links.length / 20;
        if (size == 0 || n != (size + PAGE - 1) / PAGE || 5 + indexSize() > PAGE)
            revert InvalidBank();
        for (uint256 i; i < n; ++i) {
            address page;
            assembly ("memory-safe") { page := mload(add(add(links, 20), mul(20, i))) }
            if (page.code.length != 1 + (i+1 == n ? size - i*PAGE : PAGE)) revert InvalidBank();
        }
        directory = address(new ModelPage(links));
    }

    // Three-byte offsets into this bank only. The first page contains the
    // entire index. Read the selected span, including a possible page split.
    function fetch(bytes memory links, bytes memory index, uint256 slot) private view returns (bytes memory out) {
        uint256 first;
        uint256 size;
        assembly ("memory-safe") {
            let p := add(add(index, 32), mul(slot, 3))
            first := shr(232, mload(p))
            size := sub(shr(232, mload(add(p, 3))), first)
        }
        if (size > PAGE) revert InvalidBank();
        out = new bytes(size);
        assembly ("memory-safe") {
            let dest := add(out, 32)
            let page := add(add(links, 21), mul(20, div(first, PAGE)))
            let offset := mod(first, PAGE)
            let left := sub(PAGE, offset)
            extcodecopy(mload(page), dest, add(offset, 1), size)
            if lt(left, size) {
                extcodecopy(mload(add(page, 20)), add(dest, left), 1, sub(size, left))
            }
        }
    }

    // Four lanes of 256 independent bit-sliced counters. At most 18 words
    // times seven votes = 126. No carry can escape the seven planes.
    function attend(uint256[28] memory sums, bytes memory bucket, uint256 key) private pure returns (uint256 weight) {
        assembly ("memory-safe") {
            let end := add(add(bucket, 32), mload(bucket))
            for { let p := add(bucket, 32) } lt(p, end) { p := add(p, 133) } {
                let record := mload(p)
                if eq(shr(224, record), key) {
                    weight := and(byte(4, record), 7)
                    let v := add(p, 5)
                    for { let lane := sums } lt(lane, add(sums, 896)) { lane := add(lane, 224) } {
                        let bits := mload(v)
                        v := add(v, 32)
                        let carry := 0
                        let w := weight
                        for { let a := lane } or(w, carry) { a := add(a, 32) } {
                            let x := and(bits, sub(0, and(w, 1)))
                            let y := mload(a)
                            let z := xor(x, y)
                            mstore(a, xor(z, carry))
                            carry := or(and(x, y), and(z, carry))
                            w := shr(1, w)
                        }
                    }
                    break
                }
            }
        }
    }

    function ones(uint256 x) private pure returns (uint256 n) {
        assembly ("memory-safe") {
            let full := eq(x, not(0))
            x := sub(x, and(shr(1, x), div(not(0), 3)))
            x := add(and(x, div(not(0), 5)), and(shr(2, x), div(not(0), 5)))
            x := and(add(x, shr(4, x)), div(not(0), 17))
            n := add(shl(8, full), byte(0, mul(x, div(not(0), 255))))
        }
    }

    // Compare all channels to half the weight, least significant plane first.
    // The second half masks tied channels out of every dot product.
    function pool(uint256[28] memory sums, uint256 total, uint256[8] memory query) private pure returns (uint256 active) {
        for (uint256 j; j < 4; ++j) {
            uint256 higher;
            uint256 mask = total & 1 == 0 ? 0 : type(uint256).max;
            for (uint256 k; k < 7; ++k) {
                uint256 plane = sums[j * 7 + k];
                if ((total >> (k+1)) & 1 == 0) {
                    higher |= plane;
                    mask |= plane;
                } else {
                    higher &= plane;
                    mask |= ~plane;
                }
            }
            query[j] = higher;
            query[j+4] = mask;
            active += ones(mask);
        }
    }

    function distance(uint256[8] memory q, bytes memory head, uint256 index) private pure returns (uint256) {
        uint256 a;
        uint256 b;
        uint256 c;
        uint256 d;
        assembly ("memory-safe") {
            let v := add(add(head, 34), shl(7, index))
            a := and(xor(mload(q), mload(v)), mload(add(q, 128)))
            b := and(xor(mload(add(q, 32)), mload(add(v, 32))), mload(add(q, 160)))
            c := and(xor(mload(add(q, 64)), mload(add(v, 64))), mload(add(q, 192)))
            d := and(xor(mload(add(q, 96)), mload(add(v, 96))), mload(add(q, 224)))
        }
        return ones(a) + ones(b) + ones(c) + ones(d);
    }

    // Combine the learned center, nearest support and average support. A
    // close match to a counterexample vetoes the expert, not its competitor.
    function score(uint256[8] memory q, bytes memory head) private pure returns (uint256 cost, bool allowed) {
        uint256 positive = uint8(head[0]);
        uint256 best = 1025;
        uint256 negative = 1025;
        uint256 sum;
        uint256 end = positive + uint8(head[1]);
        for (uint256 i = 1; i <= end; ++i) {
            uint256 d = distance(q, head, i);
            if (i <= positive) {
                if (d < best) best = d;
                sum += d;
            } else if (d < negative) negative = d;
        }
        cost = distance(q, head, 0) + best + sum / positive;
        allowed = best + 40 <= negative;
    }

    function indexSize() private view returns (uint256) {
        return 3 * (BUCKETS + 2 * count + REVIEW_BUCKETS + 1);
    }

    function offsets(bytes memory links) private view returns (bytes memory index) {
        index = new bytes(indexSize());
        assembly ("memory-safe") {
            extcodecopy(mload(add(links, 21)), add(index, 32), 6, mload(index))
        }
    }

    function heading(uint256 id) private view returns (string memory) {
        if (id >= count) return "";
        bytes memory links = directory.code;
        bytes memory head = fetch(links, offsets(links), BUCKETS + id);
        if (head.length == 0) return "";
        uint256 skip = 2 + 128 * (1 + uint256(uint8(head[0])) + uint8(head[1]));
        // Return a view of the trailing title. The keys aren't needed again.
        assembly ("memory-safe") {
            let size := sub(mload(head), skip)
            head := add(head, skip)
            mstore(head, size)
        }
        return string(head);
    }

    /// Accept only a whole-turn confirmation, never the opening of a new
    /// question. Check the proposed ID because the caller owns the context.
    function confirm(bytes calldata input, uint256 id) external view returns (uint256) {
        if (input.length > 32) return 0;
        bytes32 value;
        uint256 n;
        for (uint256 i; i < input.length; ++i) {
            uint8 c = uint8(input[i]);
            if (c == 32 || c == 33 || c == 44 || c == 46) continue;
            c |= 32;
            if (c < 97 || c > 122) return 0;
            value |= bytes32(bytes1(c)) >> (n++ * 8);
        }
        if (value == "no" || value == "nope") return 1;
        if (value != "yes" && value != "yeah" && value != "yep" && value != "yesplease" &&
            value != "sure" && value != "tellmemore") return 0;
        return bytes(heading(id)).length != 0 ? id : 0;
    }

    // Only copy short alphabetic words selected by the router, never an
    // arbitrary prompt, a number, or part of a multibyte character.
    function focus(bytes calldata input, uint16 span) private pure returns (string memory) {
        uint256 start = span >> 8;
        uint256 end = start + uint8(span);
        if (end > input.length || end - start < 2 || end - start > 24) return "";
        for (uint256 i = start; i < end; ++i) {
            uint8 c = uint8(input[i]) | 32;
            if (c < 97 || c > 122) return "";
        }
        return string(input[start:end]);
    }

    // A name missing from the vocabulary is often the point of the
    // question. Only quote a trailing, space-delimited name (one or two
    // title-case words, 24 ASCII bytes total), never the entire input.
    function trailingName(bytes calldata input) private pure returns (bytes calldata) {
        uint256 end = input.length;
        while (end > 0) {
            bytes1 c = input[end - 1];
            if (c != " " && c != "?" && c != "!" && c != ".") break;
            --end;
        }
        uint256 start = end;
        for (uint256 i; i < 2 && start > 1; ++i) {
            uint256 last = start - i;
            uint256 p = last;
            while (p > 1 && end - p < 24 && input[p - 1] >= "a" && input[p - 1] <= "z") --p;
            if (p == last || p < 2 || end - p >= 24 || input[p - 2] != " " ||
                input[p - 1] < "A" || input[p - 1] > "Z") break;
            start = p - 1;
        }
        return input[start:end];
    }

    /// Low 16 bits: open lesson, 1 for a scope mismatch, or 0 for no
    /// suggestion. Two optional word spans describe conflicting evidence.
    function clarify(bytes calldata input, uint256 hint) external view returns (string memory) {
        uint256 id = uint16(hint);
        if (id == 1) return "I only know a few dates in US presidential history. I can't verify that one.";
        if (id > 1) {
            string memory title = heading(id);
            if (bytes(title).length != 0)
                return string.concat('Did you mean "', title, '"? If so, say yes and I can explain it.');
        }
        uint16 first = uint16(hint >> 16);
        uint16 second = uint16(hint >> 32);
        if (second != 0 && second < first) (first, second) = (second, first);
        string memory a = focus(input, first);
        string memory b = focus(input, second);
        if (bytes(a).length != 0 && bytes(b).length != 0) {
            // Keep the relation intact when the prompt supplied a noun phrase.
            uint256 at = (first >> 8) + bytes(a).length;
            if (at + 4 == second >> 8 && bytes4(input[at:at+4]) == " of ")
                return string.concat("I don't know the ", a, " of ", b, " yet. I'd rather not guess.");
        }
        bytes calldata name = trailingName(input);
        uint256 kind = hint >> 48;
        if (kind != 0) {
            string memory field = kind == 1 ? "count" : kind == 2 ? "date" : "amount";
            if (name.length != 0)
                return string.concat("I don't have a reliable ", field, " for ", string(name), ".");
            return string.concat("I don't know that ", field, ". I'd rather not give you a wrong number.");
        }
        if (name.length != 0)
            return string.concat("I don't know enough about ", string(name), " to answer that. What made you curious?");
        if (bytes(a).length != 0 && bytes(b).length != 0)
            return string.concat('I picked up on "', a, '" and "', b, '". How do they fit together in your question?');
        if (bytes(a).length != 0)
            return string.concat('I caught "', a, '", but I might be missing your point. Could you give me an example?');
        bool digits;
        for (uint256 i; i < input.length; ++i) {
            uint8 c = uint8(input[i]);
            if (c >= 48 && c <= 57) digits = true;
            if ((c | 32) >= 97 && (c | 32) <= 122)
                return "I'm listening. Could you put that another way, or tell me what you're curious about?";
        }
        if (digits) return "I see numbers, but I can't tell what to calculate. Which operation did you mean?";
        return "I'm here. What would you like to talk about?";
    }

    // Four uint16 lengths, then sorted keys for units, counted subjects,
    // supporting vocabulary, date anchors and amount anchors.
    function contains(bytes memory data, uint256 lo, uint256 hi, uint256 key) private pure returns (bool) {
        while (lo < hi) {
            uint256 mid = (lo + hi) >> 1;
            uint256 h;
            assembly ("memory-safe") { h := shr(224, mload(add(add(data, 40), shl(2, mid)))) }
            if (h == key) return true;
            if (h < key) lo = mid + 1;
            else hi = mid;
        }
        return false;
    }

    function supportsRequest(bytes memory links, bytes memory index, uint256 topic,
                             uint256[] calldata keys, uint256 request) private view returns (bool) {
        uint256 kind = uint8(request >> 8);
        if (kind == 0) return true;
        bytes memory evidence = fetch(links, index, BUCKETS + count + topic);
        if (evidence.length == 0) return false;
        uint256 pos = uint8(request);
        if (pos >= keys.length) return false;
        uint256 header = uint64(bytes8(evidence));
        uint256 heads = (header >> 48) & 0x7fff;
        uint256 refs = heads + uint16(header >> 32);
        uint256 support = refs + uint16(header >> 16);
        uint256 amounts = support + uint16(header);
        uint256 subject = uint32(request >> 16);
        if (kind == 1) {
            if (heads == 0) return false;
            if (!contains(evidence, 0, heads, keys[pos])) {
                if (pos + 1 >= keys.length ||
                    !contains(evidence, 0, heads, uint32(uint256(uint32(keys[pos])) * 16777619 ^ keys[pos+1])))
                    return false;
            }
            if (subject != 0 && !contains(evidence, heads, refs, subject)) return false;
        } else if (subject != 0 && !contains(evidence, refs, support, subject)) return false;

        // Slot zero holds global binding words and the original classifier's
        // common words. Independent of subsequent practice and reranking.
        bytes memory shared = fetch(links, index, BUCKETS + count);
        uint256 names = uint16(bytes2(shared));
        uint256 content = request >> 56;
        bool anchored = kind == 1;
        bool explaining;
        for (uint256 i; i < keys.length; ++i) {
            uint256 key = keys[i];
            if (!anchored) {
                anchored = kind == 2 ? contains(evidence, support, amounts, key)
                                     : contains(evidence, amounts, evidence.length / 4 - 2, key);
                // "How does a wallet know how much ...?" asks about
                // a mechanism. Only a lesson with no number and a subject
                // established before "how much" may explain it this way.
                explaining = anchored && kind == 3 && header >> 63 != 0 && i + 2 < pos;
            }
            if (kind == 1 && contains(shared, 0, names, key)) {
                if (!contains(evidence, heads, refs, key)) return false;
            } else if ((content >> i) & 1 != 0 && (kind != 1 || i != pos) &&
                       !contains(shared, names, shared.length / 4 - 2, key) &&
                       !contains(evidence, refs, support, key) &&
                       (!explaining || contains(shared, 0, names, key))) return false;
        }
        return anchored;
    }

    /// Check the requested unit, operation and referent on the final
    /// selection, never an alternative proposed only for having a number.
    function accepts(uint256[] calldata keys, uint256 panel) external view returns (bool) {
        uint256 topic = uint16(panel);
        if (topic < 2 || topic >= count || keys.length > 18) return false;
        bytes memory links = directory.code;
        return supportsRequest(links, offsets(links), topic, keys, panel >> 48);
    }

    /// Up to four (uint16 topic, uint16 score) lanes, strongest first,
    /// starting at the low end. Return the best two in the same format.
    /// A signed residual restores negative evidence lost to sparse pruning.
    /// The other bit independently credits direct support for the subject.
    function rank(uint256[] calldata keys, uint256 panel) external view returns (uint256) {
        if (keys.length > 18) return 0;
        int256[4] memory scores;
        uint256 n;
        for (uint256 rest = panel; rest != 0 && n < 4; rest >>= 32) {
            uint256 topic = uint16(rest);
            if (topic < 2 || topic >= count) return 0;
            scores[n++] = int256(uint256(uint16(rest >> 16)));
        }
        bytes memory links = directory.code;
        bytes memory index = offsets(links);
        uint256 stride = count + 5;
        for (uint256 i; i < keys.length; ++i) {
            uint256 key = uint32(keys[i]);
            uint256 j;
            while (j < i && keys[j] != key) ++j;
            if (j != i) continue;
            bytes memory bucket = fetch(links, index, BUCKETS + 2 * count + (key >> 22));
            for (uint256 p; p < bucket.length; p += stride) {
                uint256 h;
                assembly ("memory-safe") { h := shr(224, mload(add(add(bucket, 32), p))) }
                if (h != key) continue;
                uint256 weight = uint8(bucket[p + 4]);
                for (uint256 k; k < n; ++k) {
                    uint256 b = uint8(bucket[p + 5 + uint16(panel >> (32*k))]);
                    scores[k] += int256(((b & 127) ^ 64) + (b >> 7) * weight) - 64;
                }
                break;
            }
        }
        uint256 best;
        uint256 second;
        for (uint256 i; i < n; ++i) {
            if (scores[i] <= 0) continue;
            uint256 score_ = uint256(scores[i]);
            uint256 item = (score_ << 16) | uint16(panel >> (32*i));
            if (score_ > best >> 16) {
                second = best;
                best = item;
            } else if (score_ > second >> 16) {
                second = item;
            }
        }
        return best | second << 32;
    }

    /// Shortlist: two uint16 topic IDs, then the lexical lead in bits 32..55.
    /// Zero abstains. No unrelated topic can enter through this second stage.
    function choose(uint256[] calldata keys, uint256 shortlist) external view returns (uint256) {
        uint256 first = uint16(shortlist);
        uint256 second = uint16(shortlist >> 16);
        if (first >= count || second >= count || keys.length < 2 || keys.length > 18) return 0;
        bytes memory links = directory.code;
        return compare(links, offsets(links), keys, shortlist);
    }

    function compare(bytes memory links, bytes memory index, uint256[] calldata keys,
                     uint256 shortlist) private view returns (uint256) {
        uint256 first = uint16(shortlist);
        uint256 second = uint16(shortlist >> 16);
        uint256[28] memory sums;
        uint256 total;
        uint256 known;
        for (uint256 i; i < keys.length; ++i) {
            uint256 key = uint32(keys[i]);
            uint256 weight = attend(sums, fetch(links, index, key >> 20), key);
            if (weight != 0) { total += weight; ++known; }
        }
        if (known < 2) return 0;
        uint256[8] memory q;
        uint256 active = pool(sums, total, q);
        bytes memory a = fetch(links, index, BUCKETS + first);
        bytes memory b = fetch(links, index, BUCKETS + second);
        if (a.length == 0 || b.length == 0) return 0;
        (uint256 left, bool acceptLeft) = score(q, a);
        (uint256 right, bool acceptRight) = score(q, b);
        uint256 advantage = 4 * ((shortlist >> 32) & 0xffffff);
        // Require absolute evidence and separation. Reversing the lexical
        // ordering requires more evidence than confirming it.
        if (acceptLeft && left + 360 <= active * 3 / 2 && left + 128 <= right + advantage) return first;
        if (acceptRight && right + 390 <= active * 3 / 2 && right + advantage + 192 <= left) return second;
        return 0;
    }
}
