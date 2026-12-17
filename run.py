"""Run Aemaeth's conversational model in a local Cancun EVM. No RPC or wallet."""
import argparse
from hashlib import sha256
import json
from pathlib import Path

from pyrevm import BlockEnv, CfgEnv, EVM, Env

if __package__:
    from .decoder import pack_decoder
    from .router import pack_router
else:
    from decoder import pack_decoder
    from router import pack_router

MODEL = Path(__file__).resolve().parent
PAGE_SIZE = 24_575  # One byte of contract code is reserved for STOP.
SENDER = "0x000000000000000000000000000000000000cafe"
GAS_CAP = 16_777_216


def load_release():
    """Reconstruct the ordered, STOP-prefixed contract pages from the raw tensors."""
    release = json.loads((MODEL / "release.json").read_bytes())

    def artifact(name):
        data = (MODEL / "artifacts" / name).read_bytes()
        if sha256(data).hexdigest() != release["artifact_sha256"][name]:
            raise ValueError(f"Checksum mismatch: {name}")
        return data

    def pages(data):
        for start in range(0, len(data), PAGE_SIZE):
            yield b"\0" + data[start:start + PAGE_SIZE]

    router = pack_router(artifact("router.bin"))
    weights = artifact("weights.bin")
    split = release["cuePages"]
    if len(weights) != release["decoder"]["packedWeightBytes"]:
        raise ValueError("Decoder weight count differs from the release")
    decoder = pack_decoder(weights, artifact("tokenizer.bin"))
    for stream, records in ((router, release["pages"][:split]), (decoder, release["pages"][split:])):
        for code, page in zip(pages(stream), records, strict=True):
            page["code"] = "0x" + code.hex()

    fingerprint = sha256()
    for name in ("deployment", "preview"):
        code = artifact(name + ".bin")
        release[name] = "0x" + code.hex()
        fingerprint.update(sha256(code).digest())
    fingerprint.update(bytes([split]))
    for page in release["pages"]:
        fingerprint.update(bytes.fromhex(page["sha256"]))
    if fingerprint.hexdigest() != release["constructorSha"]:
        raise ValueError("Model fingerprint mismatch")
    return release


def page_creation(page):
    """PUSH2 size; DUP1; PUSH1 10; PUSH0; CODECOPY; PUSH0; RETURN."""
    code = bytes.fromhex(page["code"][2:])
    if not 2 <= len(code) <= PAGE_SIZE + 1 or code[0] or sha256(code).hexdigest() != page["sha256"]:
        raise ValueError("Invalid model page")
    return b"\x61" + len(code).to_bytes(2) + bytes.fromhex("80600a5f395ff3") + code


def constructor_data(release, addresses):
    if len(addresses) != len(release["pages"]):
        raise ValueError("Missing model page")
    links = bytes([release["cuePages"]]) + b"".join(bytes.fromhex(a[2:]) for a in addresses)
    return (bytes.fromhex(release["deployment"][2:]) + (32).to_bytes(32) + len(links).to_bytes(32)
            + links + bytes(-len(links) % 32))


class Expert:
    """One read-only model. Callers own their uint256 conversation context."""

    def __init__(self, vm, release):
        self.release = release
        self.vm = vm
        self.pages = []
        self.gas = []
        for page in release["pages"]:
            self.pages.append(vm.deploy(deployer=SENDER, code=page_creation(page), gas=GAS_CAP))
            self.gas.append(vm.result.gas_used)
        self.address = vm.deploy(deployer=SENDER, code=constructor_data(release, self.pages), gas=GAS_CAP)
        self.gas.append(vm.result.gas_used)
        self.deploy_gas = sum(self.gas)
        self.selector = bytes.fromhex(release["selectors"]["chat(string,uint256)"])

    def read(self, prompt, context=0):
        text = prompt.encode("utf-8")
        data = (self.selector + (64).to_bytes(32) + context.to_bytes(32) + len(text).to_bytes(32)
                + text + bytes(-len(text) % 32))
        raw = self.vm.message_call(caller=SENDER, to=self.address, calldata=data, gas=GAS_CAP, is_static=True)
        # ABI return: offset to string, next context, string length, UTF-8 bytes.
        size = int.from_bytes(raw[64:96])
        if int.from_bytes(raw[:32]) != 64 or len(raw) < 96 + size:
            raise ValueError("Invalid chat response")
        return raw[96:96 + size].decode("utf-8"), int.from_bytes(raw[32:64])


def local_model():
    # Fix chain and block for reproducible generation, without connecting to a node.
    env = Env(cfg=CfgEnv(chain_id=11155111), block=BlockEnv(number=1, timestamp=1))
    vm = EVM(env=env, spec_id="CANCUN")
    vm.set_balance(SENDER, 10**20)
    return Expert(vm, load_release())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prompt", nargs="?", help="Omit to chat. A blank line ends the session.")
    args = parser.parse_args()
    model = local_model()
    context = 0
    while True:
        if args.prompt is None:
            try:
                prompt = input("You: ").strip()
            except EOFError:
                return
            if not prompt:
                return
        else:
            prompt = args.prompt.strip()
        if not prompt or len(prompt.encode()) > 256:
            message = "Use a nonempty prompt of at most 256 UTF-8 bytes."
            if args.prompt is not None:
                parser.error(message)
            print(message)
            continue
        answer, context = model.read(prompt, context)
        if not answer:
            print("[Soul abstained]")
        else:
            print(answer if args.prompt is not None else "Aemaeth: " + answer)
        if args.prompt is not None:
            return


if __name__ == "__main__":
    main()
