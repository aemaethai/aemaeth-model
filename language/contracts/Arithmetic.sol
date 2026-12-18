// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Exact arithmetic for whole requests, not arithmetic substrings in conversation.
library Arithmetic {
    // Two cross products and their sum fit in int256 before reduction.
    int256 private constant LIMIT = 1e38 - 1;
    bytes32 private constant NUMBER = bytes32(uint256(1));
    bytes32 private constant END = bytes32(uint256(2));

    struct Cursor {
        uint256 pos;
        uint256 error; // Keep parsing after arithmetic errors to check the entire request.
    }

    struct Value {
        int256 n;
        int256 d;
    }

    // Completed additive terms, the product in progress and its pending operator.
    struct Frame {
        Value sum;
        Value term;
        bytes32 op;
        bool negate;
    }

    function space(bytes1 c) private pure returns (bool) {
        return c == " " || (c >= 0x09 && c <= 0x0d);
    }

    function digit(bytes1 c) private pure returns (bool) {
        return c >= "0" && c <= "9";
    }

    // Leave numeric tokens at their first character for decimal parsing.
    function next(bytes calldata s, Cursor memory p) private pure returns (bytes32 word) {
        uint256 i = p.pos;
        while (i < s.length && space(s[i])) ++i;
        if (i == s.length) return END;
        bytes1 c = s[i];
        if (digit(c) || c == ".") {
            p.pos = i;
            return NUMBER;
        }
        uint256 start = i;
        while (i < s.length) {
            bytes1 letter = s[i] | 0x20;
            if ((letter < "a" || letter > "z") && s[i] != "'") break;
            word |= bytes32(letter) >> ((i - start) * 8);
            ++i;
        }
        if (i == start) {
            word = c;
            ++i;
        }
        p.pos = i;
    }

    // Compact numeric dates are ambiguous with chains of subtractions or divisions.
    function date(bytes calldata s) private pure returns (bool) {
        uint256 n = s.length;
        if (n < 8 || n > 10) return false;
        uint256 a;
        while (a < n && digit(s[a])) ++a;
        if (a == n || (s[a] != "-" && s[a] != "/")) return false;
        uint256 b = a + 1;
        while (b < n && digit(s[b])) ++b;
        if (b == n || s[b] != s[a] || b == a + 1 || b > a + 3) return false;
        uint256 last = n - b - 1;
        if (!((a == 4 && last <= 2) || (a <= 2 && last == 4) || (a == 2 && last == 2))) return false;
        while (++b < n) if (!digit(s[b])) return false;
        return true;
    }

    function reduce(Cursor memory p, int256 n, int256 d) private pure returns (Value memory) {
        unchecked {
            if (p.error != 0) return Value(0, 1);
            if (d == 0) {
                p.error = 1;
                return Value(0, 1);
            }
            if (d < 0) (n, d) = (-n, -d);
            int256 a = n < 0 ? -n : n;
            int256 b = d;
            while (b != 0) (a, b) = (b, a % b);
            n /= a;
            d /= a;
            if (n > LIMIT || n < -LIMIT || d > LIMIT) {
                p.error = 2;
                return Value(0, 1);
            }
            return Value(n, d);
        }
    }

    function number(bytes calldata s, Cursor memory p) private pure returns (Value memory x) {
        int256 d = 1;
        int256 n;
        bool decimal;
        uint256 i = p.pos;
        while (i < s.length) {
            bytes1 c = s[i];
            if (digit(c)) {
                if (p.error == 0) {
                    unchecked {
                        n = n * 10 + int256(uint256(uint8(c) - 48));
                        if (decimal) d *= 10;
                    }
                    if (n > LIMIT || d > LIMIT) p.error = 2;
                }
            } else if (c == "." && !decimal && i + 1 < s.length && digit(s[i + 1])) {
                decimal = true;
            } else break;
            ++i;
        }
        if (i == p.pos) return x;
        p.pos = i;
        return reduce(p, n, d);
    }

    function add(Cursor memory p, Value memory a, Value memory b) private pure returns (Value memory) {
        unchecked {
            return reduce(p, a.n * b.d + b.n * a.d, a.d * b.d);
        }
    }

    function product(Cursor memory p, Value memory a, Value memory b, bytes32 op)
        private pure returns (Value memory)
    {
        unchecked {
            if (op == "/") return reduce(p, a.n * b.d, a.d * b.n);
            if (op == "%") a = reduce(p, a.n, a.d * 100);
            return reduce(p, a.n * b.n, a.d * b.d);
        }
    }

    function binary(bytes calldata s, Cursor memory p, bytes32 t) private pure returns (bytes32) {
        if (t == "+" || t == "plus") return "+";
        if (t == "-" || t == "minus") return "-";
        if (t == "*" || t == "times") return "*";
        // Require a word boundary before x so 0x-prefixed addresses never multiply.
        if (t == "x" && space(s[p.pos - 2])) return "*";
        if (t == "/" || t == "over") return "/";
        if (t == "divided" || t == "multiplied") {
            if (next(s, p) != "by") return 0;
            if (t == "divided") return "/";
            return "*";
        }
        if ((t == "%" || t == "percent") && next(s, p) == "of") return "%";
        return 0;
    }

    function solve(bytes calldata prompt) internal pure returns (string memory) {
        uint256 n = prompt.length;
        while (n != 0 && space(prompt[n - 1])) --n;
        if (n < 3) return "";
        bytes1 last = prompt[n - 1];
        if (last == "?" || last == "." || last == "=") {
            --n;
            while (n != 0 && space(prompt[n - 1])) --n;
        }
        if (n < 3 || (!digit(prompt[n - 1]) && prompt[n - 1] != ")")) return "";
        bytes calldata s = prompt[:n];
        Cursor memory p;
        bytes32 t = next(s, p);
        if (t == "what" || t == "how") {
            if (t == "how" && next(s, p) != "much") return "";
            if (next(s, p) != "is") return "";
            t = next(s, p);
        } else if (t == "what's" || t == "calculate" || t == "compute" || t == "evaluate" || t == "solve") {
            t = next(s, p);
        }
        if (t == NUMBER && date(s[p.pos:])) return "";

        Frame memory f;
        f.sum.d = 1;
        Frame[] memory parents;
        uint256 depth;
        bool operated;
        while (t != END) {
            f.negate = f.op == "-";
            while (t == "-" || t == "+" || t == "negative" || t == "minus") {
                if (t != "+") f.negate = !f.negate;
                t = next(s, p);
            }
            if (t == "(") {
                // Each open frame needs a closing byte. Never recurse on the EVM stack.
                if (parents.length == 0) parents = new Frame[](n / 2);
                if (depth == parents.length) return "";
                parents[depth++] = f;
                f = Frame(Value(0, 1), Value(0, 1), 0, false);
                t = next(s, p);
                continue;
            }
            if (t != NUMBER) return "";
            Value memory x = number(s, p);
            if (x.d == 0) return "";
            while (true) {
                if (f.negate) x.n = -x.n;
                if (f.op == "*" || f.op == "/" || f.op == "%") x = product(p, f.term, x, f.op);
                f.term = x;
                t = next(s, p);
                if (t == END || t == ")") {
                    x = add(p, f.sum, x);
                    if (t == END) {
                        if (depth != 0 || !operated) return "";
                        if (p.error == 1) return "Division by zero is undefined.";
                        if (p.error == 2) return "The numbers are too large.";
                        return render(x);
                    }
                    if (depth == 0) return "";
                    f = parents[--depth];
                    continue;
                }
                f.op = binary(s, p, t);
                if (f.op == 0) return "";
                if (f.op == "+" || f.op == "-") f.sum = add(p, f.sum, x);
                operated = true;
                t = next(s, p);
                break;
            }
        }
        return "";
    }

    function digits(bytes memory out, uint256 at, uint256 n, uint256 places) private pure returns (uint256) {
        unchecked {
            while (places != 0) {
                out[--at] = bytes1(uint8(48 + n % 10));
                n /= 10;
                if (--places == 0) out[--at] = ".";
            }
            do {
                out[--at] = bytes1(uint8(48 + n % 10));
                n /= 10;
            } while (n != 0);
            return at;
        }
    }

    function render(Value memory x) private pure returns (string memory) {
        // At most two 38-digit magnitudes, a sign and a slash. Write backwards.
        bytes memory out = new bytes(80);
        uint256 at = out.length;
        uint256 n = uint256(x.n < 0 ? -x.n : x.n);
        uint256 d = uint256(x.d);
        uint256 places;
        if (d != 1) {
            if (1e18 % d == 0) {
                n *= 1e18 / d;
                places = 18;
                while (n % 10 == 0) {
                    n /= 10;
                    --places;
                }
            } else {
                at = digits(out, at, d, 0);
                out[--at] = "/";
            }
        }
        at = digits(out, at, n, places);
        if (x.n < 0) out[--at] = "-";
        assembly ("memory-safe") {
            out := add(out, at)
            mstore(out, sub(80, at))
        }
        return string(out);
    }
}
