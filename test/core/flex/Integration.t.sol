// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Test } from "forge-std/Test.sol";
import { FlexBundlerHelper } from "../../../src/vaults/flex/FlexBundlerHelper.sol";
import { FlexibleMultisigSpend } from "../../../src/vaults/flex/FlexibleMultisigSpend.sol";
import { PureMultisigFlexFactory } from "../../../src/vaults/flex/FlexFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { ERC20Mock } from "../../helpers/ERC20Mock.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";
import { FlexVaultHarness } from "../../helpers/FlexVaultHarness.sol";

/// @notice End-to-end flow for flex: predict CREATE2 address → fund →
///         deploy+spend via FlexBundlerHelper in one transaction. Mirrors
///         v1 Integration.t.sol; signer count and assertions are unchanged
///         except for the runtime-bound `to` wiring.
contract FlexIntegrationTest is Test {
    address internal constant TO = address(0xB0B);
    uint256 internal constant M = 3;
    uint256 internal constant N = 5;

    FlexBundlerHelper internal bundler;
    VaultHarness.Signer[] internal signers;

    function setUp() public {
        bundler = new FlexBundlerHelper();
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

    function _prepare(
        address token,
        uint256 amount,
        uint256 expiresAt,
        bytes32 salt,
        address to
    )
        internal
        view
        returns (address vault, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs)
    {
        VaultHarness.Signer[] memory sArr = _signersArr();
        bytes32[] memory leaves = VaultHarness.leavesFor(sArr);
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32 signersRoot = MerkleHelper.root(layers);

        initCode = PureMultisigFlexFactory.computeInitCode(token, amount, expiresAt, signersRoot, M);
        vault = PureMultisigFlexFactory.predictAddress(address(bundler), salt, initCode);

        VaultHarness.Intent memory intent = VaultHarness.Intent({
            token: token, to: to, amount: amount, expiresAt: expiresAt, signersRoot: signersRoot, threshold: M
        });

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, vault);
        bytes32 d = FlexVaultHarness.digest(intent, to, domainSeparator);

        sigs = new bytes[](M);
        proofs = new bytes32[][](M);
        for (uint256 i = 0; i < M; i++) {
            sigs[i] = VaultHarness.sign(vm, sArr[i].pk, d);
            proofs[i] = MerkleHelper.proofFor(layers, i);
        }
    }

    function test_integration_ETH_deployAndSpend() public {
        uint256 amount = 2 ether;
        uint256 expiresAt = block.timestamp + 1 days;
        bytes32 salt = keccak256("flex.salt.eth.1");

        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) =
            _prepare(address(0), amount, expiresAt, salt, TO);

        vm.deal(predicted, amount);
        assertEq(predicted.code.length, 0, "predicted address already has code");

        uint256 before = TO.balance;
        address deployed = bundler.deployAndSpend(salt, initCode, TO, sigs, proofs);

        assertEq(deployed, predicted, "bundler deployed at wrong address");
        assertEq(TO.balance - before, amount, "TO did not receive ETH");
    }

    function test_integration_ERC20_deployAndSpend() public {
        ERC20Mock token = new ERC20Mock();
        uint256 amount = 1_000 ether;
        uint256 expiresAt = block.timestamp + 1 days;
        bytes32 salt = keccak256("flex.salt.erc20.1");

        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) =
            _prepare(address(token), amount, expiresAt, salt, TO);

        token.mint(predicted, amount);

        address deployed = bundler.deployAndSpend(salt, initCode, TO, sigs, proofs);

        assertEq(deployed, predicted, "bundler deployed at wrong address");
        assertEq(token.balanceOf(TO), amount, "TO did not receive ERC20");
    }

    function test_integration_reverts_TransferFailed_whenUnderfunded() public {
        uint256 amount = 5 ether;
        uint256 expiresAt = block.timestamp + 1 days;
        bytes32 salt = keccak256("flex.salt.eth.underfunded");

        (, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) =
            _prepare(address(0), amount, expiresAt, salt, TO);

        vm.expectRevert(FlexibleMultisigSpend.TransferFailed.selector);
        bundler.deployAndSpend(salt, initCode, TO, sigs, proofs);
    }

    function test_integration_reverts_DeployFailed_onDuplicateSalt() public {
        uint256 amount = 1 ether;
        uint256 expiresAt = block.timestamp + 1 days;
        bytes32 salt = keccak256("flex.salt.eth.dup");

        (, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) =
            _prepare(address(0), amount, expiresAt, salt, TO);

        address predicted = PureMultisigFlexFactory.predictAddress(address(bundler), salt, initCode);
        vm.etch(predicted, hex"6001");

        vm.expectRevert(FlexBundlerHelper.DeployFailed.selector);
        bundler.deployAndSpend(salt, initCode, TO, sigs, proofs);
    }

    function test_integration_predictedAddress_matchesFactory() public view {
        bytes32 salt = keccak256("flex.salt.prediction");
        uint256 expiresAt = block.timestamp + 1 days;

        bytes32[] memory leaves = VaultHarness.leavesFor(_signersArr());
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32 signersRoot = MerkleHelper.root(layers);

        bytes memory initCode = PureMultisigFlexFactory.computeInitCode(address(0), 1 ether, expiresAt, signersRoot, M);
        address predicted = PureMultisigFlexFactory.predictAddress(address(bundler), salt, initCode);

        address manual = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(bundler), salt, keccak256(initCode)))))
        );
        assertEq(predicted, manual, "factory prediction drifted from CREATE2");
    }

    /// @dev Flex-specific: a bundler caller that swaps `to` after the fact
    ///      cannot redirect funds, because the signatures are bound to the
    ///      originally-signed destination.
    function test_integration_reverts_whenBundlerCallerTampersWithTo() public {
        uint256 amount = 1 ether;
        uint256 expiresAt = block.timestamp + 1 days;
        bytes32 salt = keccak256("flex.salt.eth.tamper");
        address attackerRecipient = address(0xDEAD);

        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) =
            _prepare(address(0), amount, expiresAt, salt, TO);

        vm.deal(predicted, amount);

        // Caller tries to pass a different `to` than what was signed.
        vm.expectRevert();
        bundler.deployAndSpend(salt, initCode, attackerRecipient, sigs, proofs);
    }
}
