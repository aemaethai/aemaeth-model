// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Pages, Weights} from "./Pages.sol";
import {Cues} from "./Cues.sol";
import {Dialogue} from "./Dialogue.sol";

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
                x := sub(x, and(shr(1, x), 0x5555555555555555555555555555555555555555555555555555555555555555))
                let pairs := 0x3333333333333333333333333333333333333333333333333333333333333333
                x := add(and(x, pairs), and(shr(2, x), pairs))
                x := and(add(x, shr(4, x)), 0x0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f)
                d := add(d, shr(248, mul(x, 0x0101010101010101010101010101010101010101010101010101010101010101)))
            }
            function majority(x, y, z) -> m { m := or(and(x, y), and(xor(x, y), z)) }
            function u16(p) -> n { n := shr(240, mload(p)) }
            function piece(dict, id) -> p { p := add(dict, u16(add(dict, shl(1, id)))) }

            // Greedy longest prefix; printable ASCII falls back to a byte.
            // Slot tokens are generated only, never interpreted in the prompt.
            function tokenize(dict, p, remaining) -> token, size {
                let chunk := mload(p)
                let c := byte(0, chunk)
                token := 4
                if and(gt(c, 31), lt(c, 127)) { token := sub(c, 28) }
                size := 1
                if gt(remaining, 1) {
                    let bucket := and(add(mul(c, 131), byte(1, chunk)), 1023)
                    let index := add(add(dict, 2048), shl(1, bucket))
                    let end := add(dict, u16(add(index, 2)))
                    for { let q := add(dict, u16(index)) } lt(q, end) { q := add(q, 2) } {
                        let candidate := u16(q)
                        let record := piece(dict, candidate)
                        let n := byte(0, mload(record))
                        let diff := xor(chunk, mload(add(record, 1)))
                        if iszero(or(gt(n, remaining), shr(sub(256, shl(3, n)), diff))) {
                            token := candidate
                            size := n
                            break
                        }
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
            function project(model, x) -> h {
                let end := add(model, 0x12000)
                for { let p := add(model, 0x10000) } lt(p, end) { p := add(p, 32) } {
                    h := or(shl(1, h), lt(distance(x, mload(p)), 129))
                }
            }
            function residual(model, topicId, history, k) -> row {
                let n := add(add(and(k, 3), 1), gt(k, 3))
                let key := or(shl(60, k), and(history, sub(shl(mul(12, n), 1), 1)))
                if lt(k, 4) { key := or(key, shl(48, add(topicId, 1))) }
                let hash := and(mul(key, 0x9e3779b97f4a7c15), 0xffffffffffffffff)
                let index := shr(64, mul(hash, 5888))
                row := mload(add(add(model, 0x12000), shl(5, index)))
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
                for { let i := 0 } lt(i, 0x8000) { i := add(i, 32) } {
                    let d := distance(hidden, mload(add(model, i)))
                    if lt(d, best) { best := d id := shr(5, i) }
                }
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
                let word := piece(dict, id)
                let n := byte(0, mload(word))
                mcopy(dst, add(word, 1), n)
                end := add(dst, n)
            }
            function prefill(model, inputText, start, label, entropy) -> past, state, dict, style {
                let heads := add(model, 0x40000)
                dict := add(heads, u16(heads))
                let opening := u16(add(add(heads, 2), shl(1, label)))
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
                        let row := add(heads, opening)
                        let limit := add(row, mul(3, byte(0, mload(row))))
                        for { let at := add(row, 1) } lt(at, limit) { at := add(at, 3) } {
                            let token := u16(at)
                            if gt(token, id) { break }
                            if eq(token, id) {
                                let vote := byte(2, mload(at))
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
            let start := mload(0x40)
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
                let h := project(model, majority(state, attention, question))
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

/// Separate code limit for neural math. Created by the entry, with no admin.
contract Pulse {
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
            (uint8 topic, uint256 seed, bytes[3] memory slots, uint256 next) = Dialogue.prepare(input, context, Weights.read(links, true));
            if (topic != Cues.UNKNOWN) output = abi.encode(topic, seed, slots, input);
            context = next;
        } else {
            (uint8 topic, uint256 seed, bytes[3] memory slots, bytes memory text) = abi.decode(input, (uint8, uint256, bytes[3], bytes));
            output = bytes(Neural.generate(links, topic, seed, slots, text));
        }
        bytes memory result = abi.encode(output, context, block.number);
        assembly ("memory-safe") { return(add(result, 32), mload(result)) }
    }
}
