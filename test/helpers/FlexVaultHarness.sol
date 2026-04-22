// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Vm } from "forge-std/Vm.sol";
import { FlexibleMultisigSpend } from "../../src/vaults/flex/FlexibleMultisigSpend.sol";
import { MerkleHelper } from "./MerkleHelper.sol";
import { VaultHarness } from "./VaultHarness.sol";

/// @notice Flex-family analogue of `VaultHarness`. Reuses the v1 harness for
///         signer generation and common helpers; adds flex-specific digest
///         and deployment plumbing.
/// @dev Kept separate from `VaultHarness` to leave the v1 harness unchanged.
///      Common concerns may be refactored into a shared base later — that is
///      deferred per `docs/flex-implementation-plan.md` §8.
library FlexVaultHarness {
    // Same INTENT_TYPEHASH as v1: `to` is still a field in the typed struct,
    // just supplied at spend time rather than construction time.
    bytes32 internal constant INTENT_TYPEHASH = keccak256(
        "Intent(address token,address to,uint256 amount,uint256 expiresAt,bytes32 signersRoot,uint256 threshold)"
    );

    /// @notice Compute the flex intent digest for a specific `to`. Unlike v1,
    ///         flex digest depends on a runtime `to` argument rather than a
    ///         `to` baked into the `Intent` struct at construction.
    function digest(
        VaultHarness.Intent memory intent,
        address to,
        bytes32 domainSeparator
    )
        internal
        pure
        returns (bytes32)
    {
        bytes32 structHash = keccak256(
            abi.encode(
                INTENT_TYPEHASH, intent.token, to, intent.amount, intent.expiresAt, intent.signersRoot, intent.threshold
            )
        );
        return keccak256(abi.encodePacked(bytes2(0x1901), domainSeparator, structHash));
    }

    /// @notice Deploy a flex vault with the given intent. `intent.to` is
    ///         ignored (flex does not bake `to` into the vault); it is used
    ///         only by callers as the `to` they will later sign for and pass
    ///         to `spend`.
    function deployVault(
        VaultHarness.Signer[] memory signers,
        VaultHarness.Intent memory intent
    )
        internal
        returns (FlexibleMultisigSpend vault, bytes32 signersRoot)
    {
        bytes32[] memory leaves = VaultHarness.leavesFor(signers);
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        signersRoot = MerkleHelper.root(layers);
        intent.signersRoot = signersRoot;

        vault = new FlexibleMultisigSpend(intent.token, intent.amount, intent.expiresAt, signersRoot, intent.threshold);
    }

    /// @notice Produce sigs + proofs for signers[0..threshold) against the
    ///         flex digest bound to `to`.
    function signWithFirstM(
        Vm vm,
        VaultHarness.Signer[] memory signers,
        VaultHarness.Intent memory intent,
        address to,
        bytes32 domainSeparator
    )
        internal
        pure
        returns (bytes[] memory sigs, bytes32[][] memory proofs)
    {
        bytes32[] memory leaves = VaultHarness.leavesFor(signers);
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);

        bytes32 d = digest(intent, to, domainSeparator);
        uint256 m = intent.threshold;
        sigs = new bytes[](m);
        proofs = new bytes32[][](m);
        for (uint256 i = 0; i < m; i++) {
            sigs[i] = VaultHarness.sign(vm, signers[i].pk, d);
            proofs[i] = MerkleHelper.proofFor(layers, i);
        }
    }
}
