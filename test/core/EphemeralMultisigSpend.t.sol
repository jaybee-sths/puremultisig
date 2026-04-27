// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Test } from "forge-std/Test.sol";
import { EphemeralMultisigSpend } from "../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";
import { SigLib } from "../../src/utils/SigLib.sol";
import { MerkleHelper } from "../helpers/MerkleHelper.sol";
import { ERC20Mock } from "../helpers/ERC20Mock.sol";
import { VaultHarness } from "../helpers/VaultHarness.sol";

contract EphemeralMultisigSpendTest is Test {
    using VaultHarness for VaultHarness.Intent;

    address internal constant TO = address(0xB0B);
    uint256 internal constant M = 2;
    uint256 internal constant N = 5;

    VaultHarness.Signer[] internal signers;

    function setUp() public {
        VaultHarness.Signer[] memory s = VaultHarness.makeSigners(vm, N);
        for (uint256 i = 0; i < N; i++) {
            signers.push(s[i]);
        }
    }

    function _signersArr() internal view returns (VaultHarness.Signer[] memory out) {
        out = new VaultHarness.Signer[](signers.length);
        for (uint256 i = 0; i < signers.length; i++) {
            out[i] = signers[i];
        }
    }

    function _defaultIntent(address token, uint256 amount) internal view returns (VaultHarness.Intent memory) {
        return VaultHarness.Intent({
            token: token,
            to: TO,
            amount: amount,
            expiresAt: block.timestamp + 1 hours,
            signersRoot: bytes32(0),
            threshold: M
        });
    }

    // --- Happy paths ---------------------------------------------------------

    function test_spend_ETH_happyPath() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            VaultHarness.signWithFirstM(vm, _signersArr(), intent, domainSeparator);

        uint256 before = TO.balance;
        vault.spend(sigs, proofs);
        assertEq(TO.balance - before, 1 ether, "ETH not transferred");
        // EIP-6780: code clears at end of transaction, not within it, so this
        // unit test cannot observe the deletion. Integration tests and
        // Invariants.t.sol (owned by host) cover the post-tx shape.
    }

    function test_spend_ERC20_happyPath() public {
        ERC20Mock token = new ERC20Mock();
        VaultHarness.Intent memory intent = _defaultIntent(address(token), 100 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        token.mint(address(vault), 100 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            VaultHarness.signWithFirstM(vm, _signersArr(), intent, domainSeparator);

        vault.spend(sigs, proofs);
        assertEq(token.balanceOf(TO), 100 ether, "ERC20 not transferred");
        // See ETH happy-path note on EIP-6780 end-of-tx semantics.
    }

    // --- Revert paths --------------------------------------------------------

    function test_spend_reverts_Expired() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        intent.expiresAt = block.timestamp; // boundary: > check is strict

        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);
        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            VaultHarness.signWithFirstM(vm, _signersArr(), intent, domainSeparator);

        vm.warp(block.timestamp + 1);
        vm.expectRevert(EphemeralMultisigSpend.Expired.selector);
        vault.spend(sigs, proofs);
    }

    function test_spend_reverts_BadThreshold_tooFewSigs() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            VaultHarness.signWithFirstM(vm, _signersArr(), intent, domainSeparator);

        bytes[] memory truncated = new bytes[](M - 1);
        for (uint256 i = 0; i < M - 1; i++) {
            truncated[i] = sigs[i];
        }

        vm.expectRevert(EphemeralMultisigSpend.BadThreshold.selector);
        vault.spend(truncated, proofs);
    }

    function test_spend_reverts_ProofLengthMismatch() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            VaultHarness.signWithFirstM(vm, _signersArr(), intent, domainSeparator);

        bytes32[][] memory shortProofs = new bytes32[][](M - 1);
        for (uint256 i = 0; i < M - 1; i++) {
            shortProofs[i] = proofs[i];
        }

        vm.expectRevert(EphemeralMultisigSpend.ProofLengthMismatch.selector);
        vault.spend(sigs, shortProofs);
    }

    function test_spend_reverts_NotSorted_duplicateSigner() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = VaultHarness.digest(intent, domainSeparator);

        // Submit the same signer twice.
        bytes[] memory sigs = new bytes[](M);
        sigs[0] = VaultHarness.sign(vm, signers[0].pk, d);
        sigs[1] = VaultHarness.sign(vm, signers[0].pk, d);

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 0);
        proofs[1] = MerkleHelper.proofFor(layers, 0);

        vm.expectRevert(EphemeralMultisigSpend.NotSorted.selector);
        vault.spend(sigs, proofs);
    }

    function test_spend_reverts_NotSorted_descendingOrder() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = VaultHarness.digest(intent, domainSeparator);

        // Submit signer[1] before signer[0] (signers are sorted ascending, so
        // this is strictly descending).
        bytes[] memory sigs = new bytes[](M);
        sigs[0] = VaultHarness.sign(vm, signers[1].pk, d);
        sigs[1] = VaultHarness.sign(vm, signers[0].pk, d);

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 1);
        proofs[1] = MerkleHelper.proofFor(layers, 0);

        vm.expectRevert(EphemeralMultisigSpend.NotSorted.selector);
        vault.spend(sigs, proofs);
    }

    function test_spend_reverts_BadProof_wrongSigner() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = VaultHarness.digest(intent, domainSeparator);

        // Outsider not in the signer set.
        uint256 outsiderPk = uint256(keccak256("puremultisig.outsider"));

        bytes[] memory sigs = new bytes[](M);
        sigs[0] = VaultHarness.sign(vm, outsiderPk, d);
        sigs[1] = VaultHarness.sign(vm, signers[1].pk, d);
        // Force ascending ordering by picking an outsider key with small
        // resulting address if needed — here we fall back to expectRevert on
        // NotSorted if address ordering differs; swap if required.
        address outsider = vm.addr(outsiderPk);
        if (outsider >= signers[1].addr) {
            // Ensure ordering by swapping positions.
            sigs[0] = VaultHarness.sign(vm, signers[0].pk, d);
            sigs[1] = VaultHarness.sign(vm, outsiderPk, d);
        }

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        // Use any valid-looking proofs — they will fail verification because
        // the outsider's leaf is not in the tree.
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 0);
        proofs[1] = MerkleHelper.proofFor(layers, 1);

        vm.expectRevert(EphemeralMultisigSpend.BadProof.selector);
        vault.spend(sigs, proofs);
    }

    function test_spend_reverts_BadSigValue_highS() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = VaultHarness.digest(intent, domainSeparator);

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signers[0].pk, d);
        // Flip to high-s: s' = n - s, v' = v ^ 1. SigLib must reject this.
        uint256 N256 = uint256(0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141);
        bytes32 sHigh = bytes32(N256 - uint256(s));
        uint8 vHigh = v ^ 1;
        bytes memory badSig = abi.encodePacked(r, sHigh, vHigh);

        bytes[] memory sigs = new bytes[](M);
        sigs[0] = badSig;
        sigs[1] = VaultHarness.sign(vm, signers[1].pk, d);

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 0);
        proofs[1] = MerkleHelper.proofFor(layers, 1);

        vm.expectRevert(SigLib.BadSigValue.selector);
        vault.spend(sigs, proofs);
    }

    function test_spend_reverts_BadSigValue_unexpectedV() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = VaultHarness.digest(intent, domainSeparator);

        (, bytes32 r, bytes32 s) = vm.sign(signers[0].pk, d);
        bytes memory badSig = abi.encodePacked(r, s, uint8(29));

        bytes[] memory sigs = new bytes[](M);
        sigs[0] = badSig;
        sigs[1] = VaultHarness.sign(vm, signers[1].pk, d);

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 0);
        proofs[1] = MerkleHelper.proofFor(layers, 1);

        vm.expectRevert(SigLib.BadSigValue.selector);
        vault.spend(sigs, proofs);
    }

    function test_spend_reverts_BadSigLength() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = VaultHarness.digest(intent, domainSeparator);

        bytes[] memory sigs = new bytes[](M);
        sigs[0] = hex"deadbeef"; // 4 bytes, not 65
        sigs[1] = VaultHarness.sign(vm, signers[1].pk, d);

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 0);
        proofs[1] = MerkleHelper.proofFor(layers, 1);

        vm.expectRevert(SigLib.BadSigLength.selector);
        vault.spend(sigs, proofs);
    }

    function test_spend_reverts_TransferFailed_ERC20ReturnsFalse() public {
        ERC20Mock token = new ERC20Mock();
        VaultHarness.Intent memory intent = _defaultIntent(address(token), 100 ether);
        (EphemeralMultisigSpend vault,) = VaultHarness.deployVault(_signersArr(), intent);
        token.mint(address(vault), 100 ether);
        token.setReturnsFalse(true);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            VaultHarness.signWithFirstM(vm, _signersArr(), intent, domainSeparator);

        vm.expectRevert(EphemeralMultisigSpend.TransferFailed.selector);
        vault.spend(sigs, proofs);
    }

    function test_constructor_reverts_BadThreshold_zero() public {
        vm.expectRevert(EphemeralMultisigSpend.BadThreshold.selector);
        new EphemeralMultisigSpend(address(0), TO, 1 ether, block.timestamp + 1 hours, bytes32(uint256(1)), 0);
    }

    /// @dev Constructor must reject `to == address(0)`. Closes the foot-gun
    ///      where pre-funded ETH/ERC20 at the predicted address would be
    ///      burned (ETH) or potentially reverted (ERC20) on spend.
    function test_constructor_reverts_BadTo_zeroAddress() public {
        vm.expectRevert(EphemeralMultisigSpend.BadTo.selector);
        new EphemeralMultisigSpend(address(0), address(0), 1 ether, block.timestamp + 1 hours, bytes32(uint256(1)), M);
    }

    /// @dev Constructor must reject past `expiresAt`. An unspendable vault
    ///      would lock pre-funded assets at the predicted address forever.
    function test_constructor_reverts_Expired_pastTimestamp() public {
        vm.warp(1000);
        vm.expectRevert(EphemeralMultisigSpend.Expired.selector);
        new EphemeralMultisigSpend(address(0), TO, 1 ether, 999, bytes32(uint256(1)), M);
    }

    /// @dev Constructor must reject `expiresAt == 0` for ephemeral. v1 spec
    ///      treats every block as already past 0, so a zero-expiry vault is
    ///      always unspendable. flex differs (0 == never expires).
    function test_constructor_reverts_Expired_zero() public {
        vm.warp(1000);
        vm.expectRevert(EphemeralMultisigSpend.Expired.selector);
        new EphemeralMultisigSpend(address(0), TO, 1 ether, 0, bytes32(uint256(1)), M);
    }

    /// @dev `expiresAt == block.timestamp` must succeed at deploy. The
    ///      spend-time check uses strict `>`, so the deploy block itself is
    ///      still a valid spend window.
    function test_constructor_accepts_expiresAt_equals_now() public {
        vm.warp(1000);
        EphemeralMultisigSpend vault = new EphemeralMultisigSpend(address(0), TO, 1 ether, 1000, bytes32(uint256(1)), M);
        assertEq(vault.EXPIRES_AT(), 1000, "boundary expiresAt rejected");
    }
}
