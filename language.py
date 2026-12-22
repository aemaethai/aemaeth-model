"""Run Aemaeth Language and its V1 voice in the local EVM. No network or wallet."""
import argparse
from hashlib import sha256
import json

from pyrevm import EVM

from run import GAS_CAP, MODEL, PAGE_SIZE, SENDER, local_model, page_creation


LANGUAGE = MODEL / "language"
READ_GAS = 15_000_000


def word(value):
    return value.to_bytes(32, "big")


def dynamic(data):
    return word(len(data)) + data + bytes(-len(data) % 32)


def links(addresses):
    return b"".join(bytes.fromhex(addr[2:]) for addr in addresses)


def arguments(*values):
    return b"".join(word(int(v, 16) if isinstance(v, str) else v) for v in values)


def constructor(program, pages, *dependencies):
    head = arguments(*dependencies)
    return program + head + word(len(head) + 32) + dynamic(links(pages))


class Language:
    def __init__(self):
        self.release = json.loads((LANGUAGE / "release.json").read_bytes())
        self.voice = local_model()
        if self.voice.release["constructorSha"] != self.release["voiceSha256"]:
            raise ValueError("Language requires a different V1 voice")
        release = self.release

        def artifact(name):
            data = (LANGUAGE / "artifacts" / name).read_bytes()
            if sha256(data).hexdigest() != self.release["sha256"][name]:
                raise ValueError(f"Checksum mismatch: {name}")
            return data

        def pages():
            # Only the decoder needs whole 32-byte words after the STOP byte.
            for name in ("encoder", "decoder", "experts", "rerank", "discourse", "phrasing"):
                data = artifact(name + ".bin")
                size = PAGE_SIZE // 32 * 32 if name == "decoder" else PAGE_SIZE
                for start in range(0, len(data), size):
                    yield data[start:start + size]

        def deploy(code):
            return self.voice.vm.deploy(deployer=SENDER, gas=GAS_CAP, code=code)

        def store(data, digest=None):
            code = b"\0" + data
            return deploy(page_creation({"code": "0x" + code.hex(), "sha256": digest or sha256(code).hexdigest()}))

        def indexed(name, *, sparse=False):
            data = artifact(name + ".bin")
            # EXTCODECOPY zero-fills the unused tail. Keep logical offsets
            # fixed by trimming only after splitting into full-sized pages.
            chunks = (data[i:i + PAGE_SIZE] for i in range(0, len(data), PAGE_SIZE))
            return store(links(store(page.rstrip(b"\0") if sparse else page) for page in chunks))

        def fixed(name, *values):
            return deploy(artifact(name + ".bin") + arguments(*values))

        self.pages = [store(data, digest) for data, digest in zip(pages(), release["pageSha256"], strict=True)]
        primary = release["primaryPages"]
        experts_end = primary + release["expertPages"]
        rerank_end = experts_end + release["rerankPages"]
        discourse_end = rerank_end + release["discoursePages"]
        logic = fixed("deductions")
        experts = deploy(constructor(artifact("experts-deployment.bin"), self.pages[primary:experts_end]))

        # The primary directory no longer fits in one contract. Each leaf
        # contains up to 1,228 addresses; the root starts with counts.
        per_leaf = PAGE_SIZE // 20
        leaves = (store(links(self.pages[i:min(i + per_leaf, primary)])) for i in range(0, primary, per_leaf))
        directory = store(bytes([release["cuePages"]]) + primary.to_bytes(2, "big") + links(leaves))
        reader = deploy(constructor(artifact("rerank-deployment.bin"), self.pages[experts_end:rerank_end]))
        styles = store(links(self.pages[discourse_end:]))
        actions, spans = indexed("cadence"), indexed("exchange", sparse=True)
        talk = deploy(constructor(artifact("open-talk.bin"), self.pages[rerank_end:discourse_end],
                                  store(artifact("focus.bin")), actions, styles, spans,
                                  indexed("companion", sparse=True), indexed("rapport", sparse=True)))

        decoder = release["decoder"]
        persona = sum(topic << (10 * i) for i, topic in enumerate(decoder["persona"]["lessons"], 1))
        oracle = fixed("oracle-deployment", indexed("oracle", sparse=True), actions)
        writer = fixed("composer", indexed("conditions"), indexed("surface"), actions, spans,
                       indexed("persona", sparse=True), indexed("anchors"), indexed("thoughts"),
                       indexed("requests"), indexed("listener"), indexed("intentions", sparse=True),
                       store(artifact("attention.bin")), store(artifact("keys.bin")), oracle,
                       persona, decoder["grounding"]["subjects"], decoder["intentions"]["subjects"])
        threads = fixed("loom", indexed("loom-weights"), actions)
        editor = fixed("weave", indexed("weave-policy"), indexed("weave-words"), store(artifact("weave-layer.bin")),
                       indexed("weave-clauses"), actions, writer, threads)
        recall = artifact("recall.bin")
        history = fixed("journal", store(recall[:PAGE_SIZE]), store(recall[PAGE_SIZE:]), store(artifact("topics.bin")),
                        store(artifact("contrast.bin")), talk, writer, editor, decoder["dialogue"]["comparisons"])
        self.address = fixed("deployment", self.voice.address, logic, experts, directory, history, reader)

        # Start each read with cold accounts, as a standalone eth_call would.
        self.vm = EVM(env=self.voice.vm.env, spec_id="CANCUN")
        for address, account in self.voice.vm.journal_state.items():
            self.vm.insert_account_info(address, account)
        self.voice.vm = self.vm

    def _read(self, signature, text, context=None):
        data = text.encode("utf-8")
        if len(data) > 256:
            raise ValueError("Maximum input: 256 UTF-8 bytes")
        selector = bytes.fromhex(self.release["selectors"][signature])
        message = dynamic(data)
        if isinstance(context, bytes):
            if len(context) > self.release["contextBytes"]:
                raise ValueError("Maximum context: 1024 bytes")
            body = word(64) + word(64 + len(message)) + message + dynamic(context)
        elif context is None:
            body = word(32) + message
        else:
            body = word(64) + word(context) + message
        checkpoint = self.vm.snapshot()
        try:
            raw = self.vm.message_call(caller=SENDER, to=self.address, calldata=selector + body,
                                       gas=READ_GAS, is_static=True)
        finally:
            self.vm.revert(checkpoint)

        def field(offset):
            start = offset + 32
            end = start + int.from_bytes(raw[offset:start], "big")
            if end > len(raw):
                raise ValueError("Truncated language response")
            return raw[start:end]

        offset = int.from_bytes(raw[:32], "big")
        if offset != (64 if signature.startswith("chat(") else 32):
            raise ValueError("Invalid language response")
        answer = field(offset).decode("utf-8")
        if offset == 32:
            return answer
        return answer, field(int.from_bytes(raw[32:64], "big"))

    def prompt(self, message):
        return self._read("prompt(string)", message)

    def chat(self, message, context=b""):
        """Start empty, then pass the previous reply's journal back unchanged."""
        if not isinstance(context, bytes):
            raise TypeError("Chat context must be bytes")
        return self._read("chat(string,bytes)", message, context)

    def complete(self, prefix, seed=0):
        return self._read("complete(string,uint256)", prefix, seed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("prompt", nargs="?", help="Omit to chat. A blank line ends the session.")
    mode.add_argument("--complete", metavar="PREFIX", help="Continue the supplied text")
    parser.add_argument("--seed", type=int, default=0, help="Completion seed; zero is greedy")
    args = parser.parse_args()
    if not 0 <= args.seed < 1 << 256:
        parser.error("Seed must fit a uint256")
    if len((args.complete or args.prompt or "").encode("utf-8")) > 256:
        parser.error("Maximum input: 256 UTF-8 bytes")
    model = Language()
    if args.complete is not None:
        print(args.complete + model.complete(args.complete, args.seed))
    elif args.prompt is not None:
        print(model.prompt(args.prompt))
    else:
        context = b""
        while True:
            try:
                message = input("You: ").strip()
            except EOFError:
                return
            if not message:
                return
            if len(message.encode("utf-8")) > 256:
                print("Maximum input: 256 UTF-8 bytes")
                continue
            answer, context = model.chat(message, context)
            print("Aemaeth:", answer)


if __name__ == "__main__":
    main()
