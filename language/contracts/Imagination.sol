// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;
import {catalogue} from "./large/Atlas.sol";
import {TurnPolicy} from "./large/TurnPolicy.sol";

// Both decoders address aligned 32-byte rows, 767 per immutable page.
function read(bytes memory links, uint256 row) view returns (uint256 value) {
    assembly ("memory-safe") {
        let page := add(byte(1, mload(add(links, 32))), div(row, 767))
        let addr := mload(add(add(links, 22), mul(page, 20)))
        extcodecopy(addr, 0, add(1, shl(5, mod(row, 767))), 32)
        value := mload(0)
    }
}

// Only short profiles can lend space to a second actor. The last six-bit
// lane of a canonical profile is zero, a space or a letter, never 63.
uint256 constant STORY_MARK = uint256(63) << 247;
uint256 constant STORY_EXTRA = uint256(0x7ffff) << 234;
uint256 constant ACTION_ROOT = 25;
uint256 constant ACTIONS = 12;
uint256 constant PORTRAIT_ROOT = ACTION_ROOT + ACTIONS;
uint256 constant INDEX = 1 + (PORTRAIT_ROOT + 4 + 7) / 8;

function writing(uint256 context) pure returns (bool) {
    return uint8(context) >= 90 && uint8(context) < 96;
}

function paired(uint256 context) pure returns (bool) {
    return writing(context) && context & STORY_MARK == STORY_MARK;
}

/// Bounded, word-at-a-time creative decoder. Deployed once by the entry
/// constructor. The directory, weights and all inference stay in the EVM.
contract Imagination {
    address private immutable directory;
    uint256 private immutable base;
    uint256 private immutable policy;

    constructor(address pages, uint256 offset) {
        directory = pages;
        base = offset;
        policy = offset + (read(catalogue(pages), offset) >> 224);
    }

    struct Prompt {
        uint256[] words;
        uint256 count;
        uint256 flags;
        uint256 scores;
        uint256 neutral;
        uint256 phrase;
        uint256 used;
    }

    struct Actor {
        bytes name;
        uint256 id;
        uint256 embedding;
        bool plural;
    }

    struct Scene {
        bytes links;
        uint256 seed;
        uint256 style;
        uint256 action;
        uint256 variation;
        uint256 trace;
        uint256 scene;
        uint256 used;
        Actor first;
        Actor second;
        bytes text;
        uint256 length;
    }

    function lookup(bytes memory links, uint256 key) private view returns (uint256) {
        uint256 bucket = key >> 20;
        uint256 offset = base + INDEX + (bucket >> 4);
        uint256 pair = read(links, offset);
        uint256 shift = 16 * (15 - (bucket & 15));
        uint256 start = uint16(pair >> shift);
        uint256 end = shift == 0 ? read(links, offset + 1) >> 240 : uint16(pair >> (shift - 16));
        for (uint256 i = start; i < end; ++i) {
            uint256 row = read(links, base + i);
            if (row >> 224 == key) return row;
        }
        return 0;
    }

    // Replace the hash with the position in the original prompt. No bytes
    // outside a recognized alphabetic span can be copied into a generated line.
    function scan(bytes memory links, bytes calldata input, uint256 header) private view returns (Prompt memory p) {
        p.words = new uint256[]((input.length + 1) / 2);
        p.scores = uint64(header >> 128);
        p.neutral = 128;
        for (uint256 i; i < input.length; ++i) {
            uint256 start = i;
            uint256 key = 2166136261;
            assembly ("memory-safe") {
                for {} lt(i, input.length) { i := add(i, 1) } {
                    let c := or(32, byte(0, calldataload(add(input.offset, i))))
                    if iszero(lt(sub(c, 97), 26)) { break }
                    key := and(mul(xor(key, c), 16777619), 0xffffffff)
                }
            }
            if (start == i) continue;
            if (i - start > 24) { p.flags = 1024; return p; }
            uint256 w = lookup(links, key);
            p.phrase = uint32(p.phrase * 16777619 ^ key);
            // A modifier such as "lyrical" can describe several forms.
            // Keep it separate so it cannot override an explicit form.
            uint256 flags = uint16(w >> 208);
            uint256 forms = flags & 15;
            if (forms != 0 && forms & (forms - 1) != 0) flags = (flags ^ forms) | (forms << 16);
            p.flags |= flags;
            if ((w >> 208) & 512 == 0) p.used |= 1 << uint8(key);
            // High bytes carry event and theme metadata, not style votes.
            uint256 votes = (w >> 128) & 0x00ff00ff00ff00ff;
            if (votes != 0) { p.scores += votes; p.neutral += 128; }
            p.words[p.count++] = (start << 240) | (i << 224) | uint224(w);
        }
    }

    function genre(Prompt memory p) private pure returns (uint256 best) {
        // Regression chooses a style. Also require a request, rather than
        // treating a genre in a definition or a personal memory as an order.
        uint256 f = p.flags;
        uint256 requested = f & 15;
        if (requested & 14 == 0) requested |= f >> 16;
        uint256 opening = uint16(p.words[0] >> 208);
        // In "imagine a story", the explicit form outranks the broad verb.
        if (opening & 8192 != 0 && requested & 14 != 0) requested &= 14;
        if (opening & 32768 != 0 && f & 32 == 0) return 0;
        if (requested == 0) {
            // A conditional clause in an ordinary question isn't itself a
            // writing request. Look for a hypothetical premise at the front.
            uint256 lead = opening;
            if (p.count > 1) lead |= uint16(p.words[1] >> 208);
            if (lead & 2048 != 0 && f & (4096 | 32) != 0 && p.scores >> 48 > p.neutral + 24) return 1;
            return 0;
        } else if (f & (16 | 32 | 8192) == 0) {
            if (requested & 14 == 0 || f & 64 == 0) return 0;
        }
        uint256 peak = opening & (8192 | 16384) == 0 ? p.neutral + 12 : 0;
        for (uint256 j; j < 4; ++j) {
            if (requested & (1 << j) == 0) continue;
            uint256 score = uint16(p.scores >> (16 * (3-j)));
            if (score > peak) { best = j + 1; peak = score; }
        }
    }

    function span(bytes calldata input, uint256 word) private pure returns (bytes memory) {
        return input[word >> 240:uint16(word >> 224)];
    }

    function noun(bytes calldata input, Prompt memory p, uint256 start, uint256 stop)
        private pure returns (Actor memory actor)
    {
        bytes memory value;
        uint256 head = p.words[stop-1];
        uint256 info = uint16(head >> 192);
        actor.id = info & 511;
        actor.embedding = uint128(head);
        if (actor.embedding == 0) actor.embedding = uint128(p.words[start]);
        if (start != 0 && (p.words[start-1] >> 208) & 256 != 0) {
            value = span(input, p.words[start-1]);
            if (keccak256(value) == keccak256('my')) value = 'your';
            else if (keccak256(value) == keccak256('your')) value = 'my';
            else value[0] |= 0x20;
        } else if (info & 0x4000 == 0 && (input[p.words[start] >> 240] >= 'a' || info & 511 != 0)) {
            value = 'the';
        }
        for (uint256 i = start; i < stop; ++i) {
            uint256 w = p.words[i];
            bytes memory part = span(input, w);
            if ((w >> 192) & 0x2000 != 0) part[0] &= 0xdf;
            if ((w >> 192) & 0x8000 != 0) {
                for (uint256 n; n < part.length; ++n) part[n] &= 0xdf;
            }
            value = value.length == 0 ? part : bytes.concat(value, ' ', part);
            if (i + 1 == stop) {
                actor.plural = info & 0x1000 != 0 || (info == 0 && part.length > 2 &&
                    part[part.length-1] == 's' && part[part.length-2] != 's');
            }
        }
        actor.name = value;
    }

    // A determiner introduces a noun ("a guard"), not a second verb. Some
    // verbs need a particle: "looks for" does not mean "looks like".
    function predicate(Prompt memory p, uint256 i) private pure returns (uint256) {
        uint256 verb = uint8(p.words[i] >> 184);
        if (verb == 0 || (i > 0 && (p.words[i-1] >> 208) & 256 != 0)) return 0;
        uint256 particle = verb & 48;
        if (particle != 0 && (i+1 == p.count || uint8(p.words[i+1] >> 168) != particle)) return 0;
        return verb & 15;
    }

    function attend(Scene memory s, Prompt memory p, bytes calldata input, uint256 header) private view {
        bool partner;
        bool reverse;
        s.used = p.used;
        for (uint256 i; i < p.count;) {
            uint256 flags = uint16(p.words[i] >> 208);
            uint256 info = uint16(p.words[i] >> 192);
            // The subject is complete when an action head opens its object.
            // In the passive voice the surface subject receives the action.
            uint256 action = s.style == 2 && s.first.name.length != 0 ? predicate(p, i) : 0;
            if (action != 0) {
                s.action = action;
                partner = true;
                ++i;
                continue;
            }
            if (flags & 512 != 0) {
                if (s.action != 0 && info & 512 != 0) reverse = true;
                // "Can you write" is a request; "about you" names the speaker.
                if (s.first.name.length == 0 && i > 0 && info & 2048 != 0 &&
                    (p.words[i-1] >> 208) & (64 | 2048) != 0) {
                    s.first = remember(s, header, info & 511);
                }
                if (s.first.name.length != 0 && flags & 128 != 0) partner = true;
                ++i;
                continue;
            }
            uint256 start = i++;
            while (i < p.count && i - start < 3 && (p.words[i] >> 208) & 512 == 0) {
                if (s.style == 2 && predicate(p, i) != 0) break;
                // After a known head, a participle usually opens a relative
                // clause (a train pulling in), not a longer noun phrase.
                if ((p.words[i-1] >> 192) & 511 != 0) {
                    uint256 end = uint16(p.words[i] >> 224);
                    if (end - (p.words[i] >> 240) >= 5 &&
                        (bytes3(input[end-3:end]) == 'ing' || bytes2(input[end-2:end]) == 'ed')) break;
                }
                ++i;
            }
            if (s.first.name.length == 0) {
                s.first = noun(input, p, start, i);
            } else if (partner) {
                if (s.action != 0 || (p.words[start] >> 208) & 4096 == 0) {
                    s.second = noun(input, p, start, i);
                    if (reverse) (s.first, s.second) = (s.second, s.first);
                } else s.second.embedding = uint128(p.words[i-1]);
                break;
            } else if (p.flags & 2048 != 0 && s.second.embedding == 0) {
                // A premise may influence the image without being a second
                // actor that must be copied verbatim.
                s.second.embedding = uint128(p.words[i-1]);
            }
        }
        if (s.second.name.length == 0) s.action = 0;
    }

    function remember(Scene memory s, uint256 header, uint256 id) private view returns (Actor memory actor) {
        if (id < uint16(header >> 192)) actor.id = id;
        uint256 name = read(s.links, base + uint16(header >> 208) + actor.id);
        actor.embedding = uint128(name);
        uint256 word = read(s.links, base + (name >> 240));
        bytes memory data = new bytes(32);
        assembly ("memory-safe") { mstore(data, shr(248, word)) mstore(add(data, 32), shl(8, word)) }
        actor.name = data;
    }

    function recall(Scene memory s, uint256 header, uint256 context, bool advance) private view {
        s.first = remember(s, header, uint8(context >> 8) | ((context >> 255) << 8));
        if (!paired(context)) return;
        s.second = remember(s, header, (context >> 234) & 511);
        uint256 action = (context >> 243) & 15;
        if (advance && action > 0 && action <= ACTIONS) {
            uint256 next = uint8(header >> ((action-1) * 8));
            s.action = next & 15;
            if (next & 16 != 0) (s.first, s.second) = (s.second, s.first);
        }
    }

    // Hamming distance equals half the negative dot product plus a constant
    // for +/-1 vectors. Each code uses exactly the low 128 bits.
    function distance(uint256 a, uint256 b) private pure returns (uint256 n) {
        if (a == 0) return 64;
        assembly ("memory-safe") {
            let x := and(xor(a, b), sub(shl(128, 1), 1))
            x := sub(x, and(shr(1, x), div(not(0), 3)))
            x := add(and(x, div(not(0), 5)), and(shr(2, x), div(not(0), 5)))
            x := and(add(x, shr(4, x)), div(not(0), 17))
            n := shr(248, mul(x, div(not(0), 255)))
        }
    }

    function choose(Scene memory s, uint256 ptr) private view returns (uint256 word) {
        uint256 start = base + uint16(ptr);
        uint256 count = ptr >> 16;
        if (count == 1) return read(s.links, start);
        uint256 best = type(uint256).max;
        uint256 second = type(uint256).max;
        uint256 alternate;
        // On another telling of the same subject, explore a different path
        // through the two best words at successive forks. Rank those forks
        // by subject rather than by the spelling of the continuation request.
        uint256 random = s.variation == 0 ? s.seed : s.first.embedding;
        for (uint256 j; j < count; ++j) {
            uint256 edge = read(s.links, start+j);
            assembly ("memory-safe") {
                mstore(0, random)
                // Sampling must not depend on page offsets or token IDs.
                mstore(32, and(edge, sub(shl(192, 1), 1)))
                random := keccak256(0, 64)
            }
            uint256 cost = 2 * (255 - ((edge >> 184) & 255)) + (random & 31) + distance(s.trace, edge);
            if (s.scene != 0) cost += 2 * distance(s.scene, edge) + distance(s.first.embedding, edge);
            else cost += 2 * distance(s.first.embedding, edge);
            if (s.second.embedding != 0) cost += distance(s.second.embedding, edge);
            if ((edge >> 176) & 1 != 0 && s.used & (1 << uint8(edge >> 168)) != 0) cost += 80;
            if (cost < best) {
                second = best;
                alternate = word;
                best = cost;
                word = edge;
            } else if (cost < second) {
                second = cost;
                alternate = edge;
            }
        }
        if (s.variation & 1 != 0) word = alternate;
        s.variation >>= 1;
        s.seed = random;
    }

    function put(Scene memory s, uint256 id) private view {
        bytes memory out = s.text;
        uint256 n = s.length;
        if (id < 2) {
            bytes memory part = id == 0 ? s.first.name : s.second.name;
            if (n != 0) out[n++] = ' ';
            assembly ("memory-safe") { mcopy(add(add(out, 32), n), add(part, 32), mload(part)) }
            n += part.length;
        } else {
            uint256 w = read(s.links, base + id);
            uint256 first = uint8(w >> 240);
            if (n != 0 && first != 44 && first != 46) out[n++] = ' ';
            assembly ("memory-safe") { mstore(add(add(out, 32), n), shl(8, w)) }
            n += w >> 248;
        }
        s.length = n;
    }

    function generate(Scene memory s, uint256 root) private view {
        uint256 ptr = uint32(read(s.links, base + 1 + (root >> 3)) >> (32 * (7 - (root & 7))));
        for (uint256 step; ptr != 0; ++step) {
            // Training advances depth at every edge, including forced words.
            if (step >= 16) revert();
            uint256 edge = choose(s, ptr);
            uint256 id = uint16(edge >> (s.first.plural ? 192 : 208));
            put(s, id);
            if (id > 1) {
                s.trace = uint128(edge);
                if ((edge >> 176) & 1 != 0) s.used |= 1 << uint8(edge >> 168);
            }
            ptr = edge >> 224;
        }
    }

    // A first request can match a learned piece of writing. Require a
    // distinctive subject in the right form and compatible actors. A new
    // combination, an event or a retelling belongs to the free decoder.
    function theme(Scene memory s, Prompt memory p) private view returns (uint256) {
        uint256 allowed = type(uint32).max;
        uint256 seen;
        uint256 together;
        uint256 primary;
        bool pair = s.second.name.length != 0;
        bool unknown;
        for (uint256 i; i < p.count; ++i) {
            uint256 word = p.words[i];
            if (word >> 208 & 512 != 0) continue;
            uint256 ptr = (uint256(uint8(word >> 152)) << 8) | uint8(word >> 136);
            uint256 item = ptr == 0 ? 0 : read(s.links, base + ptr);
            uint256 compatible = uint32(item >> (32 * (s.style - 2)));
            // A second actor must be part of the same theme. A single
            // unfamiliar modifier need not veto a well-defined request.
            if (pair && word >> 192 & 511 != 0) allowed &= compatible;
            if (compatible == 0) {
                if (unknown || (pair && s.second.id == 0)) return 0;
                unknown = true;
                continue;
            }
            together |= seen & compatible;
            seen |= compatible;
            primary |= compatible & (item >> 96);
        }
        uint256 choice = allowed & (primary != 0 ? primary : together);
        if (choice == 0 || choice & (choice - 1) != 0) return 0;
        uint256 slot;
        while (choice > 1) { choice >>= 1; ++slot; }
        return read(s.links, base + INDEX + 257 + slot);
    }

    function writingState(uint256 subject, uint256 style, uint256 turn) private pure returns (uint256) {
        return turn | (uint256(uint8(subject)) << 8) | ((style-1) << 253) | ((subject >> 8) << 255);
    }

    /// Zero declines, 1..3 select the entry decoder's voice, 90..95 mark
    /// writing. A nonzero third result selects a learned piece for that scene.
    function compose(bytes calldata input, uint256 context) external view returns (string memory, uint256, uint256) {
        if (input.length > 256) return ('', 0, 0);
        Scene memory s;
        s.links = catalogue(directory);
        uint256 header = read(s.links, base);
        Prompt memory p = scan(s.links, input, header);
        uint256 turn = uint8(context);
        bool previous = writing(context);
        s.seed = uint256(keccak256(abi.encode(input, previous ? context & 65535 : 0)));
        if (p.count == 0 || p.flags & 1024 != 0) return ('', TurnPolicy.predict(s.links, policy, input, context), 0);
        uint256 command = lookup(s.links, p.phrase ^ 0x89751a99);
        if (uint16(command >> 192) == 65535) {
            uint256 mode = uint16(command >> 128);
            if (mode != 0 || !previous) return ('', mode, 0);
            s.style = 1 + ((context >> 253) & 3);
            recall(s, header, context, true);
            if (s.second.name.length == 0) s.variation = turn - 89;
        } else {
            s.style = genre(p);
            if (s.style == 0) return ('', TurnPolicy.predict(s.links, policy, input, context), 0);
            attend(s, p, input, header);
            if (s.first.name.length == 0) {
                if (previous) recall(s, header, context, false);
                else if (p.flags & (16384 | 8192) != 0) {
                    s.first = remember(s, header, 1 + s.seed % (uint16(header >> 192) - 1));
                } else return ('', 0, 0);
            }
            if (!previous && s.style != 1 && s.action == 0 && s.first.id != uint16(header >> 112)) {
                uint256 choice = theme(s, p);
                if (choice != 0)
                    return ('', writingState(choice >> 16, s.style, 90), uint16(choice));
            }
        }
        // Predict the action first. Both the opening scene and the second
        // sentence can then attend to it. Leave room for the lead and one
        // copied noun phrase before the predicate, including its leading space.
        bytes memory result = new bytes(3 * 16 * 32 + 192);
        s.text = result;
        uint256 reserve = 16 * 32 + 96;
        s.length = reserve;
        uint256 root = s.style;
        if (s.action != 0) root = ACTION_ROOT + s.action - 1;
        else if (s.second.name.length != 0) root += 4;
        else if (s.first.id == uint16(header >> 112)) root = PORTRAIT_ROOT + s.style - 1;
        generate(s, root);
        s.variation = 0;
        s.scene = s.trace;
        uint256 size = s.length - reserve;
        s.length = 0;
        generate(s, 0);
        uint256 lead = s.length;
        assembly ("memory-safe") {
            let start := add(result, 32)
            mcopy(add(start, lead), add(start, reserve), size)
        }
        s.length += size;
        s.trace = s.scene;
        generate(s, 9 + (s.scene & 15));
        result[0] &= 0xdf;
        uint256 length = s.length;
        assembly ("memory-safe") { mstore(result, length) }
        uint256 cue = writingState(s.first.id, s.style, previous && turn < 95 ? turn + 1 : 90);
        if (s.second.id != 0 && (paired(context) || context & STORY_EXTRA == 0)) {
            cue |= STORY_MARK | (s.second.id << 234) | (s.action << 243);
        }
        return (string(result), cue, 0);
    }
}
