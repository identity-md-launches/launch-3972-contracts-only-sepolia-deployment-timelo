// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Test-only Merkle tree builder using the sorted-pair keccak256 that OpenZeppelin's MerkleProof verifies.
/// A node without a sibling is carried up to the next level unchanged.
library MerkleTreeLib {
    function hashPair(bytes32 a, bytes32 b) internal pure returns (bytes32) {
        return a < b ? keccak256(abi.encode(a, b)) : keccak256(abi.encode(b, a));
    }

    function root(bytes32[] memory leaves) internal pure returns (bytes32) {
        require(leaves.length > 0, "MerkleTreeLib: no leaves");
        bytes32[] memory level = _copy(leaves);
        uint256 n = level.length;
        while (n > 1) {
            n = _reduce(level, n);
        }
        return level[0];
    }

    function proof(bytes32[] memory leaves, uint256 position) internal pure returns (bytes32[] memory out) {
        require(position < leaves.length, "MerkleTreeLib: no such leaf");
        bytes32[] memory level = _copy(leaves);
        bytes32[] memory path = new bytes32[](256);
        uint256 count;
        uint256 n = level.length;
        while (n > 1) {
            uint256 sibling = position ^ 1;
            if (sibling < n) path[count++] = level[sibling];
            n = _reduce(level, n);
            position >>= 1;
        }
        out = new bytes32[](count);
        for (uint256 i; i < count; ++i) {
            out[i] = path[i];
        }
    }

    /// @dev Overwrites the first ceil(n / 2) entries of `level` with the next level up and returns its size.
    function _reduce(bytes32[] memory level, uint256 n) private pure returns (uint256 m) {
        m = (n + 1) / 2;
        for (uint256 i; i < m; ++i) {
            level[i] = 2 * i + 1 < n ? hashPair(level[2 * i], level[2 * i + 1]) : level[2 * i];
        }
    }

    function _copy(bytes32[] memory input) private pure returns (bytes32[] memory out) {
        out = new bytes32[](input.length);
        for (uint256 i; i < input.length; ++i) {
            out[i] = input[i];
        }
    }
}
