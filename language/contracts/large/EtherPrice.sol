// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// Ethereum mainnet and Sepolia's standard Chainlink ETH/USD proxy (8 decimals, 1 hour heartbeat).
/// https://data.chain.link/feeds/ethereum/mainnet/eth-usd
library EtherPrice {
    address private constant FEED = 0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419;

    // Bound both the gas forwarded and the return buffer. A missing or upgraded
    // feed with an incompatible ABI must not break chat or yield a made-up price.
    function latest() private view returns (uint256 cents, uint256 updated) {
        address feed = block.chainid == 1 ? FEED : 0x694AA1769357215DE4FAC081bf1f309aDC325306;
        assembly ("memory-safe") {
            let p := mload(0x40)
            mstore(0, 0x313ce567) // decimals()
            let ok := staticcall(50000, feed, 28, 4, p, 32)
            if and(ok, and(eq(returndatasize(), 32), eq(mload(p), 8))) {
                mstore(0, 0xfeaf968c) // latestRoundData()
                ok := staticcall(150000, feed, 28, 4, p, 160)
                if and(ok, eq(returndatasize(), 160)) {
                    let id := mload(p)
                    let value := mload(add(p, 32))
                    let time := mload(add(p, 96))
                    let round := mload(add(p, 128))
                    let valid := and(and(gt(id, 0), iszero(shr(80, round))), iszero(lt(round, id)))
                    if and(valid, and(sgt(value, 0), iszero(gt(mload(add(p, 64)), time)))) {
                        cents := div(add(value, 500000), 1000000)
                        updated := time
                    }
                }
            }
        }
    }

    function digits(uint256 value, uint256 width) internal pure returns (string memory) {
        uint256 n = width;
        uint256 limit = 10 ** width;
        for (uint256 v = value; v >= limit; v /= 10) ++n;
        bytes memory out = new bytes(n);
        while (n != 0) {
            out[--n] = bytes1(uint8(48 + value % 10));
            value /= 10;
        }
        return string(out);
    }

    function timestamp(uint256 time) internal pure returns (string memory) {
        // Gregorian civil date from Unix days, using March-based 400-year eras.
        unchecked {
            uint256 day = time / 1 days + 719468;
            uint256 era = day / 146097;
            day %= 146097;
            uint256 y = (day - day / 1460 + day / 36524 - day / 146096) / 365;
            day -= 365 * y + y / 4 - y / 100;
            uint256 m = (5 * day + 2) / 153;
            day -= (153 * m + 2) / 5;
            y += 400 * era + (m >= 10 ? 1 : 0);
            m = m < 10 ? m + 3 : m - 9;
            return string.concat(digits(y, 4), "-", digits(m, 2), "-", digits(day + 1, 2), " ",
                digits(time / 3600 % 24, 2), ":", digits(time / 60 % 60, 2), ":", digits(time % 60, 2), " UTC");
        }
    }

    function answer() internal view returns (string memory) {
        if (block.chainid != 1 && block.chainid != 11155111)
            return "I can only check the Chainlink ETH/USD price on Ethereum mainnet or Sepolia.";
        (uint256 cents, uint256 updated) = latest();
        if (cents == 0 || updated == 0 || updated > block.timestamp)
            return "I couldn't verify a Chainlink ETH/USD price at this block.";
        if (block.timestamp - updated > 1 hours)
            return "The Chainlink ETH/USD price is more than an hour old. I don't have a fresh quote.";
        return string.concat("1 ETH = $", digits(cents / 100, 1), ".", digits(cents % 100, 2),
            " USD. Chainlink updated this price on ", timestamp(updated), ".");
    }
}
