// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

contract ModelPage {
    constructor(bytes memory data) {
        bytes memory code = bytes.concat(hex"00", data);
        assembly ("memory-safe") { return(add(code, 32), mload(code)) }
    }
}

/// Directory code: STOP, router page count, then the packed addresses of
/// all router pages followed by all model pages.
library Weights {
    // Cursors are immediately before a stream. Advancing by 20 then
    // loading a word puts the next packed address in its low 160 bits.
    function split(bytes memory links) internal pure returns (uint256 cursor) {
        assembly ("memory-safe") {
            cursor := add(add(links, 2), mul(and(mload(add(links, 2)), 255), 20))
        }
    }

    function read(bytes memory links, bool cues) internal view returns (bytes memory stream) {
        uint256 middle = split(links);
        uint256 first;
        uint256 end;
        assembly ("memory-safe") {
            first := add(links, 2)
            end := add(links, mload(links))
        }
        return cues ? readRange(first, middle, 1) : readRange(middle, end, 0);
    }

    function readRange(uint256 cursor, uint256 end, uint256 prefix)
        internal view returns (bytes memory stream)
    {
        // Copy once straight into the result. Only cue offsets count a
        // leading STOP. Page sizes and the directory bound the allocation.
        assembly ("memory-safe") {
            stream := mload(0x40)
            let start := add(stream, 32)
            mstore8(start, 0)
            let dst := add(start, prefix)
            for {} lt(cursor, end) {} {
                cursor := add(cursor, 20)
                let source := mload(cursor)
                let size := extcodesize(source)
                if iszero(size) { revert(0, 0) }
                extcodecopy(source, dst, 1, sub(size, 1))
                dst := add(dst, sub(size, 1))
            }
            mstore(stream, sub(dst, start))
            mstore(dst, 0)
            mstore(0x40, and(add(dst, 31), not(31)))
        }
    }
}

abstract contract Pages {
    address public immutable directory;

    constructor(bytes memory links) {
        require(links.length % 20 == 1 && uint8(links[0]) != 0 && uint8(links[0]) < links.length / 20);
        directory = address(new ModelPage(links));
    }

    function chat(string calldata prompt, uint256 context) public view returns (string memory, uint256) {
        bytes memory links = directory.code;
        return respond(bytes(prompt), context, Weights.read(links, true), links);
    }

    function respond(bytes memory prompt, uint256 context, bytes memory router, bytes memory links)
        internal view virtual returns (string memory, uint256);

    function reply(string calldata prompt) external view returns (string memory answer) {
        (answer,) = chat(prompt, 0);
    }
}
