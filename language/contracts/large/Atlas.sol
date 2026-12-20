// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

error InvalidAtlas();

/// The root holds STOP, the cue-page count, a big-endian uint16 total and
/// the directory addresses. Reassemble their packed addresses once per
/// decoder call, not once per token. Weight lookups stay a single EXTCODECOPY.
function catalogue(address root) view returns (bytes memory links) {
    bytes memory index = root.code;
    if (index.length < 24 || index[0] != 0) revert InvalidAtlas();
    uint256 count;
    assembly ("memory-safe") { count := shr(240, mload(add(index, 34))) }
    if (count == 0 || index.length != 4 + 20 * ((count + 1227) / 1228)) revert InvalidAtlas();
    links = new bytes(2 + 20 * count);
    links[1] = index[1];
    for (uint256 offset; offset < count; offset += 1228) {
        address leaf;
        assembly ("memory-safe") { leaf := mload(add(add(index, 24), mul(div(offset, 1228), 20))) }
        uint256 size = 20 * (count - offset > 1228 ? 1228 : count - offset);
        if (leaf.code.length != size + 1) revert InvalidAtlas();
        assembly ("memory-safe") { extcodecopy(leaf, add(add(links, 34), mul(offset, 20)), 1, size) }
    }
}
