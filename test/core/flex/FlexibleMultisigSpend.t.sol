// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Test } from "forge-std/Test.sol";
import { FlexibleMultisigSpend } from "../../../src/vaults/flex/FlexibleMultisigSpend.sol";
import { SigLib } from "../../../src/utils/SigLib.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { ERC20Mock } from "../../helpers/ERC20Mock.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";
import { FlexVaultHarness } from "../../helpers/FlexVaultHarness.sol";

/// @notice Mirror of v1 `EphemeralMultisigSpend.t.sol` for the flex family.
///         All revert paths present in v1 are exercised here; additionally
///         tests specific to flex's runtime-bound `to` are appended at the
///         end of this file.
contract FlexibleMultisigSpendTest is Test {
    address internal constant TO = address(0xB0B);
    address internal constant TO_ALT = address(0xBADBEEF);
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
            to: TO, // used as signing target; flex vault itself doesn't store it
            amount: amount,
            expiresAt: block.timestamp + 1 hours,
            signersRoot: bytes32(0),
            threshold: M
        });
    }

    // --- Happy paths ---------------------------------------------------------

    function test_spend_ETH_happyPath() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        uint256 before = TO.balance;
        vault.spend(TO, sigs, proofs);
        assertEq(TO.balance - before, 1 ether, "ETH not transferred");
    }

    function test_spend_ERC20_happyPath() public {
        ERC20Mock token = new ERC20Mock();
        VaultHarness.Intent memory intent = _defaultIntent(address(token), 100 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        token.mint(address(vault), 100 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        vault.spend(TO, sigs, proofs);
        assertEq(token.balanceOf(TO), 100 ether, "ERC20 not transferred");
    }

    // --- Revert paths (shared with v1) --------------------------------------

    function test_spend_reverts_Expired() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        intent.expiresAt = block.timestamp;

        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);
        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        vm.warp(block.timestamp + 1);
        vm.expectRevert(FlexibleMultisigSpend.Expired.selector);
        vault.spend(TO, sigs, proofs);
    }

    function test_spend_reverts_BadThreshold_tooFewSigs() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        bytes[] memory truncated = new bytes[](M - 1);
        for (uint256 i = 0; i < M - 1; i++) {
            truncated[i] = sigs[i];
        }

        vm.expectRevert(FlexibleMultisigSpend.BadThreshold.selector);
        vault.spend(TO, truncated, proofs);
    }

    function test_spend_reverts_ProofLengthMismatch() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        bytes32[][] memory shortProofs = new bytes32[][](M - 1);
        for (uint256 i = 0; i < M - 1; i++) {
            shortProofs[i] = proofs[i];
        }

        vm.expectRevert(FlexibleMultisigSpend.ProofLengthMismatch.selector);
        vault.spend(TO, sigs, shortProofs);
    }

    function test_spend_reverts_NotSorted_duplicateSigner() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = FlexVaultHarness.digest(intent, TO, domainSeparator);

        bytes[] memory sigs = new bytes[](M);
        sigs[0] = VaultHarness.sign(vm, signers[0].pk, d);
        sigs[1] = VaultHarness.sign(vm, signers[0].pk, d);

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 0);
        proofs[1] = MerkleHelper.proofFor(layers, 0);

        vm.expectRevert(FlexibleMultisigSpend.NotSorted.selector);
        vault.spend(TO, sigs, proofs);
    }

    function test_spend_reverts_NotSorted_descendingOrder() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = FlexVaultHarness.digest(intent, TO, domainSeparator);

        bytes[] memory sigs = new bytes[](M);
        sigs[0] = VaultHarness.sign(vm, signers[1].pk, d);
        sigs[1] = VaultHarness.sign(vm, signers[0].pk, d);

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 1);
        proofs[1] = MerkleHelper.proofFor(layers, 0);

        vm.expectRevert(FlexibleMultisigSpend.NotSorted.selector);
        vault.spend(TO, sigs, proofs);
    }

    function test_spend_reverts_BadProof_wrongSigner() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = FlexVaultHarness.digest(intent, TO, domainSeparator);

        uint256 outsiderPk = uint256(keccak256("puremultisig.outsider.flex"));
        address outsider = vm.addr(outsiderPk);

        bytes[] memory sigs = new bytes[](M);
        // Place the outsider in whichever slot keeps ordering ascending.
        if (outsider < signers[1].addr) {
            sigs[0] = VaultHarness.sign(vm, outsiderPk, d);
            sigs[1] = VaultHarness.sign(vm, signers[1].pk, d);
        } else {
            sigs[0] = VaultHarness.sign(vm, signers[0].pk, d);
            sigs[1] = VaultHarness.sign(vm, outsiderPk, d);
        }

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 0);
        proofs[1] = MerkleHelper.proofFor(layers, 1);

        vm.expectRevert(FlexibleMultisigSpend.BadProof.selector);
        vault.spend(TO, sigs, proofs);
    }

    function test_spend_reverts_BadSigLength() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        bytes32 d = FlexVaultHarness.digest(intent, TO, domainSeparator);

        bytes[] memory sigs = new bytes[](M);
        sigs[0] = hex"deadbeef"; // 4 bytes, not 65
        sigs[1] = VaultHarness.sign(vm, signers[1].pk, d);

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32[][] memory proofs = new bytes32[][](M);
        proofs[0] = MerkleHelper.proofFor(layers, 0);
        proofs[1] = MerkleHelper.proofFor(layers, 1);

        vm.expectRevert(SigLib.BadSigLength.selector);
        vault.spend(TO, sigs, proofs);
    }

    function test_spend_reverts_TransferFailed_ERC20ReturnsFalse() public {
        ERC20Mock token = new ERC20Mock();
        VaultHarness.Intent memory intent = _defaultIntent(address(token), 100 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        token.mint(address(vault), 100 ether);
        token.setReturnsFalse(true);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        vm.expectRevert(FlexibleMultisigSpend.TransferFailed.selector);
        vault.spend(TO, sigs, proofs);
    }

    function test_constructor_reverts_BadThreshold_zero() public {
        vm.expectRevert(FlexibleMultisigSpend.BadThreshold.selector);
        new FlexibleMultisigSpend(address(0), 1 ether, block.timestamp + 1 hours, bytes32(uint256(1)), 0);
    }

    // --- Flex-specific tests -------------------------------------------------

    /// @dev Reject a spend when `to` differs from what was signed. This is the
    ///      S4/F1 property: digest binds `to`, so the signature set recovered
    ///      from a tampered `to` lands outside `SIGNERS_ROOT`.
    function test_spend_reverts_whenToDiffersFromSignedDestination() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        // Signatures are bound to TO.
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        // Caller attempts to redirect to TO_ALT — the recovered signer address
        // will not match the tree, so either BadProof (recovered signer is
        // structurally valid but outside the tree) or NotSorted (ordering
        // broken on the recovered-but-unrelated addresses) fires.
        vm.expectRevert();
        vault.spend(TO_ALT, sigs, proofs);
    }

    /// @dev Sanity: the same vault (same SIGNERS_ROOT/AMOUNT/TOKEN) can be
    ///      targeted at different `to` only if a fresh signing round happens.
    ///      Shows the `to`-variability core of flex.
    function test_spend_succeeds_forDifferentToWithFreshSignatures() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO_ALT, domainSeparator);

        uint256 before = TO_ALT.balance;
        vault.spend(TO_ALT, sigs, proofs);
        assertEq(TO_ALT.balance - before, 1 ether, "TO_ALT did not receive ETH");
    }

    /// @dev F3 — `EXPIRES_AT == 0` is "never expires". A spend far in the
    ///      future must succeed as long as signatures are valid.
    function test_spend_succeeds_when_EXPIRES_AT_zero_even_far_future() public {
        VaultHarness.Intent memory intent = VaultHarness.Intent({
            token: address(0),
            to: TO,
            amount: 1 ether,
            expiresAt: 0, // flex-only: 0 == unbounded
            signersRoot: bytes32(0),
            threshold: M
        });

        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        // Warp far beyond any plausible deadline. Must still succeed.
        vm.warp(block.timestamp + 365 days * 100);

        uint256 before = TO.balance;
        vault.spend(TO, sigs, proofs);
        assertEq(TO.balance - before, 1 ether, "zero-expiry spend failed in the far future");
    }

    /// @dev F3 — when `EXPIRES_AT > 0`, the strict-greater comparison from v1
    ///      applies unchanged. Spending at `block.timestamp == EXPIRES_AT` must
    ///      still succeed (the boundary is inclusive of the deadline itself).
    function test_spend_succeeds_at_EXPIRES_AT_boundary_when_nonzero() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        intent.expiresAt = block.timestamp + 10 minutes;

        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, TO, domainSeparator);

        // Exact boundary: block.timestamp == EXPIRES_AT. Must succeed.
        vm.warp(intent.expiresAt);
        vault.spend(TO, sigs, proofs);
        assertEq(TO.balance, 1 ether, "boundary spend failed");
    }

    /// @dev `TO()` getter must not exist on flex. We cannot compile-time fail
    ///      this (no `TO()` in the ABI anyway), so this test documents the
    ///      contract's shape by calling a selector that should miss.
    function test_no_TO_getter() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);

        // `TO()` has selector bytes4(keccak256("TO()")) = 0x2692c59f.
        (bool ok, bytes memory data) = address(vault).staticcall(abi.encodeWithSignature("TO()"));
        assertFalse(ok && data.length > 0, "TO() must not be callable on flex vault");
    }

    // --- Defensive guards (constructor + spend) -----------------------------

    /// @dev `spend(to=0, ...)` must revert with `BadTo`. Even though signers
    ///      could theoretically commit to address(0), zero is almost always
    ///      an SDK bug — fail loudly rather than silently burn assets.
    function test_spend_reverts_BadTo_zeroAddress() public {
        VaultHarness.Intent memory intent = _defaultIntent(address(0), 1 ether);
        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        // Signature content is irrelevant — the guard fires before sig checks.
        bytes[] memory sigs = new bytes[](M);
        bytes32[][] memory proofs = new bytes32[][](M);

        vm.expectRevert(FlexibleMultisigSpend.BadTo.selector);
        vault.spend(address(0), sigs, proofs);
    }

    /// @dev Constructor must reject past `expiresAt` (non-zero). Mirrors the
    ///      v1 ephemeral guard. `expiresAt == 0` is exempt because flex F3
    ///      defines zero as "never expires".
    function test_constructor_reverts_Expired_pastTimestamp() public {
        vm.warp(1000);
        vm.expectRevert(FlexibleMultisigSpend.Expired.selector);
        new FlexibleMultisigSpend(address(0), 1 ether, 999, bytes32(uint256(1)), M);
    }

    /// @dev `expiresAt == 0` (never expires) must remain valid at construction.
    ///      Sanity check separate from the existing far-future spend test.
    function test_constructor_accepts_expiresAt_zero_neverExpires() public {
        vm.warp(1000);
        FlexibleMultisigSpend vault = new FlexibleMultisigSpend(address(0), 1 ether, 0, bytes32(uint256(1)), M);
        assertEq(vault.EXPIRES_AT(), 0, "zero expiresAt rejected");
    }

    /// @dev `expiresAt == block.timestamp` (one-block window) must succeed at
    ///      deploy, matching the spend-time strict `>` check.
    function test_constructor_accepts_expiresAt_equals_now() public {
        vm.warp(1000);
        FlexibleMultisigSpend vault = new FlexibleMultisigSpend(address(0), 1 ether, 1000, bytes32(uint256(1)), M);
        assertEq(vault.EXPIRES_AT(), 1000, "boundary expiresAt rejected");
    }
}
