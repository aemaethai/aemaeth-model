"""Verify Aemaeth Language and V1 Soul offline. Pass --solc to rebuild the contracts."""
import argparse
from hashlib import sha256
import json
import subprocess
from tempfile import TemporaryFile

from language import LANGUAGE, Language
from run import MODEL


def compile_sources(compiler, sources, outputs):
    settings = {
        "viaIR": True, "optimizer": {"enabled": True, "runs": 1}, "evmVersion": "cancun",
        "metadata": {"appendCBOR": False}, "outputSelection": outputs,
    }
    spec = {"language": "Solidity", "sources": sources, "settings": settings}
    # solcjs can truncate large outputs on a pipe and may prefix a diagnostic.
    with TemporaryFile("w+") as source, TemporaryFile("w+") as result:
        json.dump(spec, source)
        source.seek(0)
        subprocess.run([compiler, "--standard-json"], stdin=source, stdout=result, check=True)
        result.seek(0)
        raw = result.read()
    build = json.loads(raw[raw.index("{"):])
    errors = [e["formattedMessage"] for e in build.get("errors", []) if e["severity"] == "error"]
    if errors:
        raise ValueError("\n".join(errors))
    return build["contracts"]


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
    contracts = compile_sources(compiler, sources, {path: {
        "AemaethStudent": ["abi", "metadata", "evm.bytecode.object", "evm.deployedBytecode.object",
                           "evm.methodIdentifiers"],
        "StudentPreview": ["evm.bytecode.object"], "Pulse": ["evm.deployedBytecode.object"]
    }})[path]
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
    print("V1 Solidity build matches the release.")


def verify_language_sources(release, compiler):
    # Preserve the source-unit names used to build the deployed programs.
    sources = {}
    for unit, digest in release["sourceSha256"].items():
        if unit.startswith("v2/language/"):
            path = LANGUAGE / "contracts" / unit.removeprefix("v2/language/")
        else:
            path = MODEL / unit.removeprefix("model/")
        data = path.read_bytes()
        if sha256(data).hexdigest() != digest:
            raise ValueError(f"Checksum mismatch: {unit}")
        sources[unit] = {"content": data.decode()}
    if not compiler:
        return

    programs = (("Language", "AemaethLanguage", "deployment.bin"),
                ("Deductions", "Deductions", "deductions.bin"),
                ("large/LiveExperts", "LiveExperts", "experts-deployment.bin"),
                ("large/Journal", "Journal", "journal.bin"),
                ("large/Rerank", "Rerank", "rerank-deployment.bin"),
                ("large/OpenTalk", "OpenTalk", "open-talk.bin"),
                ("large/Composer", "Composer", "composer.bin"),
                ("large/Weave", "Weave", "weave.bin"),
                ("large/Loom", "Loom", "loom.bin"),
                ("large/Oracle", "Oracle", "oracle-deployment.bin"))
    outputs = {f"v2/language/{name}.sol": {contract: ["evm.bytecode.object"]}
               for name, contract, _ in programs}
    entry = "v2/language/Language.sol"
    outputs[entry]["AemaethLanguage"] += [
        "abi", "metadata", "evm.methodIdentifiers", "evm.deployedBytecode.object",
        "evm.deployedBytecode.immutableReferences",
    ]
    contracts = compile_sources(compiler, sources, outputs)
    for name, contract, filename in programs:
        evm = contracts[f"v2/language/{name}.sol"][contract]["evm"]
        if sha256(bytes.fromhex(evm["bytecode"]["object"])).hexdigest() != release["sha256"][filename]:
            raise ValueError(f"Compiled {filename} differs")
    language = contracts[entry]["AemaethLanguage"]
    if json.loads(language["metadata"])["compiler"]["version"] != release["compiler"]:
        raise ValueError("Expected solc " + release["compiler"])
    if language["abi"] != release["abi"] or language["evm"]["methodIdentifiers"] != release["selectors"]:
        raise ValueError("Language ABI differs")
    runtime = language["evm"]["deployedBytecode"]
    if (sha256(bytes.fromhex(runtime["object"])).hexdigest() != release["runtimeSha256"]
            or runtime["immutableReferences"] != release["immutables"]):
        raise ValueError("Language runtime differs")
    print("Language Solidity build matches the release.")


def verify_language(model):
    question = "What is gravity?"
    answer, _ = model.chat(question)
    if "masses" not in answer or model.prompt(question) != answer:
        raise ValueError("Fresh chat and prompt must both explain gravity")
    _, context = model.chat("Call me Mira")
    block, context = model.chat("What is the current block number?", context)
    if "11155111" not in block or "block number is 1." not in block:
        raise ValueError("Language did not read the local chain and block")
    name, context = model.chat("What's my name?", context)
    if "Mira" not in name or "Mira" in model.prompt("What's my name?"):
        raise ValueError("Chat lost the name or a fresh prompt inherited it")
    _, context = model.chat("Forget everything", context)
    if context != b"":
        raise ValueError("Conversation reset failed")
    _, context = model.chat("I feel sad today.", context)
    _, context = model.chat("It's a bit easier now.", context)
    earlier, context = model.chat("How did I feel earlier?", context)
    if "sad earlier" not in earlier or "eased" not in earlier:
        raise ValueError("Journal lost the change in feeling")
    for refusal in ("Please stop asking about it.", "Stop."):
        answer, paused = model.chat(refusal, context)
        if "?" in answer:
            raise ValueError("Chat asked a follow-up after a refusal")
        if refusal == "Stop.":
            answer, paused = model.chat("OK.", paused)
            if "?" in answer:
                raise ValueError("Acknowledgement reopened a closed topic")
        later, _ = model.chat("How did I feel earlier?", paused)
        if "won't bring it back up" not in later or "sad" in later:
            raise ValueError("Chat resurfaced a subject after being asked to stop")
    if "listen" not in model.prompt("Can we talk?").lower():
        raise ValueError("Chat mistook a request to talk for a refusal")
    _, journal = model.chat("I just put some new strings on an old acoustic guitar that I found.", b"")
    idea, journal = model.chat("Any ideas?", journal)
    reason, journal = model.chat("Why?", journal)
    if "minor" not in idea or "finger" not in reason or not 0 < len(journal) <= model.release["contextBytes"]:
        raise ValueError("Journal lost the guitar conversation")
    if model.prompt("1 / 7 + 2 / 7") != "3/7":
        raise ValueError("Language arithmetic failed")
    if model.complete("Once upon a time") != ", there was a little girl named Lily.":
        raise ValueError("Unexpected greedy continuation")
    print(f"Language: {len(model.pages)} stream pages; prompt, chat, block, memory, boundaries, reset, arithmetic and completion passed.")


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
    model = Language()
    verify_sources(model.voice.release, args.solc)
    verify_chat(model.voice)
    print("V1 release SHA-256:", model.voice.release["constructorSha"])
    verify_language_sources(model.release, args.solc)
    verify_language(model)
    print("Language manifest SHA-256:", sha256((LANGUAGE / "release.json").read_bytes()).hexdigest())
