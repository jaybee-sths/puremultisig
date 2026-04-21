// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/// @notice Test-only Merkle tree builder. Mirrors MerkleProofLib's
///         sorted-pair, odd-count-promoting construction so proofs it
///         produces are accepted by the library.
/// @dev Intentionally kept in `test/` and not reused in `src/`: on-chain
///      code reconstructs no proofs, only verifies them.
library MerkleHelper {
    function buildTree(bytes32[] memory leaves) internal pure returns (bytes32[][] memory layers) {
        uint256 n = leaves.length;
        uint256 depth = 1;
        uint256 temp = n;
        while (temp > 1) {
            depth++;
            temp = (temp + 1) / 2;
        }

        layers = new bytes32[][](depth);
        layers[0] = _copy(leaves);
        for (uint256 lvl = 0; layers[lvl].length > 1; lvl++) {
            bytes32[] memory cur = layers[lvl];
            uint256 nextLen = (cur.length + 1) / 2;
            bytes32[] memory next = new bytes32[](nextLen);
            for (uint256 i = 0; i < nextLen; i++) {
                uint256 left = 2 * i;
                uint256 right = left + 1;
                if (right < cur.length) {
                    bytes32 a = cur[left];
                    bytes32 b = cur[right];
                    next[i] = a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
                } else {
                    next[i] = cur[left];
                }
            }
            layers[lvl + 1] = next;
        }
    }

    function root(bytes32[][] memory layers) internal pure returns (bytes32) {
        return layers[layers.length - 1][0];
    }

    function proofFor(bytes32[][] memory layers, uint256 idx) internal pure returns (bytes32[] memory) {
        uint256 depth = layers.length - 1;
        bytes32[] memory tmp = new bytes32[](depth);
        uint256 written = 0;
        for (uint256 lvl = 0; lvl < depth; lvl++) {
            uint256 siblingIdx = idx ^ 1;
            if (siblingIdx < layers[lvl].length) {
                tmp[written++] = layers[lvl][siblingIdx];
            }
            idx /= 2;
        }
        bytes32[] memory out = new bytes32[](written);
        for (uint256 i = 0; i < written; i++) {
            out[i] = tmp[i];
        }
        return out;
    }

    function _copy(bytes32[] memory src) private pure returns (bytes32[] memory dst) {
        dst = new bytes32[](src.length);
        for (uint256 i = 0; i < src.length; i++) {
            dst[i] = src[i];
        }
    }
}
