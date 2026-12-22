// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Conversation} from "./large/Conversation.sol";
import {catalogue} from "./large/Atlas.sol";
import {Rerank} from "./large/Rerank.sol";
import {discussing} from "./large/OpenTalk.sol";
import {Journal} from "./large/Journal.sol";
import {Profile} from "../../model/contracts/Profile.sol";
import {LiveExperts} from "./large/LiveExperts.sol";
import {Relations, comparing} from "./Relations.sol";
import {Deductions, deducing} from "./Deductions.sol";
import {Experts} from "./Experts.sol";
import {Imagination, read, writing, paired, STORY_EXTRA, INDEX} from "./Imagination.sol";

interface IVoice {
    function chat(string calldata prompt, uint256 context) external view returns (string memory, uint256);
}

/// A sparse language expert and a frozen conversation expert share a caller-owned profile.
/// No storage writes, external services or caller-supplied text continuations.
contract AemaethLanguage is Conversation {
    Journal private immutable journal;
    Rerank private immutable reader;

    function chat(string calldata message, bytes calldata context)
        external view returns (string memory answer, bytes memory next)
    {
        if (context.length > 1024) revert Journal.InvalidMemory();
        return exchange(message, context);
    }

    function exchange(string calldata message, bytes memory context)
        private view returns (string memory answer, bytes memory next)
    {
        if (bytes(message).length > 256) revert PromptTooLong();
        uint256 cue;
        uint256 slot;
        (answer, next, cue, slot) = journal.prepare(bytes(message), context);
        if (bytes(answer).length != 0) return (answer, next);
        (answer, cue) = turn(message, cue);
        return journal.record(bytes(message), context, answer, cue, slot);
    }

    function study(uint256 topic, uint256 part) external view returns (string memory) {
        if (msg.sender != address(journal) || topic >= 1174)
            revert InvalidWeights();
        bytes memory links = catalogue(directory);
        if (topic >= 1024 && part <= 4) return decode(links, 12288 + 5 * (topic - 1024) + part);
        if (topic == 1 && part < 24) return decode(links, 2560 + part);
        if (topic == 0 && part >= 18432 && part < 24109)
            return decode(links, part);
        if (topic < 2 || part > 3) revert InvalidWeights();
        uint256 record = plan(links, PLAN, topic);
        if (record == 0 || (part != 0 && record >> 31 == 0)) return "";
        return decode(links, part == 0 ? topic * 2 : 8192 + 3 * topic + part - 1);
    }

    IVoice public immutable voice;
    address public immutable directory;
    Imagination private immutable imagination;
    Relations private immutable comparisons;
    Deductions private immutable deductions;
    Experts private immutable experts;
    error PromptTooLong();
    error InvalidWeights();

    // Offsets in 32-byte words. Each shard holds 767 aligned words after STOP.
    uint256 private constant FINE = 64;
    uint256 private constant ROWS = FINE + 8192;
    uint256 private constant PRIOR = ROWS + 616960;
    uint256 private constant WORDS = PRIOR + 8192 + 262144;
    uint256 private constant LEXICON = WORDS + 16384;
    uint256 private constant PLAN = LEXICON + 2048;
    uint256 private constant CREATIVE = PLAN + 128;
    uint256 private constant MIX = 0x9e3779b97f4a7c15;
    uint256 private constant MASK = type(uint64).max;

    constructor(IVoice conversation, Deductions logic, Experts semantic, address pages, Journal history, Rerank resolver) {
        if (address(history).code.length == 0 || address(resolver).code.length == 0) revert InvalidWeights();
        journal = history;
        reader = resolver;
        bytes memory links = catalogue(pages);
        if (address(conversation).code.length == 0 || address(logic).code.length == 0 ||
            address(semantic).code.length == 0 || links.length == 0) revert InvalidWeights();
        deductions = logic;
        experts = semantic;
        uint256 cues = uint8(links[1]);
        if (cues == 0 || links.length < 2 + 20 * (cues + 1 + CREATIVE / 767)) revert InvalidWeights();
        directory = pages;
        uint256 extra = read(catalogue(directory), CREATIVE) >> 224;
        uint256 policy = read(catalogue(directory), CREATIVE + extra);
        if (policy < 799 || policy > 65535) revert InvalidWeights();
        uint256 total = CREATIVE + extra + policy;
        uint256 count = cues + (total + 766) / 767;
        if (extra < INDEX + 257 || extra > 65535 || links.length != 2 + 20 * count) revert InvalidWeights();
        for (uint256 i; i < count; ++i) {
            address page;
            assembly ("memory-safe") { page := mload(add(add(links, 22), mul(i, 20))) }
            uint256 size = page.code.length;
            if (i < cues) {
                if (size < 2 || (i + 1 < cues && size != 24576)) revert InvalidWeights();
            } else if (size != 1 + 32 * (i+1 == count ? total - (i-cues)*767 : 767)) revert InvalidWeights();
        }
        voice = conversation;
        imagination = new Imagination(directory, CREATIVE);
        comparisons = new Relations();
    }

    // V1 encodes the last dialogue class plus one in the low byte.
    uint8 private constant IDENTITY = 3;
    uint8 private constant FAMILIAR = 46;
    uint8 private constant VOICE_ABSTAIN = 81;
    uint256 private constant PENDING = 0x2000;
    enum Handoff { None, VoiceFirst, AcceptUnlessAbstained, Resolved }

    function route(bytes memory links, bytes calldata message, uint256 previous)
        private view returns (uint256 winner, uint256 followLimit, Handoff handoff, uint256 greeting, uint256 hint)
    {
        uint256 shortlist;
        uint256 review;
        uint256 ranker = uint160(address(experts)) | (uint256(uint32(Experts.rank.selector)) << 224);
        uint256[] memory keys;
        assembly ("memory-safe") {
            // Fetch the selected bucket only. The index uses offsets from
            // the first STOP; all other page prefixes are skipped.
            function fetch(scores, bucket) -> p, end {
                let start := shr(232, mload(bucket))
                let size := sub(shr(232, mload(add(bucket, 3))), start)
                p := mload(sub(scores, 32))
                end := add(p, size)
                if size {
                    let addr := add(mload(sub(scores, 64)), mul(div(sub(start, 1), 24575), 20))
                    let offset := add(1, mod(sub(start, 1), 24575))
                    let left := sub(24576, offset)
                    extcodecopy(mload(addr), p, offset, size)
                    if lt(left, size) {
                        extcodecopy(mload(add(addr, 20)), add(p, left), 1, sub(size, left))
                    }
                }
            }
            function posting(scores, index, key) -> first, last, base {
                let p, end := fetch(scores, add(index, mul(shr(20, key), 3)))
                for {} lt(p, end) {} {
                    let record := mload(p)
                    p := add(p, 5)
                    let next := add(p, shl(1, and(byte(3, record), 127)))
                    // The bucket fixes the top 12 key bits. The high bit
                    // of the tag selects the starting offset for the gaps.
                    if iszero(and(xor(shr(232, record), key), 0xfffff)) {
                        first := p
                        last := next
                        base := mul(255, shr(255, record))
                        leave
                    }
                    p := next
                }
            }
            // After the 4,097 three-byte bucket offsets, a bitmap marks
            // lessons which require the creative decoder's request gate.
            function literary(index, topic) -> yes {
                let bits := byte(0, mload(add(add(index, 12291), shr(3, topic))))
                yes := and(shr(and(topic, 7), bits), 1)
            }
            // Three lanes: score, recognized words and supporting words
            // (explicit intent for scoped facts). Count only eligible open
            // topics toward the peak; commands and civic votes can be much
            // stronger, but aren't candidates for an ordinary question.
            function vote(scores, index, key, single) -> peak {
                let p, end, base := posting(scores, index, key)
                if iszero(p) { leave }
                // Add the signed voice log odds without carrying the three
                // low bits (snapshot, scope, greeting).
                let gate := signextend(0, byte(0, mload(sub(p, 1))))
                mstore(scores, add(or(mload(scores), and(gate, 7)), and(gate, not(7))))
                // An opening greeting is a discourse cue, not a subject.
                // Keep its voice odds but not its votes for e.g. translation.
                let heading := eq(single, 3)
                if gt(single, 1) {
                    if and(gate, 4) { peak := 128 leave }
                    single := 1
                }
                let ptr := add(scores, shl(5, base))
                let open := add(scores, shl(5, shr(240, mload(sub(index, 4)))))
                let common := and(byte(0, mload(sub(p, 2))), 128)
                let requestType := and(shr(253, mload(sub(p, 5))), 3)
                for {} lt(p, end) { p := add(p, 2) } {
                    let item := shr(240, mload(p))
                    let delta := shr(8, item)
                    if iszero(delta) { ptr := add(ptr, 8160) continue }
                    ptr := add(ptr, shl(5, delta))
                    let weight := and(item, 127)
                    if and(iszero(iszero(and(common, item))), iszero(lt(ptr, open))) {
                        if heading { weight := 127 }
                        item := and(item, 127)
                    }
                    if and(gt(weight, peak), iszero(lt(ptr, open))) { peak := weight }
                    let score := add(weight, shl(24, single))
                    mstore(ptr, add(mload(ptr), add(score, shl(33, and(item, 128)))))
                }
                // Function words still vote for a relation, but a weak
                // association such as an article isn't a competing subject.
                if and(iszero(iszero(common)), lt(peak, 32)) { peak := 0 }
                peak := or(shl(8, requestType), or(peak, common))
            }
            // Revisit only the two most informative words on an uncertain match.
            // A topic needs at least a quarter of each word's peak evidence;
            // matching a relation alone cannot substitute another subject.
            function support(scores, index, term, a, b) -> mask {
                let p, end, topic := posting(scores, index, and(shr(16, term), 0xffffffff))
                for {} lt(p, end) { p := add(p, 2) } {
                    let item := shr(240, mload(p))
                    let delta := shr(8, item)
                    if iszero(delta) { topic := add(topic, 255) continue }
                    topic := add(topic, delta)
                    if lt(shl(2, and(item, 127)), shr(48, term)) { continue }
                    if eq(topic, a) { mask := or(mask, 1) }
                    if eq(topic, b) { mask := or(mask, 2) }
                }
            }
            // Search the preceding lesson's sorted 8-byte transition records.
            // The upper lane can select a continuation only for full coverage.
            // Otherwise it can support an already plausible history topic.
            function transition(scores, key) -> kind {
                let lo := mload(sub(scores, 96))
                let hi := mload(sub(scores, 128))
                for {} lt(lo, hi) {} {
                    let mid := add(lo, and(shr(1, sub(hi, lo)), not(7)))
                    let item := mload(mid)
                    let h := shr(224, item)
                    if eq(h, key) {
                        let slot := add(scores, shl(5, and(shr(208, item), 65535)))
                        mstore(slot, add(mload(slot), shl(64, byte(6, item))))
                        kind := add(1, byte(7, item))
                        break
                    }
                    if lt(h, key) { lo := add(mid, 8) continue }
                    hi := mid
                }
            }
            function attend(scores, h) {
                let kind := transition(scores, h)
                if eq(kind, 1) { leave }
                let last := mload(sub(scores, 160))
                let flags := mload(sub(scores, 192))
                // A bare new subject can inherit a relation ("And Bitcoin?").
                // A complete new question, personal turn or live tool may not.
                if or(or(eq(kind, 4), shr(32, last)), and(eq(kind, 3), iszero(eq(flags, 1)))) {
                    mstore(sub(scores, 128), 0)
                    leave
                }
                if iszero(kind) {
                    mstore(sub(scores, 192), and(flags, 2))
                    mstore(sub(scores, 160), 0)
                    leave
                }
                if last { pop(transition(scores, and(xor(mul(last, 16777619), h), 0xffffffff))) }
                mstore(sub(scores, 160), or(h, shl(32, eq(kind, 3))))
                mstore(sub(scores, 192), or(flags, 2))
            }
            // The prefix lists topics observed after this one. A prior can't
            // introduce an answer without independent lexical evidence.
            function reinforce(scores, chapter) {
                let end := mload(sub(scores, 96))
                for { let p := mload(sub(scores, 224)) } lt(p, end) { p := add(p, 2) } {
                    let slot := add(scores, shl(5, shr(240, mload(p))))
                    let v := mload(slot)
                    if lt(and(v, 0xffffff), 36) { continue }
                    let extra := shr(67, v)
                    if gt(extra, 20) { extra := 20 }
                    if chapter { extra := shr(64, v) if gt(extra, 80) { extra := 80 } }
                    mstore(slot, add(v, add(20, extra)))
                }
            }
            // Retain four proposals in descending order. An item uses the
            // low 16 bits for the topic and the high 16 for the score.
            function nominate(panel, id, n) -> result {
                result := panel
                if iszero(gt(n, shr(112, panel))) { leave }
                let pos := 0
                for {} iszero(gt(n, and(shr(add(pos, 16), panel), 65535))) { pos := add(pos, 32) } {}
                let keep := sub(shl(pos, 1), 1)
                let tail := or(or(id, shl(16, n)), shl(32, shr(pos, panel)))
                result := and(or(and(panel, keep), shl(pos, tail)), sub(shl(128, 1), 1))
            }
            // The score table must survive the call for the subsequent
            // scope checks. Reuse fetch's scratch area for the ABI payload.
            function rerank(scores, terms, words, target, panel) -> result {
                let ptr := mload(sub(scores, 32))
                mstore(ptr, target)
                mstore(add(ptr, 4), 64)
                mstore(add(ptr, 36), panel)
                mstore(add(ptr, 68), words)
                mcopy(add(ptr, 100), add(terms, 32), shl(5, words))
                if iszero(staticcall(gas(), target, ptr, add(100, shl(5, words)), ptr, 32)) {
                    returndatacopy(ptr, 0, returndatasize())
                    revert(ptr, returndatasize())
                }
                if iszero(eq(returndatasize(), 32)) { revert(0, 0) }
                result := mload(ptr)
            }
            function continuation(scores, count) -> topic {
                let best := 0
                let second := 0
                for { let i := 2 } lt(i, count) { i := add(i, 1) } {
                    let v := shr(64, mload(add(scores, shl(5, i))))
                    if gt(v, best) { second := best best := v topic := i continue }
                    if gt(v, second) { second := v }
                }
                if or(lt(best, 72), lt(sub(best, second), 24)) { topic := 0 }
            }
            // Retain only the short prompt's word hashes, never the full
            // score matrix. All other storage here is temporary scratch.
            keys := mload(0x40)
            let data := add(keys, 608)
            mstore(0x40, data)
            // STOP, six-byte header, bucket offsets and 128-byte writing mask.
            extcodecopy(mload(add(links, 22)), data, 0, 12426)
            let count := shr(240, mload(add(data, 1)))
            let guarded := shr(240, mload(add(data, 3)))
            followLimit := shr(240, mload(add(data, 5)))
            let index := add(data, 7)
            let scores := add(data, 12672)
            mstore(sub(scores, 64), add(links, 22))
            mstore(sub(scores, 32), add(scores, shl(5, count)))
            calldatacopy(scores, calldatasize(), shl(5, count))
            mstore(sub(scores, 128), 0)
            if and(gt(previous, 1), lt(previous, count)) {
                // The second offset table follows the writing mask.
                extcodecopy(mload(add(links, 22)), 0, add(12426, mul(previous, 3)), 6)
                let first, last := fetch(scores, 0)
                if lt(first, last) {
                    let edges := add(first, 2)
                    mstore(sub(scores, 96), add(edges, shl(1, shr(240, mload(first)))))
                    mstore(sub(scores, 128), last)
                    mstore(sub(scores, 160), 0)
                    mstore(sub(scores, 192), 1) // bit 0: fully covered, bit 1: content seen
                    mstore(sub(scores, 224), edges)
                    mstore(sub(scores, 32), add(last, 32))
                }
            }
            let window := 0
            let words := 0
            let clues := 0
            let unknown := 0
            let named := 0
            let strongest := 0
            let other := 0
            let end := add(message.offset, message.length)
            for {} gt(end, message.offset) { end := sub(end, 1) } {
                let c := byte(0, calldataload(sub(end, 1)))
                if or(lt(sub(or(c, 32), 97), 26), lt(sub(c, 48), 10)) { break }
            }
            for { let p := message.offset } lt(p, end) {} {
                let h := 2166136261
                let start := p
                for {} lt(p, end) { p := add(p, 1) } {
                    let c := byte(0, calldataload(p))
                    if lt(sub(c, 65), 26) { c := add(c, 32) }
                    if iszero(or(lt(sub(c, 97), 26), lt(sub(c, 48), 10))) { break }
                    h := and(mul(xor(h, c), 16777619), 0xffffffff)
                }
                if gt(p, start) {
                    words := add(words, 1)
                    if lt(words, 19) { mstore(add(keys, shl(5, words)), h) }
                    if mload(sub(scores, 128)) { attend(scores, h) }
                    let single := add(1, eq(words, 1))
                    if and(eq(words, 1), eq(end, p)) { single := 3 }
                    let signal := vote(scores, index, h, single)
                    let size := sub(p, start)
                    // The verifier, not the question ranker, decides which
                    // words after a numeric request are grammatical filler.
                    if review {
                        if and(lt(words, 19), gt(size, 2)) {
                            review := or(review, shl(add(103, words), 1))
                        }
                    }
                    // Short recognized terms (AI, pi) can cast support votes;
                    // don't count arbitrary one-letter fragments as subjects.
                    if and(lt(signal, 128), or(gt(size, 2), gt(signal, 0))) { clues := add(clues, 1) }
                    // Keep the key for the second pass and a bounded span
                    // for a clarification if neither expert can answer.
                    let span := or(shl(8, sub(start, message.offset)), and(size, 255))
                    let peak := or(shl(48, and(signal, 127)), or(shl(16, h), span))
                    if gt(size, 2) {
                        if iszero(signal) { unknown := 1 }
                        if and(gt(words, 1), lt(sub(byte(0, calldataload(start)), 65), 26)) {
                            if gt(peak, named) { named := peak }
                        }
                    }
                    if eq(words, 1) {
                        if and(mload(scores), 4) { greeting := sub(p, message.offset) }
                    }
                    if gt(peak, strongest) { other := strongest strongest := peak peak := 0 }
                    if gt(peak, other) { other := peak }
                    if window {
                        let pair := and(xor(mul(window, 16777619), h), 0xffffffff)
                        let need := shr(8, vote(scores, index, pair, 0))
                        if and(iszero(review), gt(need, 0)) {
                            review := shl(48, or(shl(8, need), words))
                        }
                    }
                    // Bind the current word to each of the last five words.
                    for { let w := window } w { w := shr(32, w) } {
                        let a := and(w, 0xffffffff)
                        if eq(a, h) { continue }
                        let b := h
                        if gt(a, b) { a := h b := and(w, 0xffffffff) }
                        pop(vote(scores, index, and(xor(mul(a, 0x85ebca6b), b), 0xffffffff), 0))
                    }
                    window := and(or(shl(32, window), h), sub(shl(160, 1), 1))
                }
                p := add(p, 1)
            }
            let panel := 0
            let bounded := and(mload(scores), 1)
            if mload(sub(scores, 128)) {
                if and(mload(sub(scores, 192)), 2) { reinforce(scores, and(iszero(lt(previous, 394)), lt(previous, 826))) }
            }
            for { let i := 1 } lt(i, count) { i := add(i, 1) } {
                let v := mload(add(scores, shl(5, i)))
                if xor(bounded, and(gt(i, 1), lt(i, guarded))) { continue }
                if bounded {
                    if or(iszero(and(shr(40, v), 65535)), iszero(eq(and(shr(24, v), 65535), words))) { continue }
                }
                let n := and(v, 0xffffff)
                if iszero(bounded) { n := add(n, shl(2, and(shr(40, v), 65535))) }
                if n { panel := nominate(panel, i, n) }
            }
            // Challenge before the confidence gate: a proposal still in
            // third place can explain more of the request than either lead.
            // A scoped fact or a linked turn owns its own evidence scale.
            if iszero(or(bounded, mload(sub(scores, 128)))) {
                if and(lt(sub(words, 2), 17), gt(and(shr(48, panel), 65535), 17)) {
                    let lead := sub(and(shr(16, panel), 65535), and(shr(48, panel), 65535))
                    if lt(lead, 65) {
                        let group := panel
                        for { let pos := 0 } lt(pos, 128) { pos := add(pos, 32) } {
                            if eq(and(shr(pos, panel), 65535), 1) { group := 0 break }
                        }
                        if group { panel := rerank(scores, keys, words, ranker, group) }
                    }
                }
            }
            winner := and(panel, 65535)
            let best := and(shr(16, panel), 65535)
            let rival := and(shr(32, panel), 65535)
            let second := and(shr(48, panel), 65535)
            if and(bounded, iszero(and(mload(scores), 2))) { winner := 0 }
            // Require both support and separation from the next best lesson.
            // Snapshot evidence is on a different scale than the projections.
            let gap := sub(best, second)
            let first := winner
            let peaks := add(shr(48, strongest), shr(48, other))
            let hits := and(shr(40, mload(add(scores, shl(5, first)))), 65535)
            // Keep snapshot and follow-up gates on their original scales.
            let partial := 0
            if or(bounded, eq(first, 1)) {
                if or(lt(best, add(34, mul(bounded, 24))), lt(gap, add(5, mul(bounded, 7)))) { winner := 0 }
            }
            if and(iszero(bounded), iszero(eq(first, 1))) {
                // A clear relation between frequent words can stand on
                // its own, but cannot explain away two competing subjects.
                if and(gt(clues, 0), iszero(hits)) {
                    partial := or(gt(clues, 1), or(lt(best, peaks), lt(gap, 15)))
                }
                // Repeating an article or auxiliary many times can build
                // a large logit without identifying a subject at all.
                if iszero(peaks) { partial := 1 }
                let short := lt(words, 8)
                if and(short, and(gt(clues, 1), lt(hits, 2))) { partial := 1 }
                let grounded := gt(mul(2, hits), clues)
                let corroborated := and(grounded, gt(hits, 1))
                // Several independent clues can outweigh a rival's single
                // word. Still require separation and an absolute score.
                let enough := iszero(lt(add(best, gap), peaks))
                if and(corroborated, iszero(lt(mul(3, best), mul(2, peaks)))) { enough := 1 }
                // The independent request classifier can rescue an indirect
                // description. Never waive a missing name, an unknown word,
                // the minimum margin, or the separate country/date gate.
                let voiceOdds := sar(3, mload(scores))
                let request := and(slt(voiceOdds, sub(0, 6)), and(gt(words, 3), gt(best, 53)))
                if and(and(iszero(short), corroborated), and(slt(voiceOdds, 5), gt(gap, 31))) {
                    request := 1
                }
                if or(or(unknown, greeting), iszero(peaks)) { request := 0 }
                if lt(mul(4, add(best, gap)), mul(3, peaks)) { request := 0 }
                if shr(48, named) {
                    if or(lt(hits, clues), and(short, lt(best, peaks))) {
                        if iszero(support(scores, index, named, first, 0)) {
                            request := 0
                            if short { partial := 1 }
                        }
                    }
                }
                if lt(hits, clues) {
                    if and(iszero(hits), short) { request := 0 }
                    // A strong property match cannot explain a different
                    // entity. Long descriptions can supply other evidence.
                    let close := lt(shl(sub(2, short), gap), peaks)
                    if or(lt(best, peaks), and(short, close)) {
                        let conflict := 0
                        if gt(shr(48, strongest), 54) {
                            conflict := iszero(support(scores, index, strongest, first, 0))
                        }
                        if gt(shr(48, other), 54) {
                            if iszero(support(scores, index, other, first, 0)) { conflict := 1 }
                        }
                        if conflict {
                            partial := 1
                            if close { request := 0 }
                        }
                    }
                }
                if and(iszero(grounded), gt(clues, 2)) { request := 0 }
                if request { partial := 0 enough := 1 }
                // Knowing that this is a question is not evidence of its
                // subject. With at most half the clues explained, require
                // the winner to cover the competing terms on its own.
                if and(gt(clues, 0), iszero(grounded)) {
                    if or(lt(add(best, gap), peaks), and(iszero(hits), lt(mul(3, gap), peaks))) {
                        partial := 1
                    }
                }
                if and(short, gt(clues, 0)) {
                    if and(or(lt(hits, clues), lt(add(best, gap), peaks)), lt(shl(3, gap), peaks)) { partial := 1 }
                }
                // Keep competing fiction as evidence of ambiguity, but
                // never offer it as a fact or a confirmable suggestion.
                if and(eq(hits, 1), and(gt(clues, 1), gt(shr(48, other), 31))) {
                    let prior := shr(64, mload(add(scores, shl(5, first))))
                    if iszero(or(gt(best, 127), prior)) {
                        if iszero(and(support(scores, index, strongest, first, 0),
                                      support(scores, index, other, first, 0))) { partial := 1 }
                    }
                }
                if literary(index, first) { partial := 1 }
                if or(partial, or(iszero(enough), or(lt(best, 42), lt(gap, 2)))) { winner := 0 }
                // A named location after a greeting is often a check-in.
                if greeting {
                    if or(lt(words, 4), sgt(voiceOdds, 0)) { winner := 0 }
                }
                let social := sgt(voiceOdds, 0)
                let weak := or(and(lt(hits, clues), or(social, lt(best, peaks))), and(iszero(grounded), gt(clues, 2)))
                if and(iszero(request), or(or(lt(best, 69), weak), social)) {
                    handoff := 1
                    if and(iszero(weak), and(gt(best, 127), gt(gap, 31))) { handoff := 2 }
                    if and(social, and(lt(best, 128), lt(gap, 24))) { winner := 0 }
                }
            }
            switch winner
            case 1 { followLimit := count }
            default {
                if and(gt(mload(sub(scores, 128)), 0), eq(mload(sub(scores, 192)), 3)) {
                    let subject := continuation(scores, count)
                    if subject { winner := subject handoff := 3 }
                }
            }
            if or(bounded, eq(handoff, 3)) { review := 0 }
            if review {
                review := or(review, shl(64, and(shr(16, named), 0xffffffff)))
                mstore(keys, words)
                // Don't approve a quantity from a truncated question.
                if gt(words, 18) { winner := 0 mstore(keys, 0) }
            }
            // Never bypass a scoped fact, a voice cue or a prior decision.
            if iszero(winner) {
                hint := bounded
                if iszero(bounded) {
                    let distinct := iszero(eq(shr(16, strongest), shr(16, other)))
                    if gt(shr(48, strongest), 20) { hint := shl(16, and(strongest, 65535)) }
                    if and(distinct, gt(shr(48, other), 20)) {
                        hint := or(hint, shl(32, and(other, 65535)))
                    }
                    // Name a tentative lesson only when grounded in the
                    // user's subject, not just an isolated common word.
                    if and(iszero(partial), and(and(gt(first, 1), gt(best, 41)), gt(mul(2, hits), clues))) {
                        hint := first
                    }
                    let eligible := iszero(or(partial, or(greeting, sgt(sar(3, mload(scores)), 5))))
                    if and(eligible, and(lt(sub(words, 2), 17), and(gt(first, 1), gt(rival, 1)))) {
                        let enough := and(gt(best, 31), gt(second, 17))
                        if and(and(enough, distinct), iszero(lt(mul(5, add(best, gap)), mul(3, peaks)))) {
                            let mask := and(support(scores, index, strongest, first, rival),
                                            support(scores, index, other, first, rival))
                            if literary(index, rival) { mask := and(mask, 1) }
                            if mask {
                                mstore(keys, words)
                                shortlist := or(or(first, shl(16, rival)), shl(32, gap))
                                shortlist := or(shortlist, shl(64, mask))
                            }
                        }
                    }
                }
            }
        }
        if (shortlist != 0) {
            uint256 choice = experts.choose(keys, uint64(shortlist));
            uint256 allowed = choice == uint16(shortlist) ? 1 : 2;
            if ((shortlist >> 64) & allowed != 0) {
                winner = choice;
                handoff = Handoff.VoiceFirst;
            }
        }
        // The second reader can only replace eligible lessons;
        // preserve scoped abstentions, linked turns and numerical evidence checks.
        if (review == 0 && greeting == 0 && handoff != Handoff.Resolved) {
            uint256 alternative = reader.pick(message, winner, previous);
            if (alternative != 0 && (winner != 0 || hint != 1)) return (alternative, followLimit, Handoff.Resolved, 0, 0);
        }
        if (review != 0) {
            if (winner > 1 && !experts.accepts(keys, review | winner)) winner = 0;
            if (winner == 0) hint = uint256(uint8(review >> 56)) << 48;
        }
    }

    // Exact variable-order suffix guards: a bucket collision can only trigger
    // backoff. The unigram rows have their own space and cannot be evicted.
    function distribution(bytes memory links, uint256 history) private view returns (uint256) {
        for (uint256 bits = 56; bits > 0; bits -= 14) {
            if (bits == 56 && ((history >> 42) & 16383) < 2) continue;
            uint256 key = (1 << bits) | (history & ((1 << bits) - 1));
            uint256 row = bits == 14 ? (key & 16383) >> 1 : 8192 + ((key * MIX & MASK) >> 46);
            uint256 pair = read(links, PRIOR + row);
            key = uint56(key);
            if (pair >> 200 == key) return pair >> 128;
            if (uint128(pair) >> 72 == key) return uint128(pair);
        }
        return read(links, PRIOR) >> 128;
    }

    function code(bytes memory links, uint256 id) private view returns (uint256) {
        uint256 group = id & 127;
        uint256 hi = read(links, group >> 1);
        if (group & 1 == 0) hi >>= 128;
        uint256 lo = read(links, FINE + group * 64 + (id >> 8));
        if (id & 128 == 0) lo >>= 128;
        return (hi << 128) | uint128(lo);
    }

    function residual(bytes memory links, uint256 label, uint256 history, uint256 state, uint256 k)
        private view returns (uint256)
    {
        uint256 x;
        if (k < 4) x = history & ((1 << (14 * (k+1))) - 1);
        else if (k == 4) x = (history & 16383) | ((state >> 32) << 14);
        else x = state;
        x ^= (label * 0xd6e8feb86659fd93 + k * 0xa0761d6478bd642f) & MASK;
        x = ((x ^ (x >> 30)) * 0xbf58476d1ce4e5b9) & MASK;
        x = ((x ^ (x >> 27)) * 0x94d049bb133111eb) & MASK;
        return read(links, ROWS + (((x ^ (x >> 31)) * 616960) >> 64));
    }

    function majority(uint256 a, uint256 b, uint256 c) private pure returns (uint256) {
        return (a & b) | ((a ^ b) & c);
    }

    function hidden(bytes memory links, uint256 label, uint256 history, uint256 state) private view returns (uint256) {
        uint256 a = code(links, (distribution(links, history) >> 56) & 65535);
        uint256 b = residual(links, label, history, state, 0);
        uint256 c = residual(links, label, history, state, 1);
        uint256 d = residual(links, label, history, state, 2);
        uint256 e = residual(links, label, history, state, 3);
        uint256 f = residual(links, label, history, state, 4);
        uint256 g = residual(links, label, history, state, 5);
        // Sign of seven inputs, computed independently for all 256 channels.
        return majority(majority(a,b,c), majority(d,e,f), majority(a^b^c, d^e^f, g));
    }

    // Two 128-bit dot products per load. Both the group matrix and every
    // fine matrix fit in one or two shards. Preserve token order on ties.
    function closest(bytes memory links, uint256 row, uint256 count, uint256 target) private view returns (uint256 id) {
        assembly ("memory-safe") {
            function distances(x) -> hi, lo {
                x := sub(x, and(shr(1, x), div(not(0), 3)))
                x := add(and(x, div(not(0), 5)), and(shr(2, x), div(not(0), 5)))
                x := and(add(x, shr(4, x)), div(not(0), 17))
                // Byte 16 counts the low half. Byte 0 counts both halves
                // modulo 256, including the all-ones case (128 + 128).
                let sums := mul(x, div(not(0), 255))
                lo := byte(16, sums)
                hi := and(sub(byte(0, sums), lo), 255)
            }
            let start := mload(0x40)
            let page := add(byte(1, mload(add(links, 32))), div(row, 767))
            let p := add(add(links, 22), mul(page, 20))
            let offset := shl(5, mod(row, 767))
            let size := shl(4, count)
            let left := sub(24544, offset)
            extcodecopy(mload(p), start, add(offset, 1), size)
            if lt(left, size) { extcodecopy(mload(add(p, 20)), add(start, left), 1, sub(size, left)) }
            // Both output heads have an even number of 128-bit rows.
            let pair := or(shl(128, target), and(target, sub(shl(128, 1), 1)))
            let best := 129
            for { let i := 0 } lt(i, count) { i := add(i, 2) } {
                let a, b := distances(xor(pair, mload(add(start, shl(4, i)))))
                if lt(a, best) { id := i best := a }
                if lt(b, best) { id := add(i, 1) best := b }
            }
        }
    }

    function decode(bytes memory links, uint256 label) internal view override returns (string memory) {
        bytes memory output = new bytes(80 * 32 + 32);
        uint256 n;
        uint256 history;
        uint256 state;
        for (uint256 i; i < 80; ++i) {
            uint256 z = hidden(links, label, history, state);
            uint256 group = closest(links, 0, 128, z >> 128);
            uint256 id = group + 128 * closest(links, FINE + group * 64, 128, uint128(z));
            if (id == 0) break;
            uint256 word = read(links, WORDS + id);
            assembly ("memory-safe") { mstore(add(add(output, 32), n), shl(8, word)) }
            n += word >> 248;
            history = ((history << 14) | id) & MASK;
            state = ((state ^ id) * MIX) & MASK;
        }
        // Training prepends a synthetic word boundary, never part of the reply.
        assembly ("memory-safe") {
            if n { output := add(output, 1) n := sub(n, 1) }
            mstore(output, n)
        }
        return string(output);
    }

    // Keep the name slot and dialogue cue compatible with the deployed voice.
    // The introductory words come from the same trained decoder as the lessons.
    function introduce(bytes memory links, bytes memory name) private view returns (string memory) {
        string memory intro = name.length == 0 ? decode(links, 0) :
            string.concat(decode(links, 1), ' ', string(name), '.');
        return string.concat(intro, ' I speak as its oracle. ', LiveExperts(address(experts)).identity(),
            name.length == 0 ? ' What should I call you?' : '');
    }

    // Empty text is a private handoff between experts. Only visible text or
    // a clarification may leave chat(), including through the prompt() ABI.
    function turn(string calldata message, uint256 context) private view returns (string memory answer, uint256 next) {
        uint256 hint;
        (answer, next, hint) = respond(message, context);
        if (!spoken(answer)) {
            return journal.clarify(experts, bytes(message), hint, next);
        }
    }

    function spoken(string memory answer) private pure returns (bool) {
        bytes memory text = bytes(answer);
        for (uint256 i; i < text.length; ++i) {
            if (uint8(text[i]) > 32) return true;
        }
        return false;
    }

    function respond(string calldata message, uint256 context)
        private view returns (string memory answer, uint256 next, uint256 suggestion)
    {
        uint256 original = context;
        if (paired(context)) context &= ~STORY_EXTRA;
        // The active solver gets first refusal and releases its borrowed
        // profile bits before another expert sees a change of subject.
        bool rules = deducing(context);
        bool held = rules || comparing(context);
        for (uint256 i; i < 2; ++i) {
            if (rules) {
                if (deducing(context) || bytes(message).length >= 6)
                    (answer, context) = deductions.solve(bytes(message), context);
            } else if (comparing(context) || bytes(message).length >= 17) {
                (answer, context) = comparisons.solve(bytes(message), context);
            }
            if (bytes(answer).length != 0) return (answer, context, 0);
            rules = !rules;
        }
        if (held) original = context;
        LiveExperts.Subject subject;
        (answer, subject) = LiveExperts(address(experts)).observe(bytes(message));
        if (subject == LiveExperts.Subject.ClockSource) {
            next = Profile.encode(Profile.decode(context)) | lesson(834);
            return (decode(catalogue(directory), 1668), next, 0);
        }
        if (bytes(answer).length != 0) {
            next = Profile.encode(Profile.decode(context));
            if (subject == LiveExperts.Subject.Network) next |= lesson(363);
            if (subject == LiveExperts.Subject.Price) next |= lesson(367);
            if (subject == LiveExperts.Subject.Block) next |= lesson(965);
            if (subject == LiveExperts.Subject.Clock) next |= lesson(834);
            if (subject == LiveExperts.Subject.Fee) next |= lesson(973);
            if (subject == LiveExperts.Subject.Balance) next |= lesson(835);
            if (subject == LiveExperts.Subject.Address) next |= lesson(836);
            return (answer, next, 0);
        }

        // A comparison binds two subjects instead of picking a single
        // winner. Solvers and live observations always have first refusal.
        uint256 tag;
        (answer, tag) = journal.select(bytes(message), context);
        if (tag != 0) return (answer, Profile.encode(Profile.decode(context)) | tag, 0);
        uint256 thread = context;
        if (context & 0x2080 == 0x2080) {
            context = Profile.encode(Profile.decode(context));
            original = context;
        }

        // A creative turn owns the same temporary fields as a history cue.
        // Consume them before any handoff, including a switch to a fact.
        uint256 cue;
        uint256 example;
        (answer, cue, example) = imagination.compose(bytes(message), original);
        if (writing(cue)) {
            if (example != 0) answer = decode(catalogue(directory), example * 2);
            return (answer, Profile.encode(Profile.decode(context)) | cue, 0);
        }
        (uint256 skip, uint256 end, uint256 mode) = journal.frame(bytes(message));
        // Explicit writing, identity, profile declarations and named lesson
        // requests own their turns. An active discussion gets first choice
        // of generic follow-ups such as "why?" or "what about you?".
        bool talking = discussing(thread);
        if (mode == 0 && talking && (cue == 0 || cue >= ACK && cue != 4095)) {
            (answer, tag) = journal.talk(bytes(message), thread, false);
            if (tag != 0) return (answer, context | tag, 0);
        }
        bytes calldata subjectText = bytes(message)[skip:end];
        bool named = mode == MORE || mode == EXAMPLE;
        if (named && (cue == MORE || cue == EXAMPLE)) cue = 0;
        if (cue == 4095) {
            if (activeLesson(context)) context = Profile.encode(Profile.decode(context));
            (answer, next) = voice.chat(message, context);
            return (answer, next, 0);
        }
        if (cue >= SOCIAL) return converse(catalogue(directory), cue, context);
        if (cue >= ACK) {
            // A pending guess isn't a fact. Without a topic, invite the
            // caller to choose one rather than guessing what "it" means.
            if (activeLesson(context)) {
                if (context & 0x1f1f >= 2) return resume(catalogue(directory), PLAN, cue, context);
                if (cue < RECAP) return (decode(catalogue(directory), cue), context, 0);
            }
            if (cue >= RECAP) {
                next = Profile.encode(Profile.decode(context)) | lesson(844);
                return (decode(catalogue(directory), 1688), next, 0);
            }
            cue = 0;
        }
        if (cue != 0) {
            Profile.Facts memory facts = Profile.decode(context);
            next = Profile.encode(facts);
            if (cue != 1) return (decode(catalogue(directory), cue), next, 0);
            return (introduce(catalogue(directory), facts.name), next | (facts.name.length == 0 ? IDENTITY : FAMILIAR), 0);
        }
        if (writing(context)) context = Profile.encode(Profile.decode(context));

        bytes memory links = catalogue(directory);
        // 96..127 identify a lesson. A suggestion (bit 13) is not history:
        // confirm it once or discard it. Bit 14 marks a consumed detail.
        bool ours = uint8(context) >= 96;
        uint256 previous = ours ? ((context >> 8) & 31) * 32 + (context & 31) : 0;
        if (ours && context & PENDING != 0) {
            if (previous > 1) {
                uint256 decision = experts.confirm(bytes(message), previous);
                if (decision != 0) {
                    uint256 profile = Profile.encode(Profile.decode(context));
                    if (decision == 1) return ("What did you have in mind instead?", profile, 0);
                    return (decode(links, decision * 2), profile | lesson(decision), 0);
                }
            }
            previous = 0;
        }
        (uint256 topic, uint256 limit, Handoff handoff, uint256 greeting, uint256 hint) =
            route(links, subjectText, named ? 0 : previous);
        if (mode == 0 && !talking && cue == 0 && (handoff != Handoff.Resolved || previous == 0)) {
            (answer, tag) = journal.talk(bytes(message), thread, topic > 1);
            if (tag != 0) return (answer, Profile.encode(Profile.decode(context)) | tag, 0);
        }
        if (named && topic > 1 && topic == previous) return resume(links, PLAN, mode, context);
        // Clarifications quote spans in the original, untrimmed prompt.
        if (uint16(hint >> 16) != 0) hint += skip << 24;
        if (uint16(hint >> 32) != 0) hint += skip << 40;
        if (topic == 1 && previous >= 2 && previous < limit && context & 0x4000 != 0)
            return resume(links, PLAN, NEXT, context);
        bool follow = topic == 1;
        if (follow) topic = previous >= 2 && previous < limit && context & 0x4000 == 0 ? previous : 0;
        if (ours) context &= (type(uint256).max >> 3) & ~uint256(65535);
        // Overlapping chain topics only fill gaps in V1. This preserves the
        // live price tool, the personal profile and social uses of ETH words.
        bool recall = topic == 839 && !follow;
        bool learned = topic >= 358 && topic < 394 && !follow;
        if (handoff != Handoff.Resolved &&
            (recall || topic == 0 || topic >= limit || handoff != Handoff.None)) {
            // The voice can use over 11.6M gas. A direct call from the
            // entry needs one EIP-150 reserve, not a journal round trip.
            if (learned || gasleft() < 12_000_000) (answer, next) = journal.workshop(message, context);
            else (answer, next) = voice.chat(message, context);
            if (uint8(next) == 83) {
                uint256 info = read(links, PLAN) >> 192;
                answer = LiveExperts(address(experts)).size(uint32(info >> 32), uint16(info >> 16), uint16(info));
                return (answer, Profile.encode(Profile.decode(next)) | lesson(360), 0);
            }
            // V1 also recognizes indirect introductions and personal phrasing.
            if (uint8(next) == IDENTITY || uint8(next) == FAMILIAR)
                return (introduce(links, Profile.decode(next).name), next, 0);
            if (topic == 0) {
                if (greeting != 0 && greeting < bytes(message).length && !spoken(answer))
                    (answer, next) = voice.chat(string(bytes(message)[:greeting]), context);
                return (answer, next, hint);
            }
            // Only a strong, well-grounded lesson may override an explicit abstention.
            if (spoken(answer)) {
                bool preferVoice = topic >= limit || handoff != Handoff.AcceptUnlessAbstained ||
                    uint8(next) != VOICE_ABSTAIN;
                // V1's generic listening response cannot answer a named lesson.
                if (next == 0 || (!learned && preferVoice && !(named && uint8(next) == 32)))
                    return (answer, next, 0);
            }
        } else Profile.decode(context);
        next = (context & ~uint256(65535)) & (type(uint256).max >> 3);
        if (mode == EXAMPLE) return resume(links, PLAN, mode, next | lesson(topic));
        return discuss(links, PLAN, topic, next, follow, mode == DEPTH);
    }

    function lesson(uint256 topic) internal pure override returns (uint256) {
        return ((topic >> 5) << 8) | 96 | (topic & 31);
    }

    function prompt(string calldata message) external view returns (string memory answer) {
        (answer,) = exchange(message, "");
    }

    function piece(bytes memory links, bytes memory input, uint256 start, uint256 end) private view returns (uint256) {
        uint256 length = end - start;
        if (length > 31) return 1;
        uint256 h = 2166136261;
        for (uint256 i = start; i < end; ++i) h = ((h ^ uint8(input[i])) * 16777619) & 32767;
        uint256 word;
        assembly ("memory-safe") {
            word := or(shl(248, length), shr(8, and(mload(add(add(input, 32), start)), shl(sub(256, shl(3, length)), not(0)))))
        }
        for (;;) {
            uint256 token = uint16(read(links, LEXICON + (h >> 4)) >> (16 * (15 - (h & 15))));
            if (token == 0) return 1;
            if (read(links, WORDS + token) == word) return token;
            h = (h + 1) & 32767;
        }
    }

    function lexical(uint8 c) private pure returns (bool) {
        uint8 lower = c | 32;
        return (lower >= 97 && lower <= 122) || (c >= 48 && c <= 57) || c == 39;
    }

    /// Continue an English prefix rather than answering a question. Seed zero
    /// is greedy; other seeds sample the three strongest learned transitions.
    function complete(string calldata prefix, uint256 seed) external view returns (string memory) {
        if (bytes(prefix).length > 256) revert PromptTooLong();
        bytes memory input = bytes.concat(" ", bytes(prefix));
        bytes memory links = catalogue(directory);
        uint256 history;
        for (uint256 i; i < input.length && bytes(prefix).length > 0;) {
            uint256 start = i;
            if (input[i] == ' ') ++i;
            if (i < input.length && input[i] != ' ') {
                if (lexical(uint8(input[i]))) {
                    while (i < input.length && lexical(uint8(input[i]))) ++i;
                } else ++i;
            }
            history = ((history << 14) | piece(links, input, start, i)) & MASK;
        }
        bytes memory result = new bytes(40 * 32);
        uint256 size;
        for (uint256 i; i < 40; ++i) {
            uint256 row = distribution(links, history);
            uint256 rank;
            if (seed != 0) {
                uint256 a = uint8(row >> 16);
                uint256 b = uint8(row >> 8);
                uint256 r = uint256(keccak256(abi.encode(seed, history, i))) % (a + b + uint8(row));
                rank = r < a ? 0 : r < a + b ? 1 : 2;
            }
            uint256 token = uint16(row >> (56 - rank * 16));
            if (token == 0) break;
            uint256 w = read(links, WORDS + token);
            assembly ("memory-safe") { mstore(add(add(result, 32), size), shl(8, w)) }
            size += w >> 248;
            history = ((history << 14) | token) & MASK;
            if (result[size-1] == '.' || result[size-1] == '!' || result[size-1] == '?') break;
        }
        assembly ("memory-safe") { mstore(result, size) }
        return string(result);
    }
}
