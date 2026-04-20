// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import {EphemeralMultisigSpend} from "./EphemeralMultisigSpend.sol";
import {MerkleProofLib} from "./lib/MerkleProofLib.sol";

/// @notice View-only deterministic factory for EphemeralMultisigSpend vaults.
/// @dev Spec §4. All functions are `pure`; this library has no storage, no
///      owner, and does NOT call CREATE2. Actual deployment is performed by
///      the caller's transaction (EOA via relayer, BundlerHelper, or ERC-4337
///      initCode). That separation preserves S1 and S5: the library is a
///      deterministic address-prediction utility, not a deploy authority.
library PureMultisigFactory {
    error NotSorted();
    error EmptySigners();

    function computeInitCode(
        address token,
        address to,
        uint256 amount,
        uint256 expiresAt,
        bytes32 signersRoot,
        uint256 threshold
    ) internal pure returns (bytes memory) {
        return abi.encodePacked(
            type(EphemeralMultisigSpend).creationCode,
            abi.encode(token, to, amount, expiresAt, signersRoot, threshold)
        );
    }

    function predictAddress(
        address deployer,
        bytes32 salt,
        bytes memory initCode
    ) internal pure returns (address) {
        return address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(bytes1(0xff), deployer, salt, keccak256(initCode))
                    )
                )
            )
        );
    }

    /// @notice Compute the Merkle root over a strictly-ascending signer set.
    ///         Leaves are double-hashed to defend against second-preimage
    ///         attacks on hybrid tree encodings (spec §3.1 note).
    function computeSignersRoot(address[] memory sortedSigners)
        internal
        pure
        returns (bytes32)
    {
        uint256 n = sortedSigners.length;
        if (n == 0) revert EmptySigners();
        for (uint256 i = 1; i < n; i++) {
            if (sortedSigners[i] <= sortedSigners[i - 1]) revert NotSorted();
        }
        bytes32[] memory leaves = new bytes32[](n);
        for (uint256 i = 0; i < n; i++) {
            leaves[i] = keccak256(bytes.concat(keccak256(abi.encode(sortedSigners[i]))));
        }
        return MerkleProofLib.computeRoot(leaves);
    }
}
