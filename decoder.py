"""Lossless page representation read by Neural in contracts/Student.sol."""

from collections import Counter
from functools import lru_cache
from heapq import nsmallest
from itertools import combinations
from math import log2
from struct import pack, unpack_from


_MASK = (1 << 256) - 1
_RATES = (5, 14, 26, 41, 58, 77, 97, 128)  # probabilities out of 256


def _table(rate):
    # Partition 128 states into prefix intervals. A leaf emits several bits
    # at once; its interval size is its rANS frequency. First bit goes low.
    leaves = {}
    decode = []

    def split(count, bits, width):
        ones = (count * rate + 128) >> 8
        if not 0 < ones < count or width == 64:
            leaves[bits, width] = (len(decode), count)
            decode.extend((bits, width, count, i) for i in range(count))
        else:
            split(count - ones, bits, width + 1)
            split(ones, bits | (1 << width), width + 1)

    split(128, 0, 0)
    return leaves, decode


_TABLES = tuple(map(_table, _RATES))


def _encode(bits, boundary, first, second):
    # One integer per row, no shared ANS state. Zero decodes to all zeros.
    symbols = []
    while bits:
        table = _TABLES[first if boundary > 0 else second][0]
        width = 1
        while (symbol := (bits & ((1 << width) - 1), width)) not in table:
            width += 1
        symbols.append(table[symbol])
        bits >>= width
        boundary -= width
    state = 0
    for base, freq in reversed(symbols):
        q, r = divmod(state, freq)
        state = (q << 7) + base + r
    return state


def _decode(state, boundary, first, second):
    bits = shift = 0
    while state:
        symbol, width, freq, rem = _TABLES[first if shift < boundary else second][1][state & 127]
        bits |= symbol << shift
        shift += width
        state = (state >> 7) * freq + rem
    return bits


# Integer cross-entropy estimates select predictors; actual storage always
# includes every mismatching bit, whatever the quality of the estimate.
_COSTS = tuple((round(-256 * log2(1 - p / 256)), round(-256 * log2(p / 256))) for p in _RATES)


@lru_cache(None)
def _rate(n, ones):
    return min(((n - ones) * a + ones * b, i) for i, (a, b) in enumerate(_COSTS))


def _moves(mask):
    # Parallel bit extraction / deposit. In pass k, move exactly the lanes
    # whose count of preceding holes has bit k set, by 2**k positions.
    holes = (~mask << 1) & _MASK
    for i in range(8):
        parity = holes
        for k in range(8):
            parity ^= parity << (1 << k)
        move = mask & parity
        shift = 1 << i
        yield shift, move
        mask = (mask ^ move) | (move >> shift)
        holes &= ~parity


def _gather(bits, mask):
    bits &= mask
    for shift, move in _moves(mask):
        part = bits & move
        bits = (bits ^ part) | (part >> shift)
    return bits


def _scatter(bits, mask):
    for shift, move in reversed(list(_moves(mask))):
        bits ^= (bits ^ (bits << shift)) & move
    return bits & mask


def _predict(rows):
    # Predictor and uncertainty mask: disagreement for two or three signs,
    # a 3:2 majority for five. The uncertain lanes get their own error rate.
    a = rows[0]
    if len(rows) == 1:
        return a, _MASK
    b = rows[1]
    if len(rows) == 2:
        return a, a ^ b
    c = rows[2]
    carry = (a & b) | ((a ^ b) & c)
    if len(rows) == 3:
        return carry, (a ^ b) | (a ^ c)
    d, e = rows[3:]
    one = a ^ b ^ c
    return (carry & (one | d | e)) | (one & d & e), carry ^ (d & e) ^ (one & (d ^ e))


def _nearest(row, embeddings):
    # A signed reference uses bit 11 for complement; index 1024 is zero.
    def candidates():
        for i, word in enumerate(embeddings):
            distance = (row ^ word).bit_count()
            if distance > 128:
                yield 256 - distance, i | 2048
            else:
                yield distance, i

    return [i for _, i in nsmallest(10, candidates())]


def _reference(embeddings, i):
    return embeddings[i & 2047] ^ (_MASK if i & 2048 else 0)


def _residual(row, near, embeddings, codes):
    def candidate(ids):
        ref, mask = _predict([_reference(embeddings, i) for i in ids])
        diff = row ^ ref
        n = mask.bit_count()
        ones = (diff & mask).bit_count()
        a, first = _rate(n, ones)
        b, second = _rate(256 - n, diff.bit_count() - ones)
        overhead = (5 if len(ids) == 1 else 8) + sum(codes[i][1] for i in ids)
        return a + b + 256 * overhead, ids, diff, mask, first, second

    # Test short lists only: one nearest, pairs, then extend good triples.
    a = near[0]
    choices = [candidate((a,))]
    choices.extend(candidate((a, b)) for b in near[1:4])
    triples = [candidate((a, b, c)) for j, b in enumerate(near[1:4], 2) for c in near[j:]]
    choices.extend(triples)
    best = min(triples)[1]
    choices.extend(candidate((*best, b, c)) for b, c in combinations([i for i in near if i not in best], 2))

    records = []
    for _, ids, diff, mask, first, second in nsmallest(2, choices):
        n = mask.bit_count()
        bits = diff if n == 256 else _gather(diff, mask) | (_gather(diff, _MASK ^ mask) << n)
        state = _encode(bits, n, first, second)
        for i in reversed(ids):
            code, width = codes[i]
            state = (state << width) | code
        if len(ids) > 1:
            state = (state << 3) | second
        records.append((state << 5) | ((1, 2, 3, 5).index(len(ids)) << 3) | first)
    return min(records)


def _restore(state, embeddings, hot):
    first, mode = state & 7, (state >> 3) & 3
    state >>= 5
    second = 0
    if mode:
        second = state & 7
        state >>= 3
    refs = []
    for _ in range((1, 2, 3, 5)[mode]):
        group = state & 7
        if group < 6:
            size = 4 << group
            index = hot[size - 4 + ((state >> 3) & (size - 1))]
            state >>= group + 5
        else:
            index = ((state >> 3) & 1023) | ((group & 1) << 11)
            state >>= 13
        refs.append(_reference(embeddings, index))
    ref, mask = _predict(refs)
    n = mask.bit_count()
    bits = _decode(state, n, first, second)
    if mode:
        bits = _scatter(bits, mask) | _scatter(bits >> n, _MASK ^ mask)
    return ref ^ bits


def _projection(row, previous):
    if not previous:
        return 1 << 256  # raw
    def option(i, ref):
        diff = row ^ ref
        inv = int(diff.bit_count() > 128)
        if inv:
            diff ^= _MASK
        return diff.bit_count(), i, inv, diff
    d, index, inv, diff = min(option(i, ref) for i, ref in enumerate(previous))
    rate = _rate(256, d)[1]
    return (_encode(diff, 256, rate, 0) << 12) | (rate << 9) | (inv << 8) | index


def _pack_rows(weights):
    rows = [int.from_bytes(weights[i:i + 32], 'big') for i in range(0, len(weights), 32)]
    embeddings = rows[:1024] + [0]
    targets = rows[2048:]
    nearest = [_nearest(row, embeddings) for row in targets[256:]]
    # Hot references use a 3-bit group plus 2..7 suffix bits. Cold ones
    # use a literal sign and 10-bit index. Zero and its inverse are hot.
    frequency = Counter(i for ids in nearest for i in ids[:5])
    hot = [1024, 3072] + [i for i, _ in frequency.most_common() if i not in (1024, 3072)][:250]
    hot += [0] * (252 - len(hot))
    codes = {i | sign: ((i << 3) | 6 | (sign >> 11), 13) for i in range(1024) for sign in (0, 2048)}
    for rank, i in reversed(list(enumerate(hot, 4))):
        group = rank.bit_length() - 3
        codes[i] = (((rank - (4 << group)) << 3) | group, group + 5)

    index = bytearray()
    data = bytearray()
    pending = count = 0
    for i, row in enumerate(targets):
        if not i % 32:
            index += (len(data) * 8 + count).to_bytes(3, 'big')
        record = (_projection(row, targets[:i]) if i < 256 else
                  _residual(row, nearest[i - 256], embeddings, codes))
        # The length supplies the leading one. 256 denotes a raw row.
        width = (record + 1).bit_length() - 1
        if not 0 < width < 256:
            width, payload = 256, row
        else:
            payload = (record + 1) ^ (1 << width)
        index.append(width - 1)
        pending = (pending << width) | payload
        count += width
        data += (pending >> (count % 8)).to_bytes(count // 8, 'big')
        count %= 8
        pending &= (1 << count) - 1
    if count:
        data.append(pending << (8 - count))

    # Read the actual packed fields back, including every reserved weight.
    for i, original in enumerate(targets):
        p = (i // 32) * 35
        start = int.from_bytes(index[p:p + 3], 'big') + sum(index[p + 3:p + 3 + i % 32]) + i % 32
        width = index[p + 3 + i % 32] + 1
        end = start + width
        field = int.from_bytes(data[start // 8:(end + 7) // 8], 'big') >> (-end % 8)
        restored = field & ((1 << width) - 1)
        if width != 256:
            code = restored + (1 << width) - 1
            if i < 256:
                restored = targets[code & 255] ^ (_MASK if code & 256 else 0)
                restored ^= _decode(code >> 12, 256, (code >> 9) & 7, 0)
            else:
                restored = _restore(code, embeddings, hot)
        if restored != original:
            raise ValueError(f'weight row {i} did not round-trip')
    start = 0x101fb + len(index) + len(data)
    return weights[:65536] + pack('>252H', *hot) + start.to_bytes(3, 'big') + index + data


def _pack_tokenizer(tokenizer):
    # Retain only populated opening rows; the original IDs all fit a byte.
    size, *offsets = unpack_from('>90H', tokenizer)
    heads = bytearray()
    for offset, label in sorted((offset, label) for label, offset in enumerate(offsets) if offset):
        n = tokenizer[offset]
        heads.extend((label, n))
        for at in range(offset + 1, offset + 1 + 3 * n, 3):
            heads.extend(unpack_from('>HB', tokenizer, at))

    # Ordinary words: four-bit length, space and capital flags, five bits
    # per letter. A zero length introduces a four-bit size and raw bytes.
    dictionary = tokenizer[size:]
    fields = []
    for offset in unpack_from('>1024H', dictionary)[99:]:
        word = dictionary[offset + 1:offset + 1 + dictionary[offset]]
        letters = word.removeprefix(b' ')
        if len(letters) <= 13 and letters.isalpha() and letters[1:] == letters[1:].lower():
            fields.append(f'{len(letters):04b}{int(word[0] == 32)}{int(letters[0] < 97)}')
            fields.extend(f'{c & 31:05b}' for c in letters)
        else:
            fields.append(f'{len(word):08b}')
            fields.extend(f'{c:08b}' for c in word)
    bits = ''.join(fields)
    glyphs = int(bits + '0' * (-len(bits) % 8), 2).to_bytes((len(bits) + 7) // 8, 'big')

    # Reconstitute the original opening rows, pieces and longest-first buckets.
    original = bytearray(180)
    at = 0
    while at < len(heads):
        label, n = heads[at:at + 2]
        at += 2
        original[2 + 2 * label:4 + 2 * label] = len(original).to_bytes(2, 'big')
        original.append(n)
        for _ in range(n):
            original.extend((0, heads[at], heads[at + 1]))
            at += 2
    original[:2] = len(original).to_bytes(2, 'big')
    words = [b'', b' {name}', b' {block}', b' {food}'] + [bytes([c]) for c in range(32, 127)]
    stream = ''.join(f'{c:08b}' for c in glyphs)
    at = 0

    def take(n):
        nonlocal at
        at += n
        return int(stream[at - n:at], 2)

    buckets = [[] for _ in range(1024)]
    for i in range(99, 1024):
        n = take(4)
        if n:
            space, upper = take(1), take(1)
            word = bytearray(96 + take(5) for _ in range(n))
            word[0] -= 32 * upper
            if space:
                word.insert(0, 32)
        else:
            word = bytearray(take(8) for _ in range(take(4)))
        words.append(bytes(word))
        buckets[(word[0] * 131 + word[1]) % 1024].append(i)
    offsets = []
    ids = bytearray()
    for bucket in buckets + [[]]:
        offsets.append(4098 + len(ids))
        for i in sorted(bucket, key=lambda k: -len(words[k])):
            ids.extend(i.to_bytes(2, 'big'))
    pieces = bytearray()
    for word in words:
        original.extend((offsets[-1] + len(pieces)).to_bytes(2, 'big'))
        pieces.append(len(word))
        pieces.extend(word)
    if original + pack('>1025H', *offsets) + ids + pieces != tokenizer:
        raise ValueError('tokenizer did not round-trip')
    return bytes([len(heads)]) + heads + glyphs


def pack_decoder(weights: bytes, tokenizer: bytes) -> bytes:
    """Return the contiguous decoder stream, before paging and STOP prefixes."""
    if len(weights) != 262144:
        raise ValueError('expected 8192 binary weight rows')
    return _pack_rows(weights) + _pack_tokenizer(tokenizer)
