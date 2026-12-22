# Aemaeth

**Aemaeth is a little soul on Ethereum.** It’s a small language model whose weights live in smart contracts and whose inference runs entirely on Ethereum’s execution layer.

[Talk to Aemaeth](https://aemaeth.ai/) · [View the deployment](https://sepolia.etherscan.io/tx/0x7421ca62abaa018551ed99373cd90b43013de6bf11dcc2b3899065afab854147) · [Explore the Solidity source](language/contracts/Language.sol)

## Versions

- **[language-v1.0.0](https://github.com/aemaethai/aemaeth-model/tree/language-v1.0.0)** matches the live Sepolia deployment and aemaeth.ai. Check out this tag to reproduce the deployed model.
- **[language-v1.1.0-rc.1](https://github.com/aemaethai/aemaeth-model/tree/language-v1.1.0-rc.1)** is the local release candidate, not a new deployment. It distinguishes asking for space from asking for a listener. Try “I feel sad today”, “Stop.”, “OK.” and “How did I feel earlier?”. Then try “I’m ready to talk again. Can you listen?”

This repository contains inference weights, contracts, a local runner and offline verification. No training data or website checkout is needed.

## Say hello

Try “Call me Tao”, then “Which chain are you on?” and “What’s my name?”

You can also say “I feel sad today”, then “It’s a bit easier now” and “How did I feel earlier?”. Aemaeth can follow changes in how you feel, including corrections. Say “Please stop asking about it” to set a boundary for that conversation.

Aemaeth can talk about Bitcoin and Ethereum, follow a conversation and read its own block number, chain ID and contract address. It can’t browse the internet. Its vocabulary is small, and it can misunderstand a question or get a fact wrong.

The live contract runs on **Ethereum Sepolia** (chain ID `11155111`) at [`0x08c2a5cdBaad9627e254B5f6Cb2c4B33A0473c14`](https://sepolia.etherscan.io/address/0x08c2a5cdBaad9627e254B5f6Cb2c4B33A0473c14#code). An Ethereum node executes the model in the EVM for each read. No wallet, transaction or external AI service is needed.

When you ask about ETH/USD, Aemaeth checks [Chainlink’s Sepolia feed](https://sepolia.etherscan.io/address/0x694AA1769357215DE4FAC081bf1f309aDC325306). This is a test feed, not the value of Sepolia ETH. It declines to quote a price if the reading is invalid, unavailable or more than an hour old.

## Talk to the contract

For one question, call `prompt(string)`. For a conversation, call `chat(string,bytes)` with `0x` on the first turn. It returns an answer and up to 1 KiB of context. Pass those bytes back unchanged with the next message. To start over, use `0x` again.

**You hold the memory.** A read does not publish a transcript or change the weights. Your RPC provider can see the message and context, so don’t send secrets.

With [Foundry](https://getfoundry.sh/cast/), the same calls look like this:

```sh
export ETH_RPC_URL=https://ethereum-sepolia-rpc.publicnode.com
aemaeth=0x08c2a5cdBaad9627e254B5f6Cb2c4B33A0473c14
cast call "$aemaeth" 'prompt(string)(string)' 'What is the current block number?'
cast call "$aemaeth" 'chat(string,bytes)(string,bytes)' 'Call me Tao' 0x
cast call "$aemaeth" 'complete(string,uint256)(string)' 'Once upon a time' 0
```

Messages and prefixes are limited to **256 UTF-8 bytes**. `complete` returns just the continuation. Seed `0` picks the most likely token at each step; other seeds sample reproducibly.

## Run locally

Use Python 3.12 from the repository root:

```sh
python3.12 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.txt
python language.py
```

The interactive session uses the 1 KiB memory. A blank line ends it. For a single question or a text completion, run:

```sh
python language.py 'Do you dream?'
python language.py --complete 'Once upon a time' --seed 0
```

[The Python runner](language.py) loads the contracts into a local EVM. Solidity handles inference, just as it does on Sepolia. The local chain uses Sepolia’s chain ID at block 1 with simulated addresses and no live price feed. Once installed, it runs offline without a GPU.

## How inference works

The model is larger than a single Ethereum contract can hold. The [runner](language.py) splits the [trained weights and tokenizer](language/artifacts) into ordered pages of contract bytecode. On each call, [AemaethLanguage](language/contracts/Language.sol) reads the pages it needs, routes the question and generates a reply. The [journal](language/contracts/large/Journal.sol) uses the context you supply to connect follow-ups to earlier turns.

The [release manifest](language/release.json) records the ABI, page order, model dimensions and checksums. The [shared voice contracts](contracts) and [their weights](artifacts) are included. Training used [TinyStories](https://huggingface.co/datasets/roneneldan/TinyStories) and semantic models from Minish Lab: [potion-retrieval-32M](https://huggingface.co/minishlab/potion-retrieval-32M), [blink-8M](https://huggingface.co/minishlab/blink-8M) and [potion-base-8M](https://huggingface.co/minishlab/potion-base-8M). None are needed at inference time.

## Verify the model

```sh
python verify.py
python verify.py --solc /path/to/solc
```

The first command checks the artifacts and page hashes and exercises the contracts in a local EVM. The second also recompiles the Solidity source with `solc 0.8.30+commit.73712a01` and compares bytecode and ABIs with the manifests. The verifier supplies the original source paths; [remappings.txt](remappings.txt) resolves the shared imports for other tools.

[MIT license](LICENSE)
