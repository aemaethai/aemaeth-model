"""Verify Aemaeth's release offline. Pass --solc to reproduce both creation programs."""
import argparse
from hashlib import sha256
import json
import subprocess

from run import MODEL, local_model


def verify_sources(release, compiler):
    sources = {}
    for name in ("Student", "Cues", "Pages", "Dialogue", "Profile", "EtherPrice"):
        path = f"contracts/{name}.sol"
        data = (MODEL / path).read_bytes()
        if sha256(data).hexdigest() != release["source_sha256"][path]:
            raise ValueError(f"Checksum mismatch: {path}")
        sources[path] = {"content": data.decode()}
    if not compiler:
        return

    path = "contracts/Student.sol"
    settings = {
        "viaIR": True, "optimizer": {"enabled": True, "runs": 1}, "evmVersion": "cancun",
        "metadata": {"appendCBOR": False},
        "outputSelection": {path: {
            "AemaethStudent": ["abi", "metadata", "evm.bytecode.object", "evm.deployedBytecode.object",
                               "evm.methodIdentifiers"],
            "StudentPreview": ["evm.bytecode.object"], "Pulse": ["evm.deployedBytecode.object"]
        }}
    }
    spec = {"language": "Solidity", "sources": sources, "settings": settings}
    build = json.loads(subprocess.check_output([compiler, "--standard-json"], input=json.dumps(spec), text=True))
    errors = [e["formattedMessage"] for e in build.get("errors", []) if e["severity"] == "error"]
    if errors:
        raise ValueError("\n".join(errors))
    contracts = build["contracts"][path]
    entry = contracts["AemaethStudent"]
    runtime = bytes.fromhex(entry["evm"]["deployedBytecode"]["object"])
    engine = bytes.fromhex(contracts["Pulse"]["evm"]["deployedBytecode"]["object"])
    if json.loads(entry["metadata"])["compiler"]["version"] != release["compiler"]:
        raise ValueError("Expected solc " + release["compiler"])
    for contract, key in ((entry, "deployment"), (contracts["StudentPreview"], "preview")):
        if "0x" + contract["evm"]["bytecode"]["object"] != release[key]:
            raise ValueError(f"Compiled {key} bytecode differs")
    if entry["abi"] != release["abi"] or entry["evm"]["methodIdentifiers"] != release["selectors"]:
        raise ValueError("Contract ABI differs")
    if len(runtime) != release["runtime_bytes"] or sha256(runtime).hexdigest() != release["normalized_runtime_sha256"]:
        raise ValueError("Entry runtime differs")
    if len(engine) != release["engine"]["bytes"] or sha256(engine).hexdigest() != release["engine"]["sha256"]:
        raise ValueError("Neural engine differs")
    print("Solidity build matches the release.")


def verify_chat(model):
    # Check what the user reads, not just the topic selected by the router.
    answer, _ = model.read("Who are you?")
    if "Aemaeth" not in answer or "Ethereum" not in answer:
        raise ValueError(f"Unexpected identity: {answer!r}")
    _, context = model.read("Call me Mira")
    quote, after = model.read("What price is Ethereum?", context)
    if "Ethereum mainnet" not in quote or "$" in quote or after != context:
        raise ValueError("Offline price request invented a quote or changed memory")
    abstention, context = model.read("What is gas?", context)
    recalled, context = model.read("What's my name?", context)
    if abstention or "Mira" not in recalled:
        raise ValueError("Abstention or name recall failed")
    _, context = model.read("Forget everything", context)
    if context or "Mira" in model.read("What's my name?", context)[0]:
        raise ValueError("Conversation reset failed")
    print("Identity, offline price handling, abstention, recall and reset passed in the local EVM.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--solc", help="Path to the Solidity 0.8.30 compiler")
    args = parser.parse_args()
    model = local_model()
    verify_sources(model.release, args.solc)
    verify_chat(model)
    print(f"{len(model.pages)} pages + entry; {model.deploy_gas:,} local deployment gas.")
    print("Release SHA-256:", model.release["constructorSha"])
