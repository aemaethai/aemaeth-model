// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Experts} from "../Experts.sol";
import {Arithmetic} from "../Arithmetic.sol";
import {EtherPrice} from "./EtherPrice.sol";

/// The entry calls this expert directly. Its caller is the model, not the
/// user's wallet. Nothing about the deployment is learned from training text.
contract LiveExperts is Experts {
    constructor(bytes memory links) Experts(links) {}

    enum Subject { None, Network, Price, Block, Clock, Fee, Balance, Address, ClockSource }

    uint256 private constant SELF = 1;
    uint256 private constant NETWORK = 2;
    uint256 private constant LOCATION = 4;
    uint256 private constant ADDRESS = 8;
    uint256 private constant BLOCK = 16;
    uint256 private constant HEIGHT = 32;
    uint256 private constant NOW = 64;
    uint256 private constant ID = 128;
    uint256 private constant HERE = 256;
    uint256 private constant MAINNET = 512;
    uint256 private constant SEPOLIA = 1024;
    uint256 private constant CONTRACT = 2048;
    uint256 private constant ETH = 4096;
    uint256 private constant PRICE = 8192;
    uint256 private constant MUCH = 16384;
    uint256 private constant PRESENT = 32768;
    uint256 private constant UNIT = 65536;
    uint256 private constant ARTICLE = 131072;
    uint256 private constant ON = 262144;
    uint256 private constant WHERE = 524288;
    uint256 private constant HOW = 1048576;
    uint256 private constant TESTNET = 2097152;
    uint256 private constant CLOCK = 1 << 22;
    uint256 private constant BASE = 1 << 23;
    uint256 private constant FEE = 1 << 24;
    uint256 private constant BALANCE = 1 << 25;
    uint256 private constant HOLD = 1 << 26;
    uint256 private constant GAS = 1 << 27;
    uint256 private constant LIMIT = 1 << 28;
    uint256 private constant STATUS = 1 << 29;
    uint256 private constant WHO = 1 << 30;
    uint256 private constant SEE = 1 << 31;
    uint256 private constant AWARE = 1 << 32;
    uint256 private constant STAMP = 1 << 33;
    uint256 private constant JOIN = 1 << 34;
    uint256 private constant NEED_ETH = 1 << 35;

    // Only complete, present-tense requests. Unknown words, other assets,
    // dates, quantities and extra properties must not silently become prices.
    function request(bytes calldata text) private pure returns (uint256 flags) {
        bytes16 w;
        uint256 n;
        for (uint256 i; i <= text.length; ++i) {
            uint8 c = i == text.length ? 0 : uint8(text[i]);
            if (c >= 65 && c <= 90) c += 32;
            if ((c >= 97 && c <= 122) || (c >= 48 && c <= 57)) {
                if (n == 16) return 0;
                w |= bytes16(bytes1(c)) >> (8 * n++);
                continue;
            }
            if (n == 0) continue;
            // A unit belongs to the quote, never a historical block selector.
            if (w == "eth" || w == "ether" || w == "ethereum") flags = (flags | ETH) & ~NEED_ETH;
            else if (w == "ethusd") flags = (flags | ETH | PRICE) & ~NEED_ETH;
            else if (flags & NEED_ETH != 0) return 0;
            else if (w == "you" || w == "your" || w == "aemaeth" || w == "model") flags |= SELF;
            else if (w == "chain" || w == "network" || w == "blockchain") flags |= NETWORK;
            else if (w == "mainnet") flags |= NETWORK | MAINNET;
            else if (w == "sepolia") flags |= NETWORK | SEPOLIA;
            else if (w == "testnet") flags |= NETWORK | TESTNET;
            else if (w == "live" || w == "deployed" || w == "running" || w == "run" || w == "reside" ||
                     w == "hosted" || w == "based" || w == "operate" || w == "living" || w == "home" ||
                     w == "exist" || w == "residing" || w == "located") flags |= LOCATION;
            else if (w == "where") flags |= WHERE;
            else if (w == "time" || w == "date" || w == "clock") flags |= CLOCK;
            else if (w == "timestamp") flags |= CLOCK | STAMP;
            else if (w == "aware" || w == "selfaware") flags |= AWARE;
            else if (w == "fee") flags |= FEE;
            else if (w == "base") flags |= BASE;
            else if (w == "basefee") flags |= BASE | FEE;
            else if (w == "gas") flags |= GAS;
            else if (w == "limit") flags |= LIMIT;
            else if (w == "gaslimit") flags |= GAS | LIMIT;
            else if (w == "balance") flags |= BALANCE;
            else if (w == "hold" || w == "have" || w == "own" || w == "holding") flags |= HOLD;
            else if (w == "status" || w == "surroundings" || w == "environment" || w == "snapshot") flags |= STATUS;
            else if (w == "who") flags |= WHO;
            else if (w == "see" || w == "observe" || w == "sense" || w == "perceive" || w == "read") flags |= SEE;
            else if (w == "address") flags |= ADDRESS;
            else if (w == "contract") flags |= CONTRACT;
            else if (w == "block") flags |= BLOCK;
            else if (w == "height" || w == "number") flags |= HEIGHT;
            else if (w == "current" || w == "currently" || w == "latest" || w == "now") flags |= NOW;
            else if (w == "id" || w == "identifier") flags |= ID;
            else if (w == "chainid") flags |= NETWORK | ID;
            else if (w == "this" || w == "we" || w == "here") flags |= HERE;
            else if (w == "and") flags |= JOIN;
            else if (w == "price" || w == "worth" || w == "usd" || w == "quote" || w == "cost" || w == "rate" ||
                     w == "value" || w == "dollars" || w == "dollar" || w == "trading") flags |= PRICE;
            else if (w == "much") flags |= MUCH;
            else if (w == "how") flags |= HOW;
            else if (w == "is" || w == "s" || w == "whats") flags |= PRESENT;
            else if (w == "a" || w == "an") flags |= ARTICLE;
            else if (w == "on") flags |= ON;
            else if (w == "1" || w == "one") {
                if (flags & UNIT != 0) return 0;
                flags |= UNIT | NEED_ETH;
            } else if (w != "what" && w != "which" && w != "using" && w != "use" && w != "today" &&
                     w != "are" && w != "do" && w != "does" && w != "the" && w != "smart" && w != "it" &&
                     w != "in" && w != "at" && w != "of" && w != "or" && w != "right" && w != "please" &&
                     w != "can" && w != "could" && w != "tell" && w != "show" && w != "me" && w != "give" &&
                     w != "get" && w != "fetch" && w != "check" && w != "us" && w != "to" &&
                     w != "for" && w != "from" && w != "spot" && w != "chainlink" && w != "market" &&
                     w != "know" && w != "name" && w != "hey" && w != "hi" && w != "hello" &&
                     w != "but" && w != "no" && w != "re" &&
                     w != "onchain" && w != "inside" && w != "around" && w != "describe" && w != "little" &&
                     w != "soul" && w != "utc" && w != "native" && w != "about" && w != "actually" &&
                     w != "self" && w != "yourself" && w != "exactly") return 0;
            n = 0;
            w = 0;
        }
        if (flags & NEED_ETH != 0) return 0;
    }

    function network() private view returns (string memory) {
        if (block.chainid == 1) return "Ethereum mainnet";
        if (block.chainid == 11155111) return "Ethereum Sepolia testnet";
        return "EVM";
    }

    function identity() public view returns (string memory) {
        return string.concat("I run on ", network(), " (chain ID ", EtherPrice.digits(block.chainid, 1), ").");
    }

    function size(uint32 parameters, uint16 topics, uint16 vocabulary) external pure returns (string memory) {
        return string.concat("My language decoder has ", EtherPrice.digits(parameters, 1),
            " active one-bit weights. I have ", EtherPrice.digits(topics, 1),
            " lessons and a vocabulary of ", EtherPrice.digits(vocabulary, 1), " tokens.");
    }

    function entryAddress() private view returns (string memory) {
        bytes memory out = new bytes(42);
        out[0] = '0';
        out[1] = 'x';
        uint160 value = uint160(msg.sender);
        for (uint256 i = 42; i > 2;) {
            out[--i] = bytes16("0123456789abcdef")[value & 15];
            value >>= 4;
        }
        return string(out);
    }

    function localOnly() private view returns (string memory, Subject) {
        return (string.concat(identity(), " I can only inspect my own chain here."), Subject.Network);
    }

    function currentBlock() private view returns (string memory) {
        return string.concat(identity(), " The current block number is ", EtherPrice.digits(block.number, 1), ".");
    }

    function withPrice(string memory context) private view returns (string memory) {
        string memory label = block.chainid == 11155111 ? " On the test feed (not the value of test ETH): " : " ";
        return string.concat(context, label, EtherPrice.answer());
    }

    function snapshot(uint256 f, bool remote) private view returns (string memory, Subject) {
        if (remote) return localOnly();
        if (f & (STATUS | AWARE) != 0 && f & (SELF | HERE) != 0) {
            string memory here = string.concat(
                f & AWARE != 0 ? "I'm Aemaeth, a little soul in code, not a conscious being. " : "", identity(),
                " Your call reached me in block ", EtherPrice.digits(block.number, 1),
                " at ", EtherPrice.timestamp(block.timestamp), ". My contract is ", entryAddress(), ".");
            return (f & NOW != 0 ? withPrice(here) : here, Subject.Network);
        }
        if (f & BALANCE != 0 && (f & SELF != 0 || f & (HERE | CONTRACT) == (HERE | CONTRACT))) {
            string memory unit = block.chainid == 1 ? " ETH" : block.chainid == 11155111 ? " test ETH" : " native units";
            string memory amount = block.chainid == 1 || block.chainid == 11155111
                ? string.concat(EtherPrice.digits(msg.sender.balance / 1 ether, 1), ".",
                                EtherPrice.digits(msg.sender.balance % 1 ether, 18))
                : EtherPrice.digits(msg.sender.balance, 1);
            return (string.concat(identity(), " My contract balance is ", amount, unit, ". Please don't send me funds."),
                    Subject.Balance);
        }
        if (f & CLOCK != 0 && f & ARTICLE == 0 &&
            (f & (SELF | HERE | NOW | STAMP) != 0 || f & (PRESENT | BLOCK) == PRESENT)) {
            return (string.concat(identity(), " The timestamp of block ", EtherPrice.digits(block.number, 1),
                                  " is ", EtherPrice.timestamp(block.timestamp), "."), Subject.Clock);
        }
        if (f & (BASE | FEE) == (BASE | FEE) && f & (NOW | HERE | BLOCK | SELF) != 0) {
            return (string.concat(identity(), " This block's base fee is ", EtherPrice.digits(block.basefee, 1),
                                  " wei per gas, before any priority fee."), Subject.Fee);
        }
        if (f & (GAS | LIMIT | BLOCK) == (GAS | LIMIT | BLOCK) && f & (NOW | HERE) != 0) {
            return (string.concat(identity(), " The block gas limit is ", EtherPrice.digits(block.gaslimit, 1),
                                  ". That isn't the limit for a single call."), Subject.Block);
        }
        return ("", Subject.None);
    }

    function observe(bytes calldata text) external view returns (string memory, Subject) {
        uint256 f = request(text);
        bool remote = (f & MAINNET != 0 && block.chainid != 1) ||
                      (f & (SEPOLIA | TESTNET) != 0 && block.chainid != 11155111);
        if (f & (SELF | MUCH | ETH | HOLD) == (SELF | MUCH | ETH | HOLD) && f & PRICE == 0) f |= BALANCE;
        if (f & (SELF | SEE) == (SELF | SEE) && f & (BALANCE | PRICE | MUCH | CLOCK | BLOCK | ADDRESS | FEE | GAS | ID) == 0)
            f |= STATUS;
        if (f & (AWARE | SELF) == (AWARE | SELF) && f & (PRICE | MUCH) == 0) return snapshot(f, remote);
        if (f & (HOW | SELF | CLOCK) == (HOW | SELF | CLOCK) && f & (MUCH | PRICE | BALANCE) == 0)
            return ("", Subject.ClockSource);
        if (f & (CLOCK | GAS | BASE | FEE | BALANCE | STATUS | LIMIT) != 0) {
            if (f & PRICE == 0 && (f & HOW == 0 || f & (MUCH | BALANCE) == (MUCH | BALANCE)))
                return snapshot(f, remote);
            return ("", Subject.None);
        }
        // Require two requests or an explicit height, not e.g. "how much ETH is in this block?"
        if (f & ETH != 0 && (f & PRICE != 0 || f & (MUCH | PRESENT) == (MUCH | PRESENT)) &&
            f & (WHERE | ADDRESS | CONTRACT) == 0 && (f & HOW == 0 || f & MUCH != 0) &&
            (f & BLOCK == 0 ? f & (HEIGHT | ID) == 0 :
                (f & JOIN != 0 && (f & ARTICLE == 0 || f & (NOW | HERE) != 0)) ||
                f & (HEIGHT | ARTICLE | MUCH | ID) == HEIGHT)) {
            if (remote) return localOnly();
            return (withPrice(f & BLOCK != 0 ? currentBlock() : identity()), Subject.Price);
        }
        // Questions about how I know something belong to the learned lessons.
        if (f & (HOW | PRICE | MUCH | UNIT) == 0) {
            if (f & BLOCK != 0 && f & (HEIGHT | NOW | HERE | SELF) != 0 && f & (ADDRESS | ARTICLE) == 0) {
                if (remote) return localOnly();
                return (currentBlock(), Subject.Block);
            }
            if (f & ADDRESS != 0 && (f & SELF != 0 || f & (HERE | CONTRACT) == (HERE | CONTRACT))) {
                if (remote) return localOnly();
                return (string.concat(identity(), " My contract address is ", entryAddress(), "."), Subject.Address);
            }
            if (f & (WHO | SELF | NETWORK) == (WHO | SELF | NETWORK))
                return (string.concat("I'm Aemaeth, a little soul on Ethereum. ", identity()), Subject.Network);
            if (remote && f & (SELF | ON) == (SELF | ON) && f & (MAINNET | SEPOLIA) != (MAINNET | SEPOLIA))
                return (string.concat("I see something different from here. ", identity(),
                    " Could we be looking at different networks?"), Subject.Network);
            if ((f & SELF != 0 && (f & (NETWORK | LOCATION | WHERE) != 0 || f & (ETH | ON) == (ETH | ON))) ||
                (f & NETWORK != 0 && (f & (HERE | NOW) != 0 || f & (ID | ARTICLE) == ID)) ||
                f & (MAINNET | SEPOLIA) == (MAINNET | SEPOLIA)) return (identity(), Subject.Network);
        }
        return (Arithmetic.solve(text), Subject.None);
    }
}
