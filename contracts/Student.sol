// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Pages, Weights} from "./Pages.sol";
import {Cues} from "./Cues.sol";
import {Dialogue} from "./Dialogue.sol";
import {EtherPrice} from "./EtherPrice.sol";
import {Profile} from "./Profile.sol";

/// Each EVM word represents 256 signs. The decoder reads tied token embeddings,
/// write gates, a dense projection, sparse residuals and finally the tokenizer.
library Neural {
    function generate(bytes memory links, uint8 topic, uint256 seed, bytes[3] memory slots, bytes memory text)
        internal view returns (string memory answer)
    {
        bytes memory weights = Weights.read(links, false);
        bytes memory input = bytes.concat(" ", text);
        assembly ("memory-safe") {
            // Binary dot product = 256 - 2 * popcount(a XOR b). The byte sum
            // wraps only for the unique antipodal vector, distance 256.
            function distance(a, b) -> d {
                let x := xor(a, b)
                d := shl(8, eq(x, not(0)))
                x := sub(x, and(shr(1, x), div(mload(0), 3)))
                let pairs := div(mload(0), 5)
                x := add(and(x, pairs), and(shr(2, x), pairs))
                x := and(add(x, shr(4, x)), div(mload(0), 17))
                d := add(d, shr(248, mul(x, div(mload(0), 255))))
            }
            function majority(x, y, z) -> m { m := or(and(x, y), and(xor(x, y), z)) }
            function u16(p) -> n { n := shr(240, mload(p)) }
            // Scratch from the free pointer: 8 x 128 ANS entries, 256 dense
            // words, 8 scatter masks, then the piece table and hash heads.
            // Each entry emits a whole prefix of the error bitmap. Split a
            // range in proportion to the bit rate until it can't split again.
            function tables() {
                let p := mload(0x40)
                for { let rates := 0x80614d3a291a0e05 } rates { rates := shr(8, rates) } {
                    let end := add(p, 4096)
                    mstore(p, shl(232, 128))
                    for {} lt(p, end) {} {
                        let node := mload(p)
                        let width := byte(0, node)
                        let freq := and(shr(232, node), 65535)
                        let bits := and(node, 0xffffffffffffffff)
                        for {} lt(width, 64) {} {
                            let ones := shr(8, add(128, mul(freq, and(rates, 255))))
                            if or(iszero(ones), eq(ones, freq)) { break }
                            freq := sub(freq, ones)
                            // Save the right child in its first slot, visit left.
                            let right := or(bits, shl(width, 1))
                            width := add(width, 1)
                            mstore(add(p, shl(5, freq)), or(right, or(shl(248, width), shl(232, ones))))
                        }
                        let entry := or(bits, or(shl(248, width), shl(232, freq)))
                        for { let r := 0 } lt(r, freq) { r := add(r, 1) } {
                            mstore(p, or(entry, shl(224, r)))
                            p := add(p, 32)
                        }
                    }
                }
            }
            function errors(code, boundary, rates) -> bits {
                let base := mload(0x40)
                let first := add(base, shl(12, and(rates, 7)))
                let second := add(base, shl(12, and(shr(5, rates), 7)))
                for { let pos := 0 } lt(pos, 256) {} {
                    if iszero(code) { break }
                    let table := first
                    if iszero(lt(pos, boundary)) { table := second }
                    let entry := mload(add(table, shl(5, and(code, 127))))
                    bits := or(bits, shl(pos, and(entry, 0xffffffffffffffff)))
                    pos := add(pos, byte(0, entry))
                    code := add(mul(shr(7, code), byte(2, entry)), byte(3, entry))
                }
            }
            // One absolute bit position per 32 rows. Sum preceding lengths
            // in parallel in 16-bit lanes (each byte stores length minus 1).
            function record(model, index) -> code, raw {
                let p := add(add(model, 0x101fb), mul(35, shr(5, index)))
                let sizes := mload(add(p, 3))
                let k := and(index, 31)
                let n := add(1, byte(k, sizes))
                let prior := shr(sub(256, shl(3, k)), sizes)
                let mask := div(not(0), 257)
                let pairs := add(and(prior, mask), and(shr(8, prior), mask))
                let start := add(add(shr(232, mload(p)), k), shr(240, mul(pairs, div(not(0), 65535))))
                p := add(add(model, 0x11c3b), shr(3, start))
                let shift := and(start, 7)
                let chunk := or(shl(shift, mload(p)), shr(sub(256, shift), mload(add(p, 32))))
                raw := eq(n, 256)
                code := shr(sub(256, n), chunk)
                if iszero(raw) { code := add(code, sub(shl(n, 1), 1)) }
            }
            function projection(model) {
                let dense := add(mload(0x40), 0x8000)
                for { let i := 0 } lt(i, 256) { i := add(i, 1) } {
                    let row, raw := record(model, i)
                    if iszero(raw) {
                        let ref := mload(add(dense, shl(5, and(row, 255))))
                        if and(row, 256) { ref := not(ref) }
                        row := xor(ref, errors(shr(12, row), 256, shr(9, row)))
                    }
                    mstore(add(dense, shl(5, i)), row)
                }
            }
            // Undo parallel bit extraction. Prefix parity identifies lanes
            // moving by 1, 2, ... 128 places. Apply these masks in reverse.
            function scatter(bits, mask) -> result {
                let p := add(mload(0x40), 0xa000)
                let holes := shl(1, not(mask))
                let lanes := mask
                for { let s := 1 } lt(s, 256) { s := shl(1, s) } {
                    let m := xor(holes, shl(1, holes))
                    m := xor(m, shl(2, m))
                    m := xor(m, shl(4, m))
                    m := xor(m, shl(8, m))
                    m := xor(m, shl(16, m))
                    m := xor(m, shl(32, m))
                    m := xor(m, shl(64, m))
                    m := xor(m, shl(128, m))
                    let move := and(m, lanes)
                    mstore(p, move)
                    p := add(p, 32)
                    lanes := or(xor(lanes, move), shr(s, move))
                    holes := and(holes, not(m))
                }
                for { let s := 128 } s { s := shr(1, s) } {
                    p := sub(p, 32)
                    bits := xor(bits, and(xor(bits, shl(s, bits)), mload(p)))
                }
                result := and(bits, mask)
            }
            function reference(model, code) -> word, rest {
                let group := and(code, 7)
                let id := or(and(shr(3, code), 1023), shl(11, and(group, 1)))
                rest := shr(13, code)
                if lt(group, 6) {
                    let size := shl(group, 4)
                    let rank := add(sub(size, 4), and(shr(3, code), sub(size, 1)))
                    id := u16(add(add(model, 0x10000), shl(1, rank)))
                    rest := shr(add(group, 5), code)
                }
                if iszero(and(id, 1024)) { word := mload(add(model, shl(5, and(id, 1023)))) }
                if and(id, 2048) { word := not(word) }
            }
            // Predict from one, two, three or five signed embeddings. Only
            // the compression changes: XOR back every differing bit before use.
            function restore(model, code) -> row {
                let mode := and(shr(3, code), 3)
                let a, rest := reference(model, shr(add(5, mul(3, iszero(iszero(mode)))), code))
                if iszero(mode) { row := xor(a, errors(rest, 256, code)) leave }
                let b
                b, rest := reference(model, rest)
                let mask := xor(a, b)
                row := a
                if gt(mode, 1) {
                    let c
                    c, rest := reference(model, rest)
                    row := majority(a, b, c)
                    switch mode
                    case 2 { mask := or(mask, xor(a, c)) }
                    default {
                        let d, e
                        d, rest := reference(model, rest)
                        e, rest := reference(model, rest)
                        let one := xor(mask, c)
                        mask := xor(row, xor(and(d, e), and(one, xor(d, e))))
                        row := or(and(row, or(one, or(d, e))), and(one, and(d, e)))
                    }
                }
                let n := distance(mask, 0)
                let diff := errors(rest, n, code)
                row := xor(row, or(scatter(diff, mask), scatter(shr(n, diff), not(mask))))
            }
            function bucket(dict, chunk) -> p {
                let hash := and(add(mul(byte(0, chunk), 131), byte(1, chunk)), 1023)
                p := add(add(dict, 0x8000), shl(1, hash))
            }
            // Expand up to 13 five-bit letters into ASCII in four parallel
            // shifts. Zero length marks a literal. Rebuild prefix chains once.
            function vocabulary(dict, data) {
                calldatacopy(add(dict, 0x8000), calldatasize(), 2048)
                let pos := shl(3, data)
                for { let id := 99 } lt(id, 1024) { id := add(id, 1) } {
                    let chunk := shl(and(pos, 7), mload(shr(3, pos)))
                    let n := shr(252, chunk)
                    let word := shl(8, chunk)
                    switch n
                    case 0 {
                        n := and(byte(0, chunk), 15)
                        pos := add(pos, shl(3, add(n, 1)))
                    }
                    default {
                        pos := add(pos, add(6, mul(5, n)))
                        word := shr(191, shl(6, chunk))
                        { let lo := and(word, 0xffffffffff) word := or(lo, shl(24, xor(lo, word))) }
                        { let lo := and(word, 0xfffff00000000000fffff) word := or(lo, shl(12, xor(lo, word))) }
                        { let lo := and(word, 0x1f000003ff000003ff000003ff) word := or(lo, shl(6, xor(lo, word))) }
                        { let lo := and(word, 0x1f001f001f001f001f001f001f) word := or(lo, shl(3, xor(lo, word))) }
                        word := shl(152, or(word, 0x60606060606060606060606060))
                        if and(byte(0, chunk), 4) { word := xor(word, shl(248, 32)) }
                        if and(byte(0, chunk), 8) { word := or(shr(8, word), shl(248, 32)) n := add(n, 1) }
                    }
                    let head := bucket(dict, word)
                    mstore(add(dict, shl(5, id)), or(and(word, not(0xffffff)), or(shl(16, n), u16(head))))
                    mstore8(head, shr(8, id))
                    mstore8(add(head, 1), id)
                }
            }

            // Greedy longest prefix; printable ASCII falls back to a byte.
            // Slot tokens are generated only, never interpreted in the prompt.
            function tokenize(dict, p, remaining) -> token, size {
                let chunk := mload(p)
                let c := byte(0, chunk)
                token := 4
                if and(gt(c, 31), lt(c, 127)) { token := sub(c, 28) }
                size := 1
                if gt(remaining, 1) {
                    for { let id := u16(bucket(dict, chunk)) } id {} {
                        let word := mload(add(dict, shl(5, id)))
                        let n := byte(29, word)
                        if iszero(or(gt(n, remaining), shr(sub(256, shl(3, n)), xor(chunk, word)))) {
                            if gt(n, size) { token := id size := n }
                        }
                        id := and(word, 65535)
                    }
                }
            }
            // Per-channel hard gate: s' = (1-g)*s + g*E[token]. Cache the
            // key and its resulting value for subsequent full attention.
            function consume(model, past, id, state) -> next {
                let row := add(model, shl(5, id))
                let key := mload(row)
                next := xor(state, and(mload(add(row, 0x8000)), xor(state, key)))
                mstore(past, key)
                mstore(add(past, 32), next)
            }
            function attend(start, end) -> value {
                let q := sub(end, 64)
                let query := mload(q)
                let best := 257
                value := mload(add(q, 32))
                for { let p := start } lt(p, q) { p := add(p, 64) } {
                    let d := distance(query, mload(p))
                    if lt(d, best) { best := d value := mload(add(p, 32)) }
                }
                value := or(shl(17, value), shr(239, value))
            }
            function project(x) -> h {
                let dense := add(mload(0x40), 0x8000)
                let end := add(dense, 8192)
                for { let p := dense } lt(p, end) { p := add(p, 128) } {
                    h := or(shl(1, h), lt(distance(x, mload(p)), 129))
                    h := or(shl(1, h), lt(distance(x, mload(add(p, 32))), 129))
                    h := or(shl(1, h), lt(distance(x, mload(add(p, 64))), 129))
                    h := or(shl(1, h), lt(distance(x, mload(add(p, 96))), 129))
                }
            }
            function residual(model, topicId, history, k) -> row {
                let n := add(add(and(k, 3), 1), gt(k, 3))
                let key := or(shl(60, k), and(history, sub(shl(mul(12, n), 1), 1)))
                if lt(k, 4) { key := or(key, shl(48, add(topicId, 1))) }
                let hash := and(mul(key, 0x9e3779b97f4a7c15), 0xffffffffffffffff)
                let index := shr(64, mul(hash, 5888))
                let code, raw := record(model, add(index, 256))
                row := code
                if iszero(raw) { row := restore(model, code) }
            }
            function triple(a, b, c) -> low, high {
                low := xor(xor(a, b), c)
                high := majority(a, b, c)
            }
            // Bit-sliced sign of nine residuals, with no cross-lane carry.
            function combine(model, topicId, history, dense) -> h {
                let a, b := triple(dense, residual(model, topicId, history, 0), residual(model, topicId, history, 1))
                let c, d := triple(residual(model, topicId, history, 2), residual(model, topicId, history, 3), residual(model, topicId, history, 4))
                let e, f := triple(residual(model, topicId, history, 5), residual(model, topicId, history, 6), residual(model, topicId, history, 7))
                let two := majority(b, d, f)
                h := or(and(and(b, d), f), and(two, or(or(a, c), e)))
                h := or(h, and(or(or(b, d), f), and(and(a, c), e)))
            }
            // Every step scores every token, including EOS. No allowed-next
            // table, response offsets, or text assembled by the caller.
            function predict(model, hidden) -> id {
                let best := 257
                let end := add(model, 0x8000)
                // Keep four SWAR counts inline: the shared masks stay on the
                // stack and an antipode check is needed only for a new best.
                // Strict comparison in ID order preserves the first tied row.
                for { let p := model } lt(p, end) { p := add(p, 128) } {
                    {
                        let diff := xor(hidden, mload(p))
                        let x := sub(diff, and(shr(1, diff), div(mload(0), 3)))
                        let pairs := div(mload(0), 5)
                        x := add(and(x, pairs), and(shr(2, x), pairs))
                        x := and(add(x, shr(4, x)), div(mload(0), 17))
                        let d := shr(248, mul(x, div(mload(0), 255)))
                        if lt(d, best) { if iszero(eq(diff, not(0))) { best := d id := p } }
                    }
                    {
                        let diff := xor(hidden, mload(add(p, 32)))
                        let x := sub(diff, and(shr(1, diff), div(mload(0), 3)))
                        let pairs := div(mload(0), 5)
                        x := add(and(x, pairs), and(shr(2, x), pairs))
                        x := and(add(x, shr(4, x)), div(mload(0), 17))
                        let d := shr(248, mul(x, div(mload(0), 255)))
                        if lt(d, best) { if iszero(eq(diff, not(0))) { best := d id := add(p, 32) } }
                    }
                    {
                        let diff := xor(hidden, mload(add(p, 64)))
                        let x := sub(diff, and(shr(1, diff), div(mload(0), 3)))
                        let pairs := div(mload(0), 5)
                        x := add(and(x, pairs), and(shr(2, x), pairs))
                        x := and(add(x, shr(4, x)), div(mload(0), 17))
                        let d := shr(248, mul(x, div(mload(0), 255)))
                        if lt(d, best) { if iszero(eq(diff, not(0))) { best := d id := add(p, 64) } }
                    }
                    {
                        let diff := xor(hidden, mload(add(p, 96)))
                        let x := sub(diff, and(shr(1, diff), div(mload(0), 3)))
                        let pairs := div(mload(0), 5)
                        x := add(and(x, pairs), and(shr(2, x), pairs))
                        x := and(add(x, shr(4, x)), div(mload(0), 17))
                        let d := shr(248, mul(x, div(mload(0), 255)))
                        if lt(d, best) { if iszero(eq(diff, not(0))) { best := d id := add(p, 96) } }
                    }
                }
                id := shr(5, sub(id, model))
            }
            function append(dst, dict, fields, id) -> end {
                if lt(id, 4) {
                    let data := mload(add(fields, shl(5, sub(id, 1))))
                    mstore8(dst, 32)
                    dst := add(dst, 1)
                    mcopy(dst, add(data, 32), mload(data))
                    end := add(dst, mload(data))
                    leave
                }
                if lt(id, 99) {
                    mstore8(dst, add(id, 28))
                    end := add(dst, 1)
                    leave
                }
                let word := add(dict, shl(5, id))
                let n := byte(29, mload(word))
                mcopy(dst, word, n)
                end := add(dst, n)
            }
            function prefill(model, inputText, start, label, entropy) -> past, state, dict, style {
                let heads := add(model, shr(232, mload(add(model, 0x101f8))))
                let glyphs := add(add(heads, 1), byte(0, mload(heads)))
                dict := add(mload(0x40), 0xa100)
                vocabulary(dict, glyphs)
                let opening := 0
                for { let h := add(heads, 1) } lt(h, glyphs) {} {
                    if eq(byte(0, mload(h)), label) { opening := add(h, 1) break }
                    h := add(add(h, 2), shl(1, byte(1, mload(h))))
                }
                // Fold only ASCII in the tokenizer's private copy. The original
                // prompt and the case-sensitive profile are never modified.
                let p := add(inputText, 32)
                let end := add(p, mload(inputText))
                for { let cursor := p } lt(cursor, end) { cursor := add(cursor, 1) } {
                    let c := byte(0, mload(cursor))
                    if lt(sub(c, 65), 26) { mstore8(cursor, add(c, 32)) }
                }
                let scores := 0
                past := start
                for {} and(lt(p, end), lt(past, add(start, 2048))) {} {
                    let id, n := tokenize(dict, p, sub(end, p))
                    state := consume(model, past, id, state)
                    if opening {
                        let limit := add(opening, shl(1, byte(0, mload(opening))))
                        for { let at := add(opening, 1) } lt(at, limit) { at := add(at, 2) } {
                            let token := byte(0, mload(at))
                            if gt(token, id) { break }
                            if eq(token, id) {
                                let vote := byte(1, mload(at))
                                scores := add(scores, shl(mul(16, and(vote, 3)), shr(2, vote)))
                                break
                            }
                        }
                    }
                    past := add(past, 64)
                    p := add(p, n)
                }
                // A draw only breaks ties; salient prompt tokens take precedence.
                style := and(entropy, 3)
                let high := and(shr(mul(16, style), scores), 65535)
                for { let i := 0 } lt(i, 4) { i := add(i, 1) } {
                    let score := and(shr(mul(16, i), scores), 65535)
                    if gt(score, high) { high := score style := i }
                }
            }
            let model := add(weights, 32)
            // Derive repeating popcount masks from scratch rather than
            // paying for compiler-emitted CODECOPYs in every comparison.
            mstore(0, not(0))
            tables()
            projection(model)
            let start := add(mload(0x40), 0x12900)
            let current := and(topic, 255)
            let past, state, dict, style := prefill(model, input, start, current, seed)
            let question := or(shl(1, state), shr(255, state))
            let history := add(add(2048, shl(8, style)), current)
            let attention := 0
            // At most 32 prompt tokens and 32 generated tokens, 64 bytes each.
            answer := add(start, 4096)
            let out := add(answer, 32)
            for { let i := 0 } lt(i, 32) { i := add(i, 1) } {
                if iszero(and(i, 3)) { attention := attend(start, past) }
                let h := project(majority(state, attention, question))
                let token := predict(model, combine(model, current, history, h))
                if iszero(token) { break }
                out := append(out, dict, slots, token)
                history := or(shl(12, history), token)
                state := consume(model, past, token, state)
                past := add(past, 64)
            }
            // The tokenizer prepends a word boundary before the first word.
            if and(gt(out, add(answer, 32)), eq(byte(0, mload(add(answer, 32))), 32)) { answer := add(answer, 1) }
            mstore(answer, sub(out, add(answer, 32)))
            mstore(out, 0)
            mstore(0x40, and(add(out, 31), not(31)))
        }
    }
}

/// Separate code limit for inference and the read-only price tool. No admin.
contract Pulse {
    function quote(bytes memory text) external view returns (string memory) {
        return EtherPrice.answer(text);
    }

    function speak(bytes memory links, uint8 topic, uint256 seed, bytes[3] memory slots, bytes memory text)
        external view returns (string memory)
    {
        return Neural.generate(links, topic, seed, slots, text);
    }
}

contract AemaethStudent is Pages {
    Pulse public immutable engine;

    constructor(bytes memory links) Pages(links) { engine = new Pulse(); }

    function respond(bytes memory text, uint256 context, bytes memory cues, bytes memory links)
        internal view override returns (string memory, uint256)
    {
        string memory price = engine.quote(text);
        if (bytes(price).length != 0) {
            Profile.decode(context);
            return (price, context);
        }
        (uint8 topic, uint256 seed, bytes[3] memory slots, uint256 next) = Dialogue.prepare(text, context, cues);
        if (topic == Cues.UNKNOWN) return ("", next);
        return (engine.speak(links, topic, seed, slots, text), next);
    }
}

contract StudentPreview {
    constructor(bytes memory addresses, bytes memory input, uint256 context) {
        bytes memory links = bytes.concat(hex"00", addresses);
        bytes memory output;
        if (links[1] != 0) {
            bytes memory price = bytes(EtherPrice.answer(input));
            if (price.length != 0) {
                Profile.decode(context);
                // A neural handoff starts with a zero-padded uint8. Mark a
                // complete first-stage reply so the client skips the decoder.
                output = bytes.concat(hex"ff", price);
            } else {
                (uint8 topic, uint256 seed, bytes[3] memory slots, uint256 next) = Dialogue.prepare(input, context, Weights.read(links, true));
                if (topic != Cues.UNKNOWN) output = abi.encode(topic, seed, slots, input);
                context = next;
            }
        } else {
            (uint8 topic, uint256 seed, bytes[3] memory slots, bytes memory text) = abi.decode(input, (uint8, uint256, bytes[3], bytes));
            output = bytes(Neural.generate(links, topic, seed, slots, text));
        }
        bytes memory result = abi.encode(output, context, block.number);
        assembly ("memory-safe") { return(add(result, 32), mload(result)) }
    }
}
