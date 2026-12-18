// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Profile} from "../../model/contracts/Profile.sol";

// Lessons use 96..127 in the low byte but never set bit 15. Comparisons
// set bit 15 alone; the rule interpreter reserves the pair of high bits.
function comparing(uint256 state) pure returns (bool) {
    return state & 0xc0e0 == 0x8060;
}

/// Strict comparisons. All facts belong to the caller's context word, not
/// to a contract, a wallet address, or the model's factual knowledge.
contract Relations {
    struct Token {
        bytes32 word;
        uint256 start;
        uint256 end;
    }

    struct Fact {
        uint256 left;
        uint256 relation;
        uint256 right;
    }

    struct Name {
        bytes32 key;
        bytes text;
    }

    // At most eight remembered names and sixteen edges, plus a 256-byte
    // prompt (at least 17 bytes per fact) and two names from its question.
    struct Order {
        Name[40] names;
        Fact[32] facts;
        uint256 count;
        uint256 used;
    }

    // Pack the graph from the high end, borrowing only unused profile space.
    // Each edge uses two three-bit node indices and one four-bit dimension.
    function remember(Order memory g, uint256 profile) private pure returns (uint256) {
        if (g.count > 8 || g.used > 16) return 0;
        uint256 data;
        uint256 bits;
        for (uint256 i; i < g.count; ++i) {
            bytes memory name = g.names[i].text;
            for (uint256 j; j < name.length; ++j) {
                uint8 c = uint8(name[j]);
                if ((c | 32) < 97 || (c | 32) > 122) return 0;
                data |= uint256(c & 63) << bits;
                bits += 6;
            }
            bits += 6; // end of this name
        }
        uint256 cue = 0x8060 | ((bits / 6) << 8) | g.used;
        for (uint256 i; i < g.used; ++i) {
            Fact memory f = g.facts[i];
            data |= (f.left | (f.right << 3) | ((f.relation / 2 - 1) << 6)) << bits;
            bits += 10;
        }
        if (bits > 189 || profile >> (256 - bits) != 0) return 0;
        return profile | cue | (data << (256 - bits));
    }

    function recall(Order memory g, uint256 state) private pure returns (uint256 profile) {
        uint256 symbols = (state >> 8) & 127;
        g.used = state & 31;
        uint256 bits = symbols * 6 + g.used * 10;
        if (bits > 189 || g.used == 0 || g.used > 16) revert Profile.InvalidContext();
        uint256 data = state >> (256 - bits);
        bytes32 name;
        bytes32 key;
        uint256 n;
        for (uint256 i; i < symbols; ++i) {
            uint8 c = uint8(data) & 63;
            data >>= 6;
            if (c == 0) {
                if (n == 0 || g.count == 8) revert Profile.InvalidContext();
                bytes memory text = new bytes(n);
                assembly ("memory-safe") { mstore(add(text, 32), name) }
                g.names[g.count++] = Name(key, text);
                name = 0;
                key = 0;
                n = 0;
            } else {
                c |= 64;
                if ((c | 32) < 97 || (c | 32) > 122) revert Profile.InvalidContext();
                name |= bytes32(bytes1(c)) >> (8 * n);
                key |= bytes32(bytes1(c | 32)) >> (8 * n++);
            }
        }
        if (n != 0) revert Profile.InvalidContext();
        for (uint256 i; i < g.used; ++i) {
            uint256 a = data & 7;
            uint256 b = (data >> 3) & 7;
            uint256 axis = (data >> 6) & 15;
            if (a >= g.count || b >= g.count || axis >= 10) revert Profile.InvalidContext();
            g.facts[i] = Fact(a, 2 * (axis + 1), b);
            data >>= 10;
        }
        profile = state & ~uint256(65535) & (type(uint256).max >> bits);
    }

    function separator(bytes1 c) private pure returns (bool) {
        return c <= 0x20 || c == "." || c == "," || c == ";" || c == ":" || c == "?" || c == "!";
    }

    // Keep original spans for answers. Never merge two names on a truncated prefix.
    function next(bytes calldata p, Token memory t) private pure returns (bytes32 word) {
        uint256 i = t.end;
        while (i < p.length && separator(p[i])) ++i;
        t.start = i;
        while (i < p.length && !separator(p[i])) {
            bytes1 c = p[i];
            if (c >= "A" && c <= "Z") c |= 0x20;
            word |= bytes32(c) >> (8 * (i - t.start));
            ++i;
        }
        t.end = i;
        if (i - t.start > 32) word = 0;
        t.word = word;
    }

    function node(Order memory g, Token memory t, bytes calldata p) private pure returns (uint256 id) {
        for (; id < g.count; ++id) if (g.names[id].key == t.word) return id;
        g.names[id] = Name(t.word, p[t.start:t.end]);
        ++g.count;
    }

    function add(Order memory g, uint256 a, uint256 rel, uint256 b) private pure {
        if (rel & 1 != 0) { (a, b) = (b, a); --rel; }
        for (uint256 i; i < g.used; ++i) {
            Fact memory f = g.facts[i];
            if (f.left == a && f.relation == rel && f.right == b) return;
        }
        g.facts[g.used++] = Fact(a, rel, b);
    }

    function explain(Order memory g) private pure returns (string memory result) {
        string[10] memory terms = ["taller", "older", "faster", "heavier", "bigger", "higher", "richer", "stronger", "hotter", "earlier"];
        result = "You told me:";
        for (uint256 i; i < g.used; ++i) {
            Fact memory f = g.facts[i];
            result = string.concat(result, " ", string(g.names[f.left].text), " is ",
                terms[f.relation / 2 - 1], " than ", string(g.names[f.right].text), ".");
        }
    }

    // Paired codes differ only in the low bit: reversing the comparison
    // changes the direction but never the dimension. Strip -er or -est first.
    function direction(bytes32 stem) private pure returns (uint256) {
        if (stem == "tall") return 2;
        if (stem == "short") return 3;
        if (stem == "old") return 4;
        if (stem == "young") return 5;
        if (stem == "fast") return 6;
        if (stem == "slow") return 7;
        if (stem == "heavi") return 8;
        if (stem == "light") return 9;
        if (stem == "bigg" || stem == "larg") return 10;
        if (stem == "small") return 11;
        if (stem == "high") return 12;
        if (stem == "low") return 13;
        if (stem == "rich") return 14;
        if (stem == "poor") return 15;
        if (stem == "strong") return 16;
        if (stem == "weak") return 17;
        if (stem == "hott") return 18;
        if (stem == "cold") return 19;
        if (stem == "earli") return 20;
        if (stem == "lat") return 21;
        return 0;
    }

    function adjective(Token memory t) private pure returns (uint256 relation, bool extreme) {
        uint256 n = t.end - t.start;
        if (t.word == 0 || n < 5) return (0, false);
        extreme = bytes3(t.word << (8 * (n - 3))) == "est";
        if (!extreme && bytes2(t.word << (8 * (n - 2))) != "er") return (0, false);
        uint256 shift = 8 * ((extreme ? 35 : 34) - n);
        relation = direction((t.word >> shift) << shift);
    }

    function solve(bytes calldata prompt, uint256 state) external pure returns (string memory, uint256) {
        if (prompt.length > 256) return ("", state);
        Order memory g;
        bool prior = comparing(state);
        uint256 base = prior ? recall(g, state) : state;
        Token memory t;
        next(prompt, t);
        if (prior && t.word == "why") {
            next(prompt, t);
            if (t.start == t.end) return (explain(g), state);
            return ("", base);
        }
        if (t.word == "if" || t.word == "suppose" || t.word == "given") {
            if (next(prompt, t) == "that") next(prompt, t);
        } else if (prior && (t.word == "and" || t.word == "so" || t.word == "then")) {
            next(prompt, t);
        }
        uint256 old = g.used;
        string memory result;
        while (true) {
            if (t.word == 0) return ("", base);
            if (g.used != 0 && (t.word == "is" || t.word == "who" || t.word == "who's" ||
                                t.word == "which" || t.word == "what")) {
                uint256 names = g.count;
                result = ask(prompt, t, g);
                if (bytes(result).length == 0) return ("", base);
                g.count = names; // never remember a name supplied only by a question
                if (g.used == old) return (result, state);
                break;
            }
            uint256 left = node(g, t, prompt);
            if (next(prompt, t) != "is") return ("", base);
            next(prompt, t);
            (uint256 relation, bool extreme) = adjective(t);
            if (relation == 0 || extreme || next(prompt, t) != "than" || next(prompt, t) == 0)
                return ("", base);
            add(g, left, relation, node(g, t, prompt));
            uint256 end = t.end;
            next(prompt, t);
            if (t.start == t.end) {
                // A declarative-looking question is not a premise.
                for (; end < prompt.length; ++end) if (prompt[end] == "?") return ("", base);
                break;
            }
            if (t.word == "and" || t.word == "but" || t.word == "while") next(prompt, t);
            if (t.word == "then" || t.word == "so") next(prompt, t);
        }
        uint256 profile = Profile.encode(Profile.decode(base));
        uint256 saved = remember(g, profile);
        if (bytes(result).length != 0) return (result, saved == 0 ? profile : saved);
        if (saved == 0) return ("I can't keep that many comparisons. Put them in one question.", prior ? state : profile);
        return ("Got it. I'll remember that comparison.", saved);
    }

    function ask(bytes calldata p, Token memory t, Order memory g) private pure returns (string memory) {
        bool polar = t.word == "is";
        uint256 a;
        uint256 b;
        if (polar) {
            if (next(p, t) == 0) return "";
            a = node(g, t, p);
        } else if (t.word != "who's" && next(p, t) != "is") return "";
        if (next(p, t) == "the") next(p, t);
        (uint256 relation, bool extreme) = adjective(t);
        if (relation == 0) return "";
        if (!extreme) {
            if (polar) {
                if (next(p, t) != "than") return "";
            } else {
                next(p, t);
                if (t.start == t.end) extreme = true;
                else {
                    if (t.word == 0) return "";
                    a = node(g, t, p);
                    if (next(p, t) != "or") return "";
                }
            }
            if (!extreme) {
                if (next(p, t) == 0) return "";
                b = node(g, t, p);
            }
        }
        next(p, t);
        if (t.start != t.end) return "";

        // Orient edges toward the less extreme end of the queried dimension.
        // Names in other dimensions still count, but supply no ordering here.
        uint256[40] memory reach;
        for (uint256 i; i < g.used; ++i) {
            Fact memory f = g.facts[i];
            if (f.relation == relation) reach[f.left] |= 1 << f.right;
            else if (f.relation == (relation ^ 1)) reach[f.right] |= 1 << f.left;
        }
        // Bitset transitive closure. A cycle reaches its highest-index member
        // through lower-index intermediates by the time that member is visited.
        for (uint256 k; k < g.count; ++k) {
            uint256 row = reach[k];
            if (row == 0) continue;
            if ((row & (1 << k)) != 0) return "The comparisons contradict each other.";
            for (uint256 i; i < g.count; ++i) {
                if ((reach[i] & (1 << k)) != 0) reach[i] |= row;
            }
        }
        if (extreme) {
            uint256 all = (1 << g.count) - 1;
            for (uint256 i; i < g.count; ++i) {
                if (polar && (reach[i] & (1 << a)) != 0) return "No.";
                if ((reach[i] | (1 << i)) == all) {
                    if (polar) return "Yes.";
                    return answer(g.names[i]);
                }
            }
        } else if ((reach[a] & (1 << b)) != 0) {
            if (polar) return "Yes.";
            return answer(g.names[a]);
        } else if ((reach[b] & (1 << a)) != 0) {
            if (polar) return "No.";
            return answer(g.names[b]);
        } else if (polar && a == b) return "No.";
        return "There isn't enough information to tell.";
    }

    function answer(Name memory name) private pure returns (string memory) {
        return string.concat(string(name.text), ".");
    }
}
