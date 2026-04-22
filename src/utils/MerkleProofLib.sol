// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/// @notice Keccak-256 Merkle proof utilities with sorted-pair node hashing.
/// @dev Leaves are double-hashed by the caller (`keccak256(keccak256(data))`)
///      per spec §3.1 — second-preimage defense against hybrid encodings.
///      This library handles only proof walking and root construction. Pair
///      ordering is by value (smaller sibling first) so proofs carry no
///      left/right path bits, matching the OZ 2022+ convention.
library MerkleProofLib {
    error EmptyLeaves();

    function verify(bytes32[] calldata proof, bytes32 root, bytes32 leaf) internal pure returns (bool) {
        bytes32 computed = leaf;
        uint256 len = proof.length;
        for (uint256 i = 0; i < len; i++) {
            bytes32 sibling = proof[i];
            computed = computed < sibling
                ? keccak256(abi.encodePacked(computed, sibling))
                : keccak256(abi.encodePacked(sibling, computed));
        }
        return computed == root;
    }

    /// @notice Build a Merkle root from pre-hashed leaves. Odd-count level
    ///         propagates the unpaired leaf upward unchanged, matching the
    ///         standard OZ-style construction.
    /// @dev Mutates `leaves` in place (reuses the buffer as the scratch area).
    function computeRoot(bytes32[] memory leaves) internal pure returns (bytes32) {
        uint256 n = leaves.length;
        if (n == 0) revert EmptyLeaves();
        while (n > 1) {
            uint256 j = 0;
            for (uint256 i = 0; i < n; i += 2) {
                if (i + 1 < n) {
                    bytes32 a = leaves[i];
                    bytes32 b = leaves[i + 1];
                    leaves[j] = a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
                } else {
                    leaves[j] = leaves[i];
                }
                j++;
            }
            n = j;
        }
        return leaves[0];
    }
}
