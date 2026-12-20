// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Quantized five-word convolution. The first layer is a sum of six
/// embedding rows; the second is a 30 x 16 matrix with a clipped ReLU.
library Sequence {
    struct Span {
        uint256 count;
        uint256 start;
        uint256 end;
        uint256 role;
        bool question;
        uint256 referent;
        uint256 evidence;
    }

    function locate(address dictionary, address network, address events, bytes calldata text, uint256 task)
        internal view returns (Span memory span)
    {
        if (text.length == 0 || text.length > 256 || task > 3) return span;
        bytes memory links = dictionary.code;
        bytes memory layer = network.code;
        assembly ("memory-safe") {
            // The word table has the same buckets and 48-bit fingerprints
            // as Exchange. The high byte is its context vocabulary index.
            function word(dir, key, unknown) -> row {
                let page := mod(shr(8, key), div(mload(dir), 20))
                let addr := mload(add(add(dir, 21), mul(page, 20)))
                extcodecopy(addr, 0, add(33, shl(1, and(key, 255))), 4)
                let end := and(shr(224, mload(0)), 65535)
                for { let p := shr(240, mload(0)) } lt(p, end) { p := add(p, 38) } {
                    extcodecopy(addr, 0, add(p, 1), 38)
                    if eq(key, shr(208, mload(0))) { row := mload(6) leave }
                }
                row := unknown
            }
            // Records: word vector, shape, start, exclusive end, output.
            // Only ASCII spans with unambiguous word boundaries are copied.
            function scan(dir, net, first, start, end) -> n, question {
                let alphabet := 0x7fffffe07fffffe03ff000000000000
                let previous := 0
                for { let p := start } lt(p, end) {} {
                    let c := byte(0, calldataload(p))
                    if iszero(and(shr(c, alphabet), 1)) {
                        if or(or(lt(c, 32), gt(c, 126)), or(eq(c, 64), or(eq(c, 60), eq(c, 62)))) { n := 0 leave }
                        if eq(c, 63) { question := 1 }
                        previous := c
                        p := add(p, 1)
                        continue
                    }
                    if eq(n, 36) { n := 0 leave }
                    let begin := p
                    let shape := add(lt(sub(c, 65), 26), shl(1, lt(c, 58)))
                    if iszero(eq(previous, 32)) { shape := add(shape, 4) }
                    let h := 14695981039346656037
                    for {} 1 {} {
                        previous := or(c, 32)
                        h := mul(xor(h, previous), 1099511628211)
                        p := add(p, 1)
                        if eq(p, end) { c := 0 break }
                        c := byte(0, calldataload(p))
                        if iszero(and(shr(c, alphabet), 1)) { break }
                    }
                    if gt(sub(p, begin), 24) { n := 0 leave }
                    if iszero(eq(c, 32)) { shape := add(shape, 8) }
                    if eq(previous, 115) { shape := add(shape, 16) }
                    let at := add(first, mul(n, 160))
                    mstore(at, word(dir, and(h, 0xffffffffffff), mload(add(net, 992))))
                    mstore(add(at, 32), shape)
                    mstore(add(at, 64), sub(begin, start))
                    mstore(add(at, 96), sub(p, start))
                    mstore(add(at, 128), and(h, 0xffffffffffff))
                    n := add(n, 1)
                }
            }
            // Vote on what happened, separately from identifying the
            // participants. Each feature supports at most two events.
            function vote(dir, scores, key) {
                let key48 := and(key, 0xffffffffffff)
                extcodecopy(dir, 0, add(81, mul(20, and(shr(8, key48), 1))), 20)
                let addr := shr(96, mload(0))
                extcodecopy(addr, 0, add(1, shl(1, and(key48, 255))), 4)
                let end := and(shr(224, mload(0)), 65535)
                for { let i := shr(240, mload(0)) } lt(i, end) { i := add(i, 10) } {
                    extcodecopy(addr, 0, add(i, 1), 10)
                    let entry := mload(0)
                    if eq(shr(208, entry), key48) {
                        let slot := add(scores, shl(5, byte(7, entry)))
                        mstore(slot, add(mload(slot), byte(6, entry)))
                        if byte(8, entry) {
                            slot := add(scores, shl(5, byte(9, entry)))
                            mstore(slot, add(mload(slot), byte(8, entry)))
                        }
                        leave
                    }
                }
            }
            function matchEvent(dir, first, last) -> evidence {
                let scores := add(last, 320)
                calldatacopy(scores, calldatasize(), 3872)
                let prior := 14695981039346656037
                for { let p := first } lt(p, last) { p := add(p, 160) } {
                    let key := mload(add(p, 128))
                    vote(dir, scores, key)
                    vote(dir, scores, xor(mul(prior, 1099511628211), key))
                    prior := key
                }
                vote(dir, scores, xor(mul(prior, 1099511628211), 14695981039346656037))
                let best := 0
                let second := 0
                let winner := 0
                for { let i := 1 } lt(i, 121) { i := add(i, 1) } {
                    let score := mload(add(scores, shl(5, i)))
                    if gt(score, best) { second := best best := score winner := i continue }
                    if gt(score, second) { second := score }
                }
                evidence := or(shl(8, sub(best, shr(1, second))), winner)
            }
            function near(net, base, p) -> v {
                let index := byte(0, mload(p))
                v := mload(add(net, shl(5, add(base, index))))
            }
            function far(net, base, p) -> v {
                let index := byte(0, mload(p))
                v := mload(add(net, shl(5, add(base, mul(index, lt(index, 48))))))
            }
            function predict(net, p, taskId) -> output {
                let shape := add(add(608, shl(5, taskId)), mload(add(p, 32)))
                let hidden := add(mload(p), mload(add(net, shl(5, shape))))
                hidden := add(hidden, add(near(net, 32, sub(p, 160)), near(net, 272, add(p, 160))))
                hidden := add(hidden, add(far(net, 512, sub(p, 320)), far(net, 560, add(p, 320))))
                output := mload(add(net, 960))
                // Six unsigned inputs in [0,42]. Recover the signed sum,
                // round half up, and clip to four bits before projection.
                for { let i := 2 } lt(i, 32) { i := add(i, 1) } {
                    let a := byte(i, hidden)
                    if gt(a, 126) {
                        a := shr(1, sub(a, 125))
                        if gt(a, 15) { a := 15 }
                        output := add(output, mul(a, mload(add(net, shl(5, sub(i, 2))))))
                    }
                }
            }
            function value(v, i) -> score { score := and(shr(shl(4, sub(15, i)), v), 65535) }
            function top(v, at, end) -> index {
                index := at
                let high := value(v, at)
                for { let i := add(at, 1) } lt(i, end) { i := add(i, 1) } {
                    let score := value(v, i)
                    if gt(score, high) { index := i high := score }
                }
            }
            function mentions(first, last, dst) {
                let open := 0
                let best := 0
                for { let p := first } lt(p, last) { p := add(p, 160) } {
                    let v := mload(add(p, 128))
                    let mark := top(v, 0, 5)
                    if iszero(mark) { open := 0 continue }
                    if eq(mark, 1) { open := p continue }
                    if eq(mark, 2) { continue }
                    if eq(mark, 4) { open := p }
                    if iszero(open) { continue }
                    let a := mload(add(open, 64))
                    let b := mload(add(p, 96))
                    let role := sub(top(v, 5, 10), 4)
                    // A time alone rarely identifies the subject. Prefer a
                    // specific actor when two spans have similar salience.
                    let score := sub(add(65536, value(v, 11)), value(v, 10))
                    if lt(role, 3) { score := add(score, 95) }
                    if byte(1, mload(p)) { score := add(score, 72) }
                    if eq(role, 5) { score := sub(score, 160) }
                    if lt(open, p) { score := add(score, 42) }
                    if and(and(gt(score, best), lt(sub(p, open), 1120)), and(gt(sub(b, a), 2), lt(sub(b, a), 65))) {
                        mstore(add(dst, 32), a)
                        mstore(add(dst, 64), b)
                        mstore(add(dst, 96), role)
                        mstore(add(dst, 160), byte(1, mload(p)))
                        best := score
                    }
                    open := 0
                }
            }
            function edit(first, last, dst) {
                // Best ordered start/end pair, relative to the competing
                // outside and interior scores. Never take half an option.
                let high := 0
                let start := 0
                let best := 131072
                for { let p := first } lt(p, last) { p := add(p, 160) } {
                    let v := mload(add(p, 128))
                    let baseline := value(v, 12)
                    if gt(value(v, 14), baseline) { baseline := value(v, 14) }
                    let score := sub(add(add(high, 65536), value(v, 15)), baseline)
                    if gt(score, best) {
                        best := score
                        mstore(add(dst, 32), start)
                        mstore(add(dst, 64), mload(add(p, 96)))
                    }
                    let left := sub(add(65536, value(v, 13)), baseline)
                    if gt(left, high) { high := left start := mload(add(p, 64)) }
                }
            }
            let net := add(layer, 33)
            let first := add(mload(64), 320)
            let n, question := scan(links, net, first, text.offset, add(text.offset, text.length))
            if n {
                mstore(span, n)
                mstore(add(span, 128), question)
                let last := add(first, mul(160, n))
                if and(and(iszero(question), gt(n, 6)), iszero(iszero(events))) {
                    mstore(add(span, 192), matchEvent(events, first, last))
                }
                // Padding is the learned sentence edge, not an unknown.
                mstore(sub(first, 320), shl(248, 1))
                mstore(sub(first, 160), shl(248, 1))
                mstore(last, shl(248, 1))
                mstore(add(last, 160), shl(248, 1))
                for { let p := first } lt(p, last) { p := add(p, 160) } {
                    mstore(add(p, 128), predict(net, p, task))
                }
                switch task
                case 0 { mentions(first, last, span) }
                default { edit(first, last, span) }
            }
        }
    }
}
