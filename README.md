# Aemaeth · Language and V1 Soul

A small conversational language model that runs inside the Ethereum Virtual Machine. The EVM reads the prompt, selects a topic and generates a reply one token at a time. Python starts a local EVM and passes the input and output across the contract boundary. It does not generate the text.

This is the **inference release**: trained weights, tokenizer, router, Solidity source and compiled programs. You can run it locally without a wallet, RPC provider, external AI service or GPU.

## Try it on Sepolia

**Aemaeth Language:** [`0xf087C63a19841532A62bE6A116cDc19C25Ee7b76`](https://sepolia.etherscan.io/address/0xf087C63a19841532A62bE6A116cDc19C25Ee7b76#code) · [Read Contract](https://sepolia.etherscan.io/address/0xf087C63a19841532A62bE6A116cDc19C25Ee7b76#readContract) · [Deployment at block 12,376,769](https://sepolia.etherscan.io/tx/0xdd6c3797de67d48fdc109bd882bfc8dd726953fef7e1f2d7b834a23ad9e8fea1)

Ask a question with [Foundry](https://getfoundry.sh/cast/) or the [Language ABI](language/release.json). These are read-only calls on Ethereum Sepolia (chain ID 11155111). No wallet or ETH required.

```sh
export ETH_RPC_URL=https://ethereum-sepolia-rpc.publicnode.com
language=0xf087C63a19841532A62bE6A116cDc19C25Ee7b76
cast call "$language" 'prompt(string)(string)' 'What block are we in and how much is ETH?'
cast call "$language" 'chat(string,bytes)(string,bytes)' 'Call me Mira' 0x
cast call "$language" 'chat(string,uint256)(string,uint256)' 'Call me Mira' 0
cast call "$language" 'complete(string,uint256)(string)' 'Once upon a time' 0
```

Language reads its chain ID, contract address and block number from the EVM. On Sepolia its ETH/USD quote comes from the [Chainlink test feed](https://sepolia.etherscan.io/address/0x694AA1769357215DE4FAC081bf1f309aDC325306), **not** the market value of test ETH. On mainnet the code selects the mainnet feed. It declines to quote when a price is unavailable, invalid or more than one hour old.

The [previous Language release](https://github.com/aemaethai/aemaeth-model/tree/1216e1bf2d2acb12bc5cf40572ef747f20a17ff6) remains at [its original address](https://sepolia.etherscan.io/address/0x9B512752cA06a236456100b720809881962b67bc#code). Start a new chat when switching releases.

**V1 Soul contract (Ethereum Sepolia testnet):** [`0x1788fb07c3e8eaf230e272bb0be0b209e9cce3c0`](https://sepolia.etherscan.io/address/0x1788fb07c3e8eaf230e272bb0be0b209e9cce3c0#readContract#F4)

Language uses this unchanged V1 contract as its voice. On V1, the one-shot function is `reply`, not `prompt`. You can query `reply` directly on V1's Etherscan **Read Contract** tab.

## Run locally

Use Python 3.12. From the repository root:

```sh
python3.12 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.txt
python language.py "What is gravity?"
python language.py --complete "Once upon a time" --seed 0
python language.py
```

The interactive session uses the 1 KiB journal. Try `Call me Mira`, `What's my name?` and `Forget everything`. Or try `I just put some new strings on an old acoustic guitar that I found.` followed by `Any ideas?`, `Why?` and `Another idea?`. A blank line ends the session. The local EVM uses Sepolia's chain ID at block 1 for reproducibility. Its block number and address are simulated and it has no live price feed.

For V1 alone, run `python run.py "Do you dream?"` or `python run.py`. Both models have limited English vocabularies and can repeat themselves, misunderstand a question or get a fact wrong. V1 can abstain with an empty string; Language asks for clarification instead. Neither runner calls an external model. The website and training pipeline are not included.

## Language inference

[`AemaethLanguage`](language/contracts/Language.sol) supports these read-only calls:

- `prompt(string message) → string answer` — one question with no prior context. Equivalent to taking just the answer from `chat(message, 0)`.
- `chat(string message, bytes context) → (string answer, bytes next)` — start with empty bytes (`0x` on Etherscan or `b""` in Python) and return `next` unchanged on each turn. The journal holds up to 1,024 bytes and supports longer follow-ups.
- `chat(string message, uint256 context) → (string answer, uint256 next)` — start at `0`, then pass `next` back unchanged with the next message. Use a bigint, not a JavaScript `Number`. Try “What is Ethereum?” then “When did it launch?”.
- `complete(string prefix, uint256 seed) → string` — returns only the continuation. Seed zero chooses the most likely next token; other seeds sample reproducibly. The CLI prints the prefix and continuation together.

Each message or prefix is limited to 256 UTF-8 bytes. Keep the same `chat` signature throughout a conversation. The caller holds the context; neither a transcript nor new weights are written to the contract. A public RPC provider sees the message and context, so don't send secrets. The `voice()` and `directory()` getters expose dependencies. `study` is reserved for the journal contract.

The [runner](language.py) checks the V1 fingerprint and reconstructs 2,143 ordered stream pages, the auxiliary data banks, directories and inference contracts from the [Language artifacts](language/artifacts). The [manifest](language/release.json) records the ABI, source units, page order, dimensions and checksums. Language occupies 66,987,217 deployed bytes across 2,754 contracts in addition to V1.

The English decoder learned from [TinyStories](https://huggingface.co/datasets/roneneldan/TinyStories). Semantic training used Minish Lab's [potion-retrieval-32M](https://huggingface.co/minishlab/potion-retrieval-32M), [blink-8M](https://huggingface.co/minishlab/blink-8M) and [potion-base-8M](https://huggingface.co/minishlab/potion-base-8M). You don't need these datasets or teacher models to run inference.

## V1 Soul inference

[`AemaethStudent`](contracts/Student.sol) implements two read-only calls:

- `chat(string prompt, uint256 context) → (string answer, uint256 nextContext)` — start with `0` and pass the returned word to the next call.
- `reply(string prompt) → string` — a single turn with no previous context.

Prompts are limited to **256 UTF-8 bytes**. The decoder reads up to 32 prompt tokens and emits up to 32 tokens. The caller holds the conversation state, including any remembered personal details. It is not encrypted. Never send secrets to a public RPC provider. The model does not update its weights during a conversation.

The [router](contracts/Cues.sol) scores words and word pairs. [Dialogue](contracts/Dialogue.sol) combines those scores with conversation cues and a [compact profile](contracts/Profile.sol). The decoder uses 256 binary channels, gated memory, hard attention every fourth step and a sparse token-history projection. It scores all 1,024 token embeddings at each step. The chain ID, block number, context and prompt can influence the opening. The same inputs at the same block reproduce the same reply.

### ETH/USD

On Ethereum mainnet, `chat("What price is Ethereum?", context)` and `reply("ETH/USD")` read [Chainlink’s ETH/USD feed](https://data.chain.link/feeds/ethereum/mainnet/eth-usd) at the queried block. The [price reader](contracts/EtherPrice.sol) reports the USD reference price of **one ETH** rounded to cents and the feed's UTC update time. It leaves conversation context unchanged. Use `eth_call` for a read without a signature or transaction fee.

The contract uses the fixed mainnet proxy `0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419`. If the feed is unavailable, invalid, or older than one hour, the Soul declines to quote. The offline runner and other chains do not provide a live price. This is not an exchange rate guarantee, a forecast, or a gas fee estimate.

## V1 release files

| File | Contents |
| --- | --- |
| [weights.bin](artifacts/weights.bin) | 256 KiB of packed binary weights. In order: 1,024 embeddings, 1,024 write gates, 256 projection rows and 5,888 residual rows. Each row is a big-endian 256-bit word. |
| [tokenizer.bin](artifacts/tokenizer.bin) | Opening preferences, prefix lookup tables and token pieces. |
| [router.bin](artifacts/router.bin) | Topic scores, contextual associations, routing rules and continuations. |
| [deployment.bin](artifacts/deployment.bin) | Entry creation code, without constructor arguments. |
| [preview.bin](artifacts/preview.bin) | Creation code for read-only simulation. |
| [release.json](release.json) | ABI, dimensions, compiler, source and artifact hashes, page order, gas estimates and release fingerprint. |

The decoder has 2,069,504 active binary parameters. The packed file also holds reserved rows. Training started from random initialization using the Bitcoin and Ethereum whitepapers, conversations, history and teaching examples. The manifest identifies the paper editions. The training examples and PDFs are not redistributed here.

The raw weights, tokenizer and router are the reference model. For deployment, [router.py](router.py) packs repeated votes, association edges and sparse rule masks. [decoder.py](decoder.py) stores binary rows using references and the exact bits that differ, and packs the tokenizer. The EVM reads these compact pages directly. Nothing is pruned or fetched from an external data source.

[run.py](run.py) reconstructs the deployment locally. Split `pack_router(router)` and `pack_decoder(weights, tokenizer)` **separately** into chunks of at most 24,575 bytes. Prefix each with `0x00` (STOP), router pages first. The constructor takes a `bytes` directory: a one-byte router page count followed by the ordered 20-byte page addresses. The entry creates its own directory and neural engine. Use the page hashes and bytecode from the same release; a different packing changes the fingerprint.

## Verify offline

```sh
python verify.py
python verify.py --solc /path/to/solc
```

The first command checks both releases' files and page hashes, then exercises their public functions in the EVM. The second also rebuilds the Solidity programs with **solc 0.8.30+commit.73712a01**, Cancun, via IR, optimizer enabled with one run and `metadata.appendCBOR` disabled. It compares creation bytecode, runtime hashes and ABI against each manifest. Neither command retrains the models.

The Language build uses the original source-unit names `v2/language/` for [Language contracts](language/contracts) and `model/contracts/` for the [shared V1 sources](contracts). The verifier supplies these names to the compiler. For other Solidity tools, [remappings.txt](remappings.txt) resolves the shared imports.

`constructorSha` identifies V1. It is SHA-256 over the binary SHA-256 digests of the deployment and preview programs, the one-byte router page count and the ordered binary SHA-256 digests of every STOP-prefixed page. Compare this fingerprint against a trusted release before using a deployment. These checks are not a security audit.

[MIT license](LICENSE)
