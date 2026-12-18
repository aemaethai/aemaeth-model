"""Run Aemaeth Language and its V1 voice in the local EVM. No network or wallet."""
import argparse
from hashlib import sha256
import json

from run import GAS_CAP, MODEL, PAGE_SIZE, SENDER, local_model, page_creation


LANGUAGE = MODEL / "language"


def word(value):
    return value.to_bytes(32, "big")


def dynamic(data):
    return word(len(data)) + data + bytes(-len(data) % 32)


def constructor(program, pages, *dependencies, prefix=b""):
    links = prefix + b"".join(bytes.fromhex(page[2:]) for page in pages)
    head = b"".join(word(int(addr, 16)) for addr in dependencies)
    return program + head + word(len(head) + 32) + dynamic(links)


class Language:
    def __init__(self):
        self.release = json.loads((LANGUAGE / "release.json").read_bytes())
        self.voice = local_model()
        if self.voice.release["constructorSha"] != self.release["voiceSha256"]:
            raise ValueError("Language requires a different V1 voice")
        self.vm = self.voice.vm

        def artifact(name):
            data = (LANGUAGE / "artifacts" / name).read_bytes()
            if sha256(data).hexdigest() != self.release["sha256"][name]:
                raise ValueError(f"Checksum mismatch: {name}")
            return data

        def pages():
            # Keep decoder words aligned after each page's STOP prefix.
            for name, size in (("encoder.bin", PAGE_SIZE), ("decoder.bin", PAGE_SIZE // 32 * 32),
                               ("experts.bin", PAGE_SIZE)):
                data = artifact(name)
                for start in range(0, len(data), size):
                    yield "0x00" + data[start:start + size].hex()

        def deploy(code):
            return self.vm.deploy(deployer=SENDER, gas=GAS_CAP, code=code)

        self.pages = [deploy(page_creation({"code": code, "sha256": digest}))
                      for code, digest in zip(pages(), self.release["pageSha256"], strict=True)]
        split = len(self.pages) - self.release["expertPages"]
        logic = deploy(artifact("deductions.bin"))
        experts = deploy(constructor(artifact("experts-deployment.bin"), self.pages[split:]))
        self.address = deploy(constructor(artifact("deployment.bin"), self.pages[:split], self.voice.address,
                                          logic, experts, prefix=bytes([self.release["cuePages"]])))

    def _read(self, signature, text, number=None):
        data = text.encode("utf-8")
        if len(data) > 256:
            raise ValueError("Maximum input: 256 UTF-8 bytes")
        selector = bytes.fromhex(self.release["selectors"][signature])
        head = word(32) if number is None else word(64) + word(number)
        raw = self.vm.message_call(caller=SENDER, to=self.address, calldata=selector + head + dynamic(data),
                                   gas=GAS_CAP, is_static=True)
        offset = int.from_bytes(raw[:32], "big")
        size = int.from_bytes(raw[offset:offset + 32], "big")
        if offset != (64 if signature == "chat(string,uint256)" else 32) or len(raw) < offset + 32 + size:
            raise ValueError("Invalid language response")
        answer = raw[offset + 32:offset + 32 + size].decode("utf-8")
        if offset == 64:
            return answer, int.from_bytes(raw[32:64], "big")
        return answer

    def prompt(self, message):
        return self._read("prompt(string)", message)

    def chat(self, message, context=0):
        return self._read("chat(string,uint256)", message, context)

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
        context = 0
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
