// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Test } from "forge-std/Test.sol";
import {
    FlexChainFlushBundler
} from "../../../extensions/models/flex-custody/bundlers/flex-chain-flush-bundler/FlexChainFlushBundler.sol";
import { LoggingForwarder } from "../../../extensions/common/adapters/logging-forwarder/LoggingForwarder.sol";
import { Splitter } from "../../../extensions/common/adapters/splitter/Splitter.sol";
import { FixedSplitter } from "../../../extensions/common/adapters/fixed-splitter/FixedSplitter.sol";
import { ERC20Mock } from "../../helpers/ERC20Mock.sol";

import { PureMultisigFlexFactory } from "../../../src/vaults/flex/FlexFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";
import { FlexVaultHarness } from "../../helpers/FlexVaultHarness.sol";

contract FlexChainFlushBundlerTest is Test {
    bytes32 internal constant TAG = keccak256("flex-chain-flush-bundler-poc");
    uint256 internal constant THRESHOLD = 3;
    uint256 internal constant N_SIGNERS = 5;

    address internal constant BUYER = address(0xA1);
    address internal constant PLATFORM = address(0xB2);
    address internal constant AFFILIATE = address(0xC3);

    struct VaultBundle {
        address predicted;
        bytes initCode;
        bytes[] sigs;
        bytes32[][] proofs;
    }

    function _prepareVault(
        FlexChainFlushBundler bundler,
        address token,
        address to,
        uint256 amount,
        bytes32 salt
    )
        internal
        returns (VaultBundle memory v)
    {
        VaultHarness.Signer[] memory signers = VaultHarness.makeSigners(vm, N_SIGNERS);
        bytes32[] memory leaves = VaultHarness.leavesFor(signers);
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32 root = MerkleHelper.root(layers);

        v.initCode = PureMultisigFlexFactory.computeInitCode(token, amount, block.timestamp + 1 hours, root, THRESHOLD);
        v.predicted = PureMultisigFlexFactory.predictAddress(address(bundler), salt, v.initCode);

        VaultHarness.Intent memory intent = VaultHarness.Intent({
            token: token,
            to: to,
            amount: amount,
            expiresAt: block.timestamp + 1 hours,
            signersRoot: root,
            threshold: THRESHOLD
        });
        bytes32 ds = VaultHarness.computeDomainSeparator(block.chainid, v.predicted);
        bytes32 d = FlexVaultHarness.digest(intent, to, ds);

        v.sigs = new bytes[](THRESHOLD);
        v.proofs = new bytes32[][](THRESHOLD);
        for (uint256 i = 0; i < THRESHOLD; i++) {
            v.sigs[i] = VaultHarness.sign(vm, signers[i].pk, d);
            v.proofs[i] = MerkleHelper.proofFor(layers, i);
        }
    }

    function _makeTargets(address a) internal pure returns (address[] memory targets) {
        targets = new address[](1);
        targets[0] = a;
    }

    function _makeTargets(address a, address b) internal pure returns (address[] memory targets) {
        targets = new address[](2);
        targets[0] = a;
        targets[1] = b;
    }

    function test_singleTarget_matches_FlexFlushBundler_shape() public {
        FlexChainFlushBundler bundler = new FlexChainFlushBundler();
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        uint256 amount = 500 ether;
        bytes32 salt = keccak256("flex.chain.single");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        token.mint(vb.predicted, amount);

        address vault = bundler.deployAndSpendThenFlushChain(
            salt, vb.initCode, address(fwd), vb.sigs, vb.proofs, _makeTargets(address(fwd))
        );

        assertEq(vault, vb.predicted);
        assertEq(token.balanceOf(BUYER), amount);
        assertEq(token.balanceOf(address(fwd)), 0, "forwarder drained");
    }

    function test_twoHop_FixedSplitter_remainder_to_Splitter() public {
        FlexChainFlushBundler bundler = new FlexChainFlushBundler();
        ERC20Mock token = new ERC20Mock();

        address[] memory downstreamRecips = new address[](2);
        (downstreamRecips[0], downstreamRecips[1]) = (PLATFORM, AFFILIATE);
        uint256[] memory shares = new uint256[](2);
        (shares[0], shares[1]) = (80, 20);
        Splitter downstream = new Splitter(address(token), downstreamRecips, shares, TAG);

        address[] memory fixedRecips = new address[](1);
        fixedRecips[0] = BUYER;
        uint256[] memory fixedAmounts = new uint256[](1);
        fixedAmounts[0] = 990;
        FixedSplitter upstream = new FixedSplitter(address(token), fixedRecips, fixedAmounts, address(downstream), TAG);

        uint256 vaultAmount = 1010;
        bytes32 salt = keccak256("flex.chain.two-hop");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(upstream), vaultAmount, salt);
        token.mint(vb.predicted, vaultAmount);

        address vault = bundler.deployAndSpendThenFlushChain(
            salt,
            vb.initCode,
            address(upstream),
            vb.sigs,
            vb.proofs,
            _makeTargets(address(upstream), address(downstream))
        );

        assertEq(vault, vb.predicted);
        assertEq(token.balanceOf(BUYER), 990);
        assertEq(token.balanceOf(PLATFORM), 16);
        assertEq(token.balanceOf(AFFILIATE), 4);
        assertEq(token.balanceOf(address(upstream)), 0);
        assertEq(token.balanceOf(address(downstream)), 0);
    }

    function test_reverts_whenChainOrderIsWrong_andRollsBack() public {
        FlexChainFlushBundler bundler = new FlexChainFlushBundler();
        ERC20Mock token = new ERC20Mock();

        address[] memory downstreamRecips = new address[](2);
        (downstreamRecips[0], downstreamRecips[1]) = (PLATFORM, AFFILIATE);
        uint256[] memory shares = new uint256[](2);
        (shares[0], shares[1]) = (80, 20);
        Splitter downstream = new Splitter(address(token), downstreamRecips, shares, TAG);

        address[] memory fixedRecips = new address[](1);
        fixedRecips[0] = BUYER;
        uint256[] memory fixedAmounts = new uint256[](1);
        fixedAmounts[0] = 990;
        FixedSplitter upstream = new FixedSplitter(address(token), fixedRecips, fixedAmounts, address(downstream), TAG);

        uint256 vaultAmount = 1010;
        bytes32 salt = keccak256("flex.chain.wrong-order");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(upstream), vaultAmount, salt);
        token.mint(vb.predicted, vaultAmount);

        vm.expectRevert(Splitter.NoBalance.selector);
        bundler.deployAndSpendThenFlushChain(
            salt,
            vb.initCode,
            address(upstream),
            vb.sigs,
            vb.proofs,
            _makeTargets(address(downstream), address(upstream))
        );

        assertEq(token.balanceOf(BUYER), 0, "strict mode should roll back upstream distribution");
        assertEq(token.balanceOf(PLATFORM), 0);
        assertEq(token.balanceOf(AFFILIATE), 0);
        assertEq(token.balanceOf(vb.predicted), vaultAmount, "prefunding should remain");
    }

    function test_reverts_EmptyFlushTargets() public {
        FlexChainFlushBundler bundler = new FlexChainFlushBundler();
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        uint256 amount = 100;
        bytes32 salt = keccak256("flex.chain.empty");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        token.mint(vb.predicted, amount);

        address[] memory empty = new address[](0);
        vm.expectRevert(FlexChainFlushBundler.EmptyFlushTargets.selector);
        bundler.deployAndSpendThenFlushChain(salt, vb.initCode, address(fwd), vb.sigs, vb.proofs, empty);
    }

    function test_reverts_DeployFailed_onSaltCollision() public {
        FlexChainFlushBundler bundler = new FlexChainFlushBundler();
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        uint256 amount = 100;
        bytes32 salt = keccak256("flex.chain.collision");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        vm.etch(vb.predicted, hex"6001");

        vm.expectRevert(FlexChainFlushBundler.DeployFailed.selector);
        bundler.deployAndSpendThenFlushChain(
            salt, vb.initCode, address(fwd), vb.sigs, vb.proofs, _makeTargets(address(fwd))
        );
    }
}
