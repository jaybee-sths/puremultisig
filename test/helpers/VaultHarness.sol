// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Vm } from "forge-std/Vm.sol";
import { EphemeralMultisigSpend } from "../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";
import { MerkleHelper } from "./MerkleHelper.sol";

/// @notice Shared test plumbing: signer set generation, intent digest
///         recomputation, signature + proof production.
/// @dev `vm.sign` returns (v, r, s); SigLib expects 65-byte `r||s||v` with
///      `v ∈ {27, 28}` and low-`s`. Forge's cheatcode already produces the
///      canonical low-`s` form.
library VaultHarness {
    bytes32 internal constant INTENT_TYPEHASH = keccak256(
        "Intent(address token,address to,uint256 amount,uint256 expiresAt,bytes32 signersRoot,uint256 threshold)"
    );
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    struct Signer {
        uint256 pk;
        address addr;
    }

    struct Intent {
        address token;
        address to;
        uint256 amount;
        uint256 expiresAt;
        bytes32 signersRoot;
        uint256 threshold;
    }

    function makeSigners(Vm vm, uint256 count) internal pure returns (Signer[] memory signers) {
        signers = new Signer[](count);
        for (uint256 i = 0; i < count; i++) {
            uint256 pk = uint256(keccak256(abi.encode("puremultisig.signer", i + 1)));
            signers[i] = Signer({ pk: pk, addr: vm.addr(pk) });
        }
        _sortByAddress(signers);
    }

    function signerAddresses(Signer[] memory signers) internal pure returns (address[] memory out) {
        out = new address[](signers.length);
        for (uint256 i = 0; i < signers.length; i++) {
            out[i] = signers[i].addr;
        }
    }

    function computeDomainSeparator(uint256 chainId, address vault) internal pure returns (bytes32) {
        return keccak256(abi.encode(EIP712_DOMAIN_TYPEHASH, keccak256("PureMultisig"), keccak256("1"), chainId, vault));
    }

    function digest(Intent memory intent, bytes32 domainSeparator) internal pure returns (bytes32) {
        bytes32 structHash = keccak256(
            abi.encode(
                INTENT_TYPEHASH,
                intent.token,
                intent.to,
                intent.amount,
                intent.expiresAt,
                intent.signersRoot,
                intent.threshold
            )
        );
        return keccak256(abi.encodePacked(bytes2(0x1901), domainSeparator, structHash));
    }

    function sign(Vm vm, uint256 pk, bytes32 d) internal pure returns (bytes memory sig) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, d);
        sig = abi.encodePacked(r, s, v);
    }

    function leafFor(address signer) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(signer))));
    }

    function leavesFor(Signer[] memory signers) internal pure returns (bytes32[] memory leaves) {
        leaves = new bytes32[](signers.length);
        for (uint256 i = 0; i < signers.length; i++) {
            leaves[i] = leafFor(signers[i].addr);
        }
    }

    /// @notice Deploy a vault with the given intent. Sets signersRoot to the
    ///         root over `signers`. Threshold is taken from `intent.threshold`.
    function deployVault(
        Signer[] memory signers,
        Intent memory intent
    )
        internal
        returns (EphemeralMultisigSpend vault, bytes32 signersRoot)
    {
        bytes32[] memory leaves = leavesFor(signers);
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        signersRoot = MerkleHelper.root(layers);
        intent.signersRoot = signersRoot;

        vault = new EphemeralMultisigSpend(
            intent.token, intent.to, intent.amount, intent.expiresAt, signersRoot, intent.threshold
        );
    }

    /// @notice Produce sigs + proofs for signers[0..threshold) against a
    ///         vault's digest. Returns calldata-compatible arrays.
    function signWithFirstM(
        Vm vm,
        Signer[] memory signers,
        Intent memory intent,
        bytes32 domainSeparator
    )
        internal
        pure
        returns (bytes[] memory sigs, bytes32[][] memory proofs)
    {
        bytes32[] memory leaves = leavesFor(signers);
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);

        bytes32 d = digest(intent, domainSeparator);
        uint256 m = intent.threshold;
        sigs = new bytes[](m);
        proofs = new bytes32[][](m);
        for (uint256 i = 0; i < m; i++) {
            sigs[i] = sign(vm, signers[i].pk, d);
            proofs[i] = MerkleHelper.proofFor(layers, i);
        }
    }

    function _sortByAddress(Signer[] memory a) private pure {
        uint256 n = a.length;
        for (uint256 i = 1; i < n; i++) {
            Signer memory key = a[i];
            uint256 j = i;
            while (j > 0 && a[j - 1].addr > key.addr) {
                a[j] = a[j - 1];
                unchecked {
                    j--;
                }
            }
            a[j] = key;
        }
    }
}
