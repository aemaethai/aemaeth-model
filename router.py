"""Losslessly transcode the published router into the page format read by Cues.sol."""
from collections import Counter
from struct import pack, unpack_from


def _index(rows, base):
    offsets = bytearray()
    for row in rows:
        offsets.extend(base.to_bytes(3))
        base += len(row)
    offsets.extend(base.to_bytes(3))
    return offsets + b''.join(rows)


def _votes(data):
    # The canonical offsets include a leading STOP, but the file does not.
    offsets = [int.from_bytes(data[p:p+3]) - 1 for p in range(1, 1 + 257 * 3, 3)]
    buckets = []
    pairs, sequences = Counter(), Counter()
    for p, end in zip(offsets, offsets[1:]):
        bucket = []
        previous = 0
        while p < end:
            suffix = int.from_bytes(data[p:p+3])
            p += 3
            votes = []
            while True:
                pair, = unpack_from('>H', data, p)
                p += 2
                votes.append(pair & 0x7fff)
                if pair & 0x8000:
                    break
            row = tuple(votes)
            if len(row) <= 2:
                sequences[row] += len(row)
            pairs.update(row)
            bucket.append((suffix - previous, row))
            previous = suffix
        buckets.append(bucket)

    # Five entire rows fit in spare length codes. Assign short symbols only
    # after removing those rows, so they don't bias the vote dictionary.
    hot = [row for row, _ in sequences.most_common(5)]
    for row in hot:
        count = sequences[row] // len(row)
        for pair in row:
            pairs[pair] -= count
    short = {pair: bytes([128 + i]) for i, (pair, _) in enumerate(pairs.most_common(128))}
    book = bytearray().join(pair.to_bytes(2) for pair in short)
    if len(book) != 256 or len(hot) != 5:
        raise ValueError('Incomplete router dictionary')

    def encode(row):
        return b''.join(short[x] if x in short else x.to_bytes(2) for x in row)

    for row in hot:
        payload = encode(row)
        book.extend(bytes([len(payload)]) + payload.ljust(4, b'\0'))
    blocks = []
    for bucket in buckets:
        block = bytearray()
        for gap, row in bucket:
            payload = encode(row)
            # Three-byte header: 20-bit key delta and a four-bit length or
            # dictionary index. An extended header adds 3 delta + 5 size bits.
            if gap < 1 << 20 and row in hot:
                block.extend((gap << 4 | hot.index(row)).to_bytes(3))
                continue
            size = len(payload)
            if gap < 1 << 20 and size <= 10:
                block.extend((gap << 4 | (size + 4)).to_bytes(3))
            else:
                if not 0 <= gap < 1 << 23 or size > 31:
                    raise ValueError('Cue row exceeds the extended header')
                block.extend(((gap >> 3) << 12 | 0xf00 | (gap & 7) << 5 | size).to_bytes(4))
            block.extend(payload)
        blocks.append(block)
    # STOP (added by Weights.read), class count, dictionary, 257 offsets, buckets.
    return data[:1] + book + _index(blocks, 2 + len(book) + 257 * 3), offsets[-1]


def _lexicon(data, start):
    bounds = unpack_from('>257H', data, start)
    # Keep every key, including all spelling variants. Two 24-bit suffixes
    # and two 12-bit concept IDs occupy nine bytes instead of ten.
    counts = [(n - 514) // 5 for n in bounds]
    result = bytearray(pack('>257H', *counts))
    pending = 0
    for i, p in enumerate(range(start + 514, start + bounds[-1], 5)):
        key = int.from_bytes(data[p:p+3])
        term, = unpack_from('>H', data, p + 3)
        if term >= 4096:
            raise ValueError('Concept exceeds 12 bits')
        entry = key << 12 | term
        if i & 1:
            result.extend((pending << 36 | entry).to_bytes(9))
        else:
            pending = entry
    if counts[-1] & 1:
        result.extend((pending << 4).to_bytes(5))
    return result, start + bounds[-1]


def _graph(data, root, start):
    # Rank (repeat topic, weight) symbols. The 7-bit lookup table resolves
    # the 25 most frequent symbols in one load; prefix 127 escapes to a literal.
    first = root + int.from_bytes(data[start:start+3])
    bounds = [root + int.from_bytes(data[p:p+3]) for p in range(start, first, 3)]
    frequency = Counter()
    rows = []
    for a, b in zip(bounds, bounds[1:]):
        row = []
        previous = None
        for p in range(a, b, 3):
            edge = int.from_bytes(data[p:p+3])
            topic = (edge >> 5) & 127
            symbol = (edge & 31) | ((topic == previous) << 5)
            frequency[symbol] += 1
            row.append((edge >> 12, symbol, topic))
            previous = topic
        rows.append(row)
    table = bytearray(256)
    codes = {}
    cursor = 0
    widths = [2] + [3]*2 + [4]*3 + [5]*5 + [6]*5 + [7]*9
    for (symbol, _), width in zip(frequency.most_common(), widths):
        size = 1 << (7 - width)
        codes[symbol] = (cursor // size, width)
        table[2*cursor:2*(cursor + size)] = bytes([width, symbol]) * size
        cursor += size

    # Group sixteen rows per absolute pointer. Lengths run backwards from
    # the first bit of the group, so only preceding rows need to be skipped.
    blocks = []
    pointers = bytearray()
    offset = 3 * ((len(rows) + 15) // 16)
    for group in range(0, len(rows), 16):
        lengths = bytearray()
        bits = used = 0
        for row in rows[group:group+16]:
            begin = used
            for neighbor, symbol, topic in row:
                if neighbor < 224:
                    value, width = neighbor, 8
                elif neighbor < 480:
                    value, width = 0xe00 | (neighbor - 224), 12
                else:
                    value, width = 0xf000 | neighbor, 16
                code, size = codes.get(symbol, (127 << 6 | symbol, 13))
                bits = (bits << (width + size)) | (value << size) | code
                used += width + size
                if not symbol & 32:
                    bits = (bits << 7) | topic
                    used += 7
            length = used - begin
            if length < 240:
                lengths.append(length)
            else:
                if length >= 4096:
                    raise ValueError('Graph row exceeds 12-bit length')
                lengths.extend((0xf000 | length).to_bytes(2))
        pointers.extend((offset + len(lengths)).to_bytes(3))
        lengths.reverse()
        block = lengths + (bits << (-used % 8)).to_bytes((used + 7) // 8)
        blocks.append(block)
        offset += len(block)
    return table + pointers + b''.join(blocks), bounds[-1]


def _bits(mask):
    while mask:
        yield (mask & -mask).bit_length() - 1
        mask &= mask - 1


def pack_router(data, *, history=False):
    """Keep the original order of every vote, association and first-match rule."""
    votes, at = _votes(data)
    lexicon, graph_start = _lexicon(data, at + 1)
    graph, policy_start = _graph(data, at + 1, graph_start)
    end = len(data) - 2 - (0 if history else data[0])
    if policy_start + int.from_bytes(data[end:end+2]) != end or (end - policy_start) % 97:
        raise ValueError('Invalid policy boundaries')
    policy = bytearray()
    for p in range(policy_start, end, 97):
        mask, required, previous = (int.from_bytes(data[p+i:p+i+32]) for i in (1, 33, 65))
        yes, no = bytes(_bits(required)), bytes(_bits(mask ^ required))
        prior = b'' if previous == (1 << 256) - 1 else bytes(_bits(previous))
        policy.extend((data[p], len(yes), len(no), len(prior)))
        policy.extend(yes + no + prior)
    return b''.join((votes, data[at:at+1], lexicon, graph, policy, pack('>H', len(policy)), data[end+2:]))
