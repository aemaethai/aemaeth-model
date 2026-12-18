// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Profile} from "../../model/contracts/Profile.sol";

// Lessons use neither high bit together. Comparisons use 10, rules use 11.
function deducing(uint256 state) pure returns (bool) {
    return state & 0xc0e0 == 0xc060;
}

/// A small forward-chaining interpreter. The caller provides the vocabulary,
/// facts and rules. A clause applies either to a named object or to every
/// object matching its premises. Negation always needs positive evidence.
contract Deductions {
    string private constant UNKNOWN = "There isn't enough information to tell.";
    string private constant CONFLICT = "The facts contradict each other.";

    // A literal is (subject << 8) | (property << 1) | negated. Subject zero
    // binds the same variable throughout a rule. A zero premise means true.
    struct Rule { uint256 first; uint256 second; uint256 head; }
    enum Kind { Name, Quality, Class, Ability, Possession, Action }
    struct World {
        bytes32[128] words;
        Kind[128] kinds;
        uint256 count;
        Rule[64] rules;
        uint256 used;
        uint256 goal;
    }
    struct Proof {
        // One bit per individual. A property and its explicit negation occupy
        // adjacent rows. Each newly proved bit has exactly one witness rule.
        uint256[256] known;
        uint256[64] witness;
        uint256[256] printed;
    }

    function symbol(World memory w, bytes32 word, Kind kind) private pure returns (uint256) {
        if (word == 0) return 0;
        for (uint256 i = 1; i <= w.count; ++i) {
            if (w.words[i] != word) continue;
            Kind k = w.kinds[i];
            if (k == kind || ((kind == Kind.Quality || kind == Kind.Class) &&
                (k == Kind.Class || k == Kind.Quality))) return i;
        }
        if (w.count == 127) return 0;
        w.words[++w.count] = word;
        w.kinds[w.count] = kind;
        return w.count;
    }

    function record(World memory w, uint256 a, uint256 b, uint256 head) private pure returns (bool) {
        if (head & 255 == 0) return false;
        for (uint256 i; i < w.used; ++i) {
            Rule memory r = w.rules[i];
            if (r.head == head && r.first == a && r.second == b) return true;
        }
        if (w.used == w.rules.length) return false;
        w.rules[w.used++] = Rule(a, b, head);
        return true;
    }

    function matches(Proof memory p, uint256 atom) private pure returns (uint256) {
        if (atom == 0) return type(uint256).max;
        uint256 row = p.known[atom & 255];
        if (atom < 256) return row;
        return row & (1 << (atom >> 8)) != 0 ? type(uint256).max : 0;
    }

    function closure(World memory w, uint256[256] memory blocked, uint256 assumeClass)
        private pure returns (Proof memory p)
    {
        // A class symbol can never be a named subject. Use its own bit for a
        // fresh arbitrary member, without making a witness in the real world.
        if (assumeClass != 0) p.known[assumeClass << 1] = 1 << assumeClass;
        bool changed = true;
        while (changed) {
            changed = false;
            for (uint256 i; i < w.used; ++i) {
                Rule memory r = w.rules[i];
                uint256 row = r.head & 255;
                uint256 bits = matches(p, r.first) & matches(p, r.second) & ~(p.known[row] | blocked[row]);
                if (r.head >= 256) bits &= 1 << (r.head >> 8);
                if (bits == 0) continue;
                p.known[row] |= bits;
                p.witness[i] |= bits;
                changed = true;
            }
        }
    }

    function infer(World memory w, uint256 assumeClass) private pure returns (Proof memory p) {
        uint256[256] memory blocked;
        p = closure(w, blocked, assumeClass);
        bool conflict;
        for (uint256 i = 2; i <= w.count * 2; i += 2) {
            uint256 both = p.known[i] & p.known[i+1];
            if (both == 0) continue;
            blocked[i] = blocked[i+1] = both;
            conflict = true;
        }
        if (!conflict) return p;
        // Do not use a disputed premise to justify an otherwise unsupported
        // answer. An independent proof, including one about another person,
        // still stands. Mark only lost conclusions as disputed in the result.
        Proof memory clean = closure(w, blocked, assumeClass);
        for (uint256 i = 2; i <= w.count * 2; i += 2) {
            uint256 lost = (p.known[i] & ~clean.known[i]) | (p.known[i+1] & ~clean.known[i+1]);
            clean.known[i] |= lost;
            clean.known[i+1] |= lost;
        }
        return clean;
    }

    // The working graph is rebuilt from the caller's single word. Use five
    // bits per letter; 0 and 27..31 terminate a word and encode its role.
    // Positions 0..66 are never borrowed from the personal profile.
    struct Tape { uint256 data; uint256 bits; }

    function put(Tape memory t, uint256 value, uint256 width) private pure {
        t.bits += width;
        if (t.bits <= 189) t.data |= value << (256 - t.bits);
    }

    function get(Tape memory t, uint256 width) private pure returns (uint256) {
        t.bits += width;
        if (t.bits > 189) revert Profile.InvalidContext();
        return (t.data >> (256 - t.bits)) & ((1 << width) - 1);
    }

    function storeAtom(Tape memory t, uint256 atom, bool named) private pure {
        if (named) put(t, (atom >> 8) - 1, 3);
        put(t, (atom & 255) - 2, 4);
    }

    function save(World memory w, uint256 count, uint256 profile) private pure returns (uint256) {
        if (count > 8 || w.used > 8) return 0;
        Tape memory t;
        put(t, w.used - 1, 3);
        for (uint256 i = 1; i <= count; ++i) {
            bytes32 word = w.words[i];
            while (word != 0) {
                put(t, uint8(word[0]) - 96, 5);
                word <<= 8;
            }
            put(t, w.kinds[i] == Kind.Name ? 0 : 26 + uint256(w.kinds[i]), 5);
            if (t.bits > 189) return 0;
        }
        for (uint256 i; i < w.used; ++i) {
            Rule memory r = w.rules[i];
            bool named = r.head >= 256;
            // Fact, universal implication, conjunction, or grounded implication.
            put(t, r.first == 0 ? 0 : named ? 3 : r.second == 0 ? 1 : 2, 2);
            if (r.first != 0) {
                if (named) put(t, r.second == 0 ? 0 : 1, 1);
                storeAtom(t, r.first, named);
                if (r.second != 0) storeAtom(t, r.second, named);
            }
            storeAtom(t, r.head, named);
        }
        if (t.bits > 189 || profile >> (256 - t.bits) != 0) return 0;
        uint256 cue = 0xc060 | ((count - 1) << 8);
        // The last proved literal is only a pointer, never another premise.
        if (w.goal != 0) cue |= (((w.goal >> 8) - 1) << 11) | (w.goal & 31);
        return profile | cue | t.data;
    }

    function loadAtom(World memory w, Tape memory t, bool named) private pure returns (uint256) {
        uint256 who = named ? 1 + get(t, 3) : 0;
        uint256 prop = 2 + get(t, 4);
        if (who > w.count || w.kinds[who] != Kind.Name || prop >> 1 > w.count ||
            w.kinds[prop >> 1] == Kind.Name) revert Profile.InvalidContext();
        return (who << 8) | prop;
    }

    function restore(World memory w, uint256 state) private pure returns (uint256) {
        Tape memory t = Tape(state, 0);
        w.used = 1 + get(t, 3);
        w.count = 1 + ((state >> 8) & 7);
        for (uint256 i = 1; i <= w.count; ++i) {
            uint256 c = get(t, 5);
            uint256 n;
            while (c > 0 && c <= 26) {
                if (n == 32) revert Profile.InvalidContext();
                w.words[i] |= bytes32(bytes1(uint8(c + 96))) >> (8 * n++);
                c = get(t, 5);
            }
            if (n == 0) revert Profile.InvalidContext();
            w.kinds[i] = c == 0 ? Kind.Name : Kind(c - 26);
        }
        for (uint256 i; i < w.used; ++i) {
            uint256 op = get(t, 2);
            bool named = op == 0 || op == 3;
            bool both = op == 2 || (op == 3 && get(t, 1) != 0);
            Rule memory r = w.rules[i];
            if (op != 0) r.first = loadAtom(w, t, named);
            if (both) r.second = loadAtom(w, t, named);
            r.head = loadAtom(w, t, named);
        }
        if (state & 31 != 0) {
            uint256 who = 1 + ((state >> 11) & 7);
            uint256 prop = state & 31;
            if (who > w.count || w.kinds[who] > Kind.Class || prop >> 1 > w.count ||
                w.kinds[prop >> 1] == Kind.Name) revert Profile.InvalidContext();
            w.goal = (who << 8) | prop;
        }
        return state & ~uint256(65535) & (type(uint256).max >> t.bits);
    }

    // Parse whole sentences only. In particular, a question never contributes
    // a fact and an unsupported suffix never leaves behind a partial rule.
    struct Input { bytes32[] tokens; uint256 at; }

    function lex(bytes calldata text) private pure returns (Input memory s) {
        s.tokens = new bytes32[](text.length + 3);
        uint256 n;
        for (uint256 i; i < text.length;) {
            bytes1 c = text[i];
            if (c <= 0x20 && c != 0x0a) { ++i; continue; }
            if (c == "." || c == ";" || c == "!" || c == 0x0a || c == "," || c == "?") {
                s.tokens[n++] = c == "," || c == "?" ? bytes32(c) : bytes32(".");
                ++i;
                continue;
            }
            uint256 start = i;
            bytes32 word;
            while (i < text.length) {
                c = text[i];
                if (c != "'") {
                    c |= 0x20;
                    if (c < "a" || c > "z") break;
                }
                word |= bytes32(c) >> ((i - start) * 8);
                ++i;
            }
            if (start == i || i - start > 32) { s.tokens[0] = 0; return s; }
            s.tokens[n++] = word;
        }
    }

    function peek(Input memory s) private pure returns (bytes32) { return s.tokens[s.at]; }

    function take(Input memory s, bytes32 word) private pure returns (bool) {
        if (peek(s) != word) return false;
        ++s.at;
        return true;
    }

    function label(Input memory s) private pure returns (bytes32 word) {
        word = peek(s);
        if (word[0] < "a" || word == "or" || word == "and" || word == "then" || word == "not" ||
            word == "is" || word == "are" || word == "can" || word == "if" || word == "has") return 0;
        for (uint256 i; i < 32 && word[i] != 0; ++i) if (word[i] == "'") return 0;
        ++s.at;
    }

    function article(Input memory s) private pure returns (bool) {
        bytes32 afterWord = s.tokens[s.at + 1];
        return afterWord[0] >= "a" && afterWord != "and" && afterWord != "then" &&
            !copula(afterWord) && (take(s, "a") || take(s, "an"));
    }

    function nounBase(bytes32 word) private pure returns (bytes32) {
        if (word == "men") return "man";
        if (word == "women") return "woman";
        if (word == "children") return "child";
        if (word == "people") return "person";
        if (word == "mice") return "mouse";
        if (word == "geese") return "goose";
        return singular(word);
    }

    // Normalize regular plural class names only in plural contexts. Names
    // (including James) and singular predicates must never lose their suffix.
    function singular(bytes32 word) private pure returns (bytes32) {
        uint256 n;
        while (n < 32 && word[n] != 0) ++n;
        if (n < 3 || word[n-1] != "s" || word[n-2] == "s" || word[n-2] == "u" || word[n-2] == "i") return word;
        uint256 cut = 1;
        if (n > 3 && word[n-2] == "e") {
            bytes1 c = word[n-3];
            if (c == "i") return ((word >> ((35-n)*8)) << ((35-n)*8)) | (bytes32("y") >> ((n-3)*8));
            if (c == "x" || c == "s" || c == "z" || (c == "h" && (word[n-4] == "c" || word[n-4] == "s"))) cut = 2;
        }
        uint256 shift = (32 + cut - n) * 8;
        return (word >> shift) << shift;
    }

    function subject(World memory w, Input memory s) private pure returns (uint256) {
        if (!take(s, "the")) article(s);
        bytes32 word = label(s);
        if (word == "what" || word == "who" || word == "why" || word == "when" || word == "where" ||
            word == "how" || word == "which" || word == "i" || word == "you" || word == "my" ||
            word == "your" || word == "we" || word == "aemaeth") return 0;
        return symbol(w, word, Kind.Name);
    }

    function copula(bytes32 x) private pure returns (bool) {
        return x == "is" || x == "are" || x == "isn't" || x == "aren't" || x == "can" ||
            x == "can't" || x == "cannot" || x == "has" || x == "have" || x == "do" || x == "does" || x == "doesn't";
    }

    function predicate(World memory w, Input memory s, bytes32 verb, bool plural) private pure returns (uint256) {
        if (verb == 0 && copula(peek(s))) verb = s.tokens[s.at++];
        bool negated = verb == "isn't" || verb == "aren't" || verb == "can't" || verb == "cannot" || verb == "doesn't";
        if (!negated) negated = take(s, "not");
        Kind kind = Kind.Quality;
        if (verb == "can" || verb == "can't" || verb == "cannot") kind = Kind.Ability;
        else if (verb == "has" || verb == "have") kind = Kind.Possession;
        else if (verb == "do" || verb == "does" || verb == "doesn't")
            kind = take(s, "have") ? Kind.Possession : Kind.Action;
        bool noun = (kind == Kind.Quality || kind == Kind.Possession) && article(s);
        bytes32 word = label(s);
        if (word == 0) return 0;
        if (!noun && ((plural && kind != Kind.Ability) || kind == Kind.Possession)) {
            bytes32 base = kind == Kind.Action ? singular(word) : nounBase(word);
            noun = word != base;
            word = base;
        }
        if (noun && kind == Kind.Quality) kind = Kind.Class;
        uint256 id = symbol(w, word, kind);
        return id == 0 ? 0 : (id << 1) | (negated ? 1 : 0);
    }

    function universal(Input memory s) private pure returns (bool) {
        return take(s, "someone") || take(s, "something") || take(s, "anyone") || take(s, "anything") ||
               take(s, "everyone") || take(s, "everything") || take(s, "whoever");
    }

    function quantified(bytes32 word) private pure returns (bool) {
        return word == "every" || word == "all" || word == "each" || word == "no" || word == "any";
    }

    function nextClause(Input memory s) private pure returns (bool) {
        if (peek(s) != "and") return false;
        bytes32 word = s.tokens[s.at+1];
        return quantified(word) || word == "if" || word == "the" || word == "anything" ||
            (!copula(word) && copula(s.tokens[s.at+2]));
    }

    function generalRule(World memory w, Input memory s) private pure returns (bool) {
        bool exclude = take(s, "no");
        bool plural = exclude || take(s, "all");
        uint256 a;
        uint256 b;
        if (plural || take(s, "every") || take(s, "each") || take(s, "any")) {
            bytes32 word = label(s);
            a = symbol(w, plural ? nounBase(word) : word, Kind.Class) << 1;
            if (take(s, "that") || take(s, "who") || take(s, "which")) {
                b = predicate(w, s, 0, false);
                if (b == 0) return false;
            }
        } else if (universal(s)) {
            if (!take(s, "that") && !take(s, "who")) take(s, "which");
            a = predicate(w, s, 0, false);
            if (take(s, "and")) {
                b = predicate(w, s, 0, false);
                if (b == 0) return false;
            }
        } else return false;
        if (a == 0) return false;
        uint256 result = copula(peek(s)) ? predicate(w, s, 0, plural) : predicate(w, s, "does", !plural);
        if (result == 0) return false;
        if (exclude && b == 0 && w.kinds[result >> 1] == Kind.Class && result & 1 == 0) {
            if (!record(w, result, 0, a ^ 1)) return false;
        }
        if (!record(w, a, b, exclude ? result ^ 1 : result)) return false;
        if (nextClause(s) || !take(s, "and")) return true;
        result = predicate(w, s, 0, plural);
        return result != 0 && !exclude && record(w, a, b, result);
    }

    function ground(World memory w, Input memory s, uint256 who) private pure returns (uint256) {
        if (who == 0) return 0;
        bool change = take(s, "gets") || take(s, "becomes");
        uint256 prop = change || copula(peek(s)) ? predicate(w, s, 0, false) : predicate(w, s, "does", true);
        return prop == 0 ? 0 : (who << 8) | prop;
    }

    function conditional(World memory w, Input memory s) private pure returns (bool) {
        uint256 a;
        uint256 b;
        bool variable = universal(s);
        if (!variable && article(s)) {
            a = symbol(w, label(s), Kind.Class) << 1;
            variable = true;
            b = predicate(w, s, 0, false);
            if (b == 0) return false;
        } else if (variable) {
            a = copula(peek(s)) ? predicate(w, s, 0, false) : predicate(w, s, "does", true);
            if (take(s, "and")) {
                b = predicate(w, s, 0, false);
                if (b == 0) return false;
            }
        } else {
            a = ground(w, s, subject(w, s));
            if (take(s, "and")) {
                if (copula(peek(s)) || copula(s.tokens[s.at + 1]) || peek(s) == "the") {
                    b = ground(w, s, copula(peek(s)) ? a >> 8 : subject(w, s));
                } else {
                    b = predicate(w, s, 0, false);
                    if (b != 0) b |= a & ~uint256(255);
                }
                if (b == 0) return false;
            }
        }
        bool comma = take(s, ",");
        if (a == 0 || (!take(s, "then") && !comma)) return false;
        uint256 head;
        if (variable) {
            bool singularSubject = take(s, "it");
            if (!singularSubject && !take(s, "they")) return false;
            head = copula(peek(s)) ? predicate(w, s, 0, false) : predicate(w, s, "does", singularSubject);
        } else {
            uint256 who = take(s, "it") ? a >> 8 : subject(w, s);
            head = ground(w, s, who);
        }
        return record(w, a, b, head);
    }

    function statement(World memory w, Input memory s) private pure returns (bool) {
        if (take(s, "if") && !quantified(peek(s))) return conditional(w, s);
        uint256 start = s.at;
        if (generalRule(w, s)) return true;
        if (s.at != start) return false;
        uint256 who = subject(w, s);
        if (who == 0) return false;
        if (!copula(peek(s))) {
            // A bare verb is a fact only when a rule gives it a meaning. Do
            // not consume ordinary two-word chat as an invented proposition.
            uint256 known = w.count;
            uint256 eventFact = ground(w, s, who);
            return (known == w.count || w.words[who] == "it") && record(w, 0, 0, eventFact);
        }
        uint256 prop;
        if (peek(s) == "is" && (s.tokens[s.at+1] == "a" || s.tokens[s.at+1] == "an") &&
            s.tokens[s.at+2][0] >= "a" && s.tokens[s.at+3][0] >= "a" && s.tokens[s.at+3] != "and") {
            // "Pip is a warm glim": the modifier and the class are separate.
            s.at += 2;
            prop = symbol(w, label(s), Kind.Quality) << 1;
            if (!record(w, 0, 0, (who << 8) | prop)) return false;
            prop = symbol(w, label(s), Kind.Class) << 1;
        } else prop = predicate(w, s, 0, false);
        if (!record(w, 0, 0, (who << 8) | prop)) return false;
        if (nextClause(s) || !take(s, "and")) return true;
        prop = predicate(w, s, 0, false);
        return record(w, 0, 0, (who << 8) | prop);
    }

    function text(bytes32 word, bool capital) private pure returns (string memory) {
        if (capital) word &= ~bytes32(bytes1(0x20));
        uint256 n;
        while (n < 32 && word[n] != 0) ++n;
        bytes memory out = new bytes(n);
        assembly ("memory-safe") { mstore(add(out, 32), word) }
        return string(out);
    }

    function vowel(bytes1 c) private pure returns (bool) {
        return c == "a" || c == "e" || c == "i" || c == "o" || c == "u";
    }

    function action(string memory verb) private pure returns (string memory) {
        bytes memory letters = bytes(verb);
        uint256 n = letters.length;
        bytes1 last = letters[n-1];
        if (last == "y" && n > 1 && !vowel(letters[n-2])) {
            letters[n-1] = "i";
            return string.concat(verb, "es");
        }
        bool es = last == "s" || last == "x" || last == "z" || last == "o" ||
            (last == "h" && n > 1 && (letters[n-2] == "c" || letters[n-2] == "s"));
        return string.concat(verb, es ? "es" : "s");
    }

    function describe(World memory w, uint256 atom) private pure returns (string memory) {
        bytes32 name = w.words[atom >> 8];
        string memory who = w.kinds[atom >> 8] == Kind.Name ? text(name, true)
            : string.concat(vowel(name[0]) ? "An " : "A ", text(name, false));
        uint256 id = (atom & 255) >> 1;
        Kind k = w.kinds[id];
        bool neg = atom & 1 != 0;
        string memory prop = text(w.words[id], false);
        if (k == Kind.Ability) return string.concat(who, neg ? " cannot " : " can ", prop);
        if (k == Kind.Action) return neg ? string.concat(who, " does not ", prop) : string.concat(who, " ", action(prop));
        string memory link = neg ? " is not " : " is ";
        if (k == Kind.Possession) link = neg ? " does not have " : " has ";
        if (k == Kind.Class || k == Kind.Possession)
            link = string.concat(link, vowel(w.words[id][0]) ? "an " : "a ");
        return string.concat(who, link, prop);
    }

    // Follow only the rules that actually established the goal. Witnesses
    // point backwards in inference time, so even cyclic rules terminate.
    function explain(World memory w, Proof memory p, uint256 atom) private pure returns (string memory) {
        uint256 row = atom & 255;
        uint256 bit = 1 << (atom >> 8);
        if (p.printed[row] & bit != 0) return "";
        p.printed[row] |= bit;
        for (uint256 i; i < w.used; ++i) {
            Rule memory r = w.rules[i];
            if (r.head & 255 != row || p.witness[i] & bit == 0) continue;
            if (r.first == 0) return string.concat(describe(w, atom), ". ");
            uint256 binding = r.head < 256 ? atom & ~uint256(255) : 0;
            string memory reason = explain(w, p, r.first | binding);
            if (r.second != 0) reason = string.concat(reason, explain(w, p, r.second | binding));
            return string.concat(reason, bytes(reason).length == 0 ? "" : "So ", describe(w, atom), ". ");
        }
        return "";
    }

    function why(World memory w, Proof memory p) private pure returns (string memory) {
        if (w.goal == 0 || matches(p, w.goal) == 0) return UNKNOWN;
        if (matches(p, w.goal ^ 1) != 0) return CONFLICT;
        bytes memory answer = bytes(explain(w, p, w.goal));
        if (answer.length == 0) return string.concat(describe(w, w.goal), ".");
        assembly ("memory-safe") { mstore(answer, sub(mload(answer), 1)) }
        return string(answer);
    }

    function conclusions(World memory w, Proof memory p, uint256 who) private pure returns (string memory) {
        string memory answer;
        for (uint256 i = 2; i <= w.count * 2; i += 2) {
            uint256 conflict = p.known[i] & p.known[i+1];
            if (who != 0) conflict &= 1 << who;
            if (conflict != 0) return CONFLICT;
        }
        for (uint256 i; i < w.used; ++i) {
            Rule memory r = w.rules[i];
            if (r.first == 0 && who == 0) continue;
            uint256 row = r.head & 255;
            uint256 bits = p.witness[i];
            if (who != 0) bits &= 1 << who;
            for (uint256 j = 1; bits != 0; ++j) {
                if (bits & (1 << j) == 0) continue;
                bits ^= 1 << j;
                string memory fact = describe(w, (j << 8) | row);
                if (bytes(answer).length + bytes(fact).length > 480) return string.concat(answer, " ...");
                answer = string.concat(answer, bytes(answer).length == 0 ? "" : " ", fact, ".");
            }
        }
        return bytes(answer).length == 0 ? UNKNOWN : answer;
    }

    function referent(World memory w, Input memory s) private pure returns (uint256) {
        if (peek(s) == "it" || peek(s) == "they" || peek(s) == "he" || peek(s) == "she") {
            uint256 only;
            for (uint256 i = 1; i <= w.count; ++i) {
                if (w.kinds[i] != Kind.Name) continue;
                if (w.words[i] == peek(s)) return subject(w, s);
                only = only == 0 ? i : type(uint256).max;
            }
            if (only != 0 && only != type(uint256).max) { ++s.at; return only; }
        }
        return subject(w, s);
    }

    function question(World memory w, Input memory s, uint256 learned, bool added) private pure returns (string memory) {
        bool detail = take(s, "why");
        if (detail && peek(s)[0] < "a") {
            uint256 id = w.goal >> 8;
            return why(w, infer(w, w.kinds[id] == Kind.Name ? 0 : id));
        }
        w.goal = 0;
        if (take(s, "what")) {
            if (take(s, "follows")) return conclusions(w, infer(w, 0), 0);
            if (take(s, "can")) {
                if (!take(s, "we") && !take(s, "you")) take(s, "i");
                if (!take(s, "conclude") && !take(s, "infer") && !take(s, "deduce")) return "";
                if (!take(s, "about")) return conclusions(w, infer(w, 0), 0);
            } else if (!take(s, "do") || !take(s, "you") || !take(s, "know") || !take(s, "about")) return "";
            uint256 person = referent(w, s);
            return person == 0 || person > learned ? "" : conclusions(w, infer(w, 0), person);
        }
        bool list = take(s, "who");
        bytes32 verb = peek(s);
        bool active = list && !copula(verb);
        if (!active) {
            if (!copula(verb)) return "";
            ++s.at;
        }
        bool plural = !list && (take(s, "all") || verb == "are" || verb == "do");
        bool general = plural || (!list && (take(s, "every") || take(s, "each")));
        uint256 who;
        if (general) {
            bytes32 word = label(s);
            who = symbol(w, plural ? nounBase(word) : word, Kind.Class);
        } else if (!list) who = referent(w, s);
        if (!list && who == 0) return "";
        uint256 prop = active ? predicate(w, s, "does", true) : predicate(w, s, verb, plural && verb == "are");
        if (prop == 0) return "";
        if (general && who > learned) return added ? UNKNOWN : "";
        Proof memory p = infer(w, general ? who : 0);
        if (list) {
            if (prop >> 1 > learned) return added ? UNKNOWN : "";
            if (p.known[prop] & p.known[prop ^ 1] != 0) return CONFLICT;
            string memory names;
            for (uint256 i = 1; i <= learned; ++i) {
                if (p.known[prop] & (1 << i) == 0) continue;
                w.goal = bytes(names).length == 0 ? (i << 8) | prop : 0;
                names = string.concat(names, bytes(names).length == 0 ? "" : ", ", text(w.words[i], true));
            }
            return bytes(names).length == 0 ? UNKNOWN : string.concat(names, ".");
        }
        if (who > learned && prop >> 1 > learned && !added) return "";
        uint256 atom = (who << 8) | prop;
        bool yes = matches(p, atom) != 0;
        bool no = matches(p, atom ^ 1) != 0;
        if (general && !no) {
            // A single counterexample refutes a universal claim. Even many
            // positive examples never establish it without a rule.
            uint256 counter = p.known[who << 1] & p.known[prop ^ 1];
            if (counter & (p.known[prop] | p.known[(who << 1) | 1]) != 0) return CONFLICT;
            if (counter != 0) {
                if (yes) return CONFLICT;
                uint256 i = 1;
                while (counter & (1 << i) == 0) ++i;
                w.goal = (i << 8) | (prop ^ 1);
                return detail ? why(w, p) : "No.";
            }
        }
        if (yes && no) return CONFLICT;
        if (!yes && !no) return UNKNOWN;
        w.goal = yes ? atom : atom ^ 1;
        if (detail) return why(w, p);
        return yes ? "Yes." : "No.";
    }

    function solve(bytes calldata prompt, uint256 state) external pure returns (string memory, uint256) {
        if (prompt.length > 256) return ("", state);
        World memory w;
        bool prior = deducing(state);
        uint256 base = prior ? restore(w, state) : state;
        Input memory s = lex(prompt);
        if (take(s, "given") || take(s, "assume") || take(s, "suppose")) take(s, "that");
        uint256 learned = w.count;
        string memory answer;
        bool added;
        while (peek(s) != 0) {
            if (w.used != 0 && (take(s, "and") || take(s, "so") || take(s, "then"))) take(s, ",");
            bytes32 start = peek(s);
            if (copula(start) || start == "who" || start == "why" || start == "what") {
                if (w.used == 0) return ("", base);
                answer = question(w, s, learned, added);
                while (take(s, "?") || take(s, ".")) {}
                if (bytes(answer).length == 0 || peek(s) != 0) return ("", base);
                break;
            }
            if (!statement(w, s)) return ("", base);
            if (peek(s) != 0 && peek(s) != "and" && !take(s, ".") && !take(s, ",")) return ("", base);
            while (take(s, ".")) {}
            learned = w.count;
            w.goal = 0;
            added = true;
        }
        if (!added && bytes(answer).length == 0) return ("", base);
        uint256 profile = Profile.encode(Profile.decode(base));
        uint256 saved = save(w, learned, profile);
        if (saved == 0) {
            if (bytes(answer).length == 0) answer = "I can't keep that many facts. Put them and the question together.";
            return (answer, prior ? state : profile);
        }
        return (bytes(answer).length == 0 ? "I'll use that in this conversation." : answer, saved);
    }
}
