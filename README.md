# Aemaeth · V1 Soul

A small conversational language model that runs inside the Ethereum Virtual Machine. The EVM reads the prompt, selects a topic and generates a reply one token at a time. Python starts a local EVM and passes the input and output across the contract boundary. It does not generate the text.

This is the **inference release**: trained weights, tokenizer, router, Solidity source and compiled programs. You can run it locally without a wallet, RPC provider, external AI service or GPU.

## Try it on Sepolia

**V1 Soul contract (Ethereum Sepolia testnet):** [`0x1788fb07c3e8eaf230e272bb0be0b209e9cce3c0`](https://sepolia.etherscan.io/address/0x1788fb07c3e8eaf230e272bb0be0b209e9cce3c0#readContract#F4)

Open the contract on Etherscan, enter `Do you dream?` in the `reply` prompt and click **Query**. This read-only call requires no wallet or gas fee.

## Run locally

Use Python 3.12. From the repository root:

```sh
python3.12 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.txt
python run.py "Do you dream?"
python run.py
```

In an interactive session, try `Call me Mira`, `What's my name?` and `Forget everything`. A blank line ends the session. The runner fixes the chain ID and block number for reproducibility. A block mentioned in a local reply is not a live network reading.

The Soul has a narrow English vocabulary. It can repeat itself, misunderstand a question or get a fact wrong. An empty contract reply means the Soul abstained; the runner prints `[Soul abstained]`. There is no fallback model. The history reader, blockchain tools, website and training pipeline are not part of this release.

## Inference

[`AemaethStudent`](contracts/Student.sol) implements two read-only calls:

- `chat(string prompt, uint256 context) → (string answer, uint256 nextContext)` — start with `0` and pass the returned word to the next call.
- `reply(string prompt) → string` — a single turn with no previous context.

Prompts are limited to **256 UTF-8 bytes**. The decoder reads up to 32 prompt tokens and emits up to 32 tokens. The caller holds the conversation state, including any remembered personal details. It is not encrypted. Never send secrets to a public RPC provider. The model does not update its weights during a conversation.

The [router](contracts/Cues.sol) scores words and word pairs. [Dialogue](contracts/Dialogue.sol) combines those scores with conversation cues and a [compact profile](contracts/Profile.sol). The decoder uses 256 binary channels, gated memory, hard attention every fourth step and a sparse token-history projection. It scores all 1,024 token embeddings at each step. The chain ID, block number, context and prompt can influence the opening. The same inputs at the same block reproduce the same reply.

### ETH/USD

On Ethereum mainnet, `chat("What price is Ethereum?", context)` and `reply("ETH/USD")` read [Chainlink’s ETH/USD feed](https://data.chain.link/feeds/ethereum/mainnet/eth-usd) at the queried block. The [price reader](contracts/EtherPrice.sol) reports the USD reference price of **one ETH** rounded to cents and the feed's UTC update time. It leaves conversation context unchanged. Use `eth_call` for a read without a signature or transaction fee.

The contract uses the fixed mainnet proxy `0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419`. If the feed is unavailable, invalid, or older than one hour, the Soul declines to quote. The offline runner and other chains do not provide a live price. This is not an exchange rate guarantee, a forecast, or a gas fee estimate.

## Release files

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

The first command verifies the files and page hashes, then exercises identity, abstention, recall and reset in the EVM. The second also rebuilds the Solidity programs with **solc 0.8.30+commit.73712a01**, Cancun, via IR, optimizer enabled with one run and `metadata.appendCBOR` disabled. It compares creation bytecode, runtime hashes and ABI against the manifest. Neither command retrains the model.

`constructorSha` identifies this release. It is SHA-256 over the binary SHA-256 digests of the deployment and preview programs, the one-byte router page count and the ordered binary SHA-256 digests of every STOP-prefixed page. Compare this fingerprint against a trusted release before using a deployment. These checks are not a security audit.

[MIT license](LICENSE)
