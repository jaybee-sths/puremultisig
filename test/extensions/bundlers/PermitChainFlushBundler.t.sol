// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Test } from "forge-std/Test.sol";
import {
    PermitChainFlushBundler
} from "../../../extensions/models/ephemeral-permit/bundlers/permit-chain-flush-bundler/PermitChainFlushBundler.sol";
import { LoggingForwarder } from "../../../extensions/common/adapters/logging-forwarder/LoggingForwarder.sol";
import { Splitter } from "../../../extensions/common/adapters/splitter/Splitter.sol";
import { FixedSplitter } from "../../../extensions/common/adapters/fixed-splitter/FixedSplitter.sol";
import { ERC20PermitMock } from "../../helpers/ERC20PermitMock.sol";

import { PureMultisigFactory } from "../../../src/vaults/ephemeral/MultisigFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";

contract PermitChainFlushBundlerTest is Test {
    bytes32 internal constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    bytes32 internal constant TAG = keccak256("permit-chain-flush-bundler-poc");
    uint256 internal constant THRESHOLD = 3;
    uint256 internal constant N_SIGNERS = 5;

    address internal constant BUYER = address(0xA1);
    address internal constant PLATFORM = address(0xB2);
    address internal constant AFFILIATE = address(0xC3);

    struct PermitInputs {
        address token;
        address owner;
        uint256 ownerPk;
        address spender;
        uint256 value;
        uint256 deadline;
    }

    struct VaultBundle {
        address predicted;
        bytes initCode;
        bytes[] sigs;
        bytes32[][] proofs;
    }

    function _signPermit(PermitInputs memory p) internal view returns (PermitChainFlushBundler.PermitArgs memory args) {
        bytes32 ds = ERC20PermitMock(p.token).DOMAIN_SEPARATOR();
        uint256 nonce = ERC20PermitMock(p.token).nonces(p.owner);
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, p.owner, p.spender, p.value, nonce, p.deadline));
        bytes32 digest = keccak256(abi.encodePacked(bytes2(0x1901), ds, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(p.ownerPk, digest);

        args = PermitChainFlushBundler.PermitArgs({
            token: p.token, owner: p.owner, amount: p.value, deadline: p.deadline, v: v, r: r, s: s
        });
    }

    function _prepareVault(
        PermitChainFlushBundler bundler,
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

        v.initCode = PureMultisigFactory.computeInitCode(token, to, amount, block.timestamp + 1 hours, root, THRESHOLD);
        v.predicted = PureMultisigFactory.predictAddress(address(bundler), salt, v.initCode);

        VaultHarness.Intent memory intent = VaultHarness.Intent({
            token: token,
            to: to,
            amount: amount,
            expiresAt: block.timestamp + 1 hours,
            signersRoot: root,
            threshold: THRESHOLD
        });
        bytes32 ds = VaultHarness.computeDomainSeparator(block.chainid, v.predicted);
        bytes32 d = VaultHarness.digest(intent, ds);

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

    function _signHappyPermit(
        ERC20PermitMock token,
        PermitChainFlushBundler bundler,
        address owner,
        uint256 ownerPk,
        uint256 amount
    )
        internal
        view
        returns (PermitChainFlushBundler.PermitArgs memory p)
    {
        p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: ownerPk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );
    }

    function _makeChain(ERC20PermitMock token) internal returns (FixedSplitter upstream, Splitter downstream) {
        address[] memory downstreamRecips = new address[](2);
        (downstreamRecips[0], downstreamRecips[1]) = (PLATFORM, AFFILIATE);
        uint256[] memory shares = new uint256[](2);
        (shares[0], shares[1]) = (80, 20);
        downstream = new Splitter(address(token), downstreamRecips, shares, TAG);

        address[] memory fixedRecips = new address[](1);
        fixedRecips[0] = BUYER;
        uint256[] memory fixedAmounts = new uint256[](1);
        fixedAmounts[0] = 990;
        upstream = new FixedSplitter(address(token), fixedRecips, fixedAmounts, address(downstream), TAG);
    }

    function test_permitChain_twoHop_FixedSplitter_remainder_to_Splitter() public {
        PermitChainFlushBundler bundler = new PermitChainFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        (FixedSplitter upstream, Splitter downstream) = _makeChain(token);

        (address owner, uint256 pk) = makeAddrAndKey("permit-chain.owner");
        uint256 amount = 1010;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit-chain.two-hop");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(upstream), amount, salt);
        PermitChainFlushBundler.PermitArgs memory p = _signHappyPermit(token, bundler, owner, pk, amount);

        address vault = bundler.permitDeployAndSpendThenFlushChain(
            p, salt, vb.initCode, vb.sigs, vb.proofs, _makeTargets(address(upstream), address(downstream))
        );

        assertEq(vault, vb.predicted);
        assertEq(token.balanceOf(BUYER), 990);
        assertEq(token.balanceOf(PLATFORM), 16);
        assertEq(token.balanceOf(AFFILIATE), 4);
        assertEq(token.balanceOf(owner), 0);
        assertEq(token.balanceOf(address(upstream)), 0);
        assertEq(token.balanceOf(address(downstream)), 0);
        assertEq(token.nonces(owner), 1);
    }

    function test_permitChain_tolerates_frontRunPermit_whenAllowanceExists() public {
        PermitChainFlushBundler bundler = new PermitChainFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        (FixedSplitter upstream, Splitter downstream) = _makeChain(token);

        (address owner, uint256 pk) = makeAddrAndKey("permit-chain.front-run");
        uint256 amount = 1010;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit-chain.front-run");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(upstream), amount, salt);
        PermitChainFlushBundler.PermitArgs memory p = _signHappyPermit(token, bundler, owner, pk, amount);

        token.permit(p.owner, address(bundler), p.amount, p.deadline, p.v, p.r, p.s);
        assertEq(token.nonces(owner), 1, "front-run permit should consume nonce");
        assertEq(token.allowance(owner, address(bundler)), amount, "front-run permit should grant allowance");

        bundler.permitDeployAndSpendThenFlushChain(
            p, salt, vb.initCode, vb.sigs, vb.proofs, _makeTargets(address(upstream), address(downstream))
        );

        assertEq(token.balanceOf(BUYER), 990);
        assertEq(token.balanceOf(PLATFORM), 16);
        assertEq(token.balanceOf(AFFILIATE), 4);
        assertEq(token.allowance(owner, address(bundler)), 0, "allowance should be consumed");
        assertEq(token.nonces(owner), 1, "bundler must not require a second permit nonce");
    }

    function test_reverts_whenChainOrderIsWrong_andRollsBackPermitNonce() public {
        PermitChainFlushBundler bundler = new PermitChainFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        (FixedSplitter upstream, Splitter downstream) = _makeChain(token);

        (address owner, uint256 pk) = makeAddrAndKey("permit-chain.wrong-order");
        uint256 amount = 1010;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit-chain.wrong-order");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(upstream), amount, salt);
        PermitChainFlushBundler.PermitArgs memory p = _signHappyPermit(token, bundler, owner, pk, amount);

        vm.expectRevert(Splitter.NoBalance.selector);
        bundler.permitDeployAndSpendThenFlushChain(
            p, salt, vb.initCode, vb.sigs, vb.proofs, _makeTargets(address(downstream), address(upstream))
        );

        assertEq(token.balanceOf(owner), amount, "owner balance should roll back");
        assertEq(token.nonces(owner), 0, "permit nonce should roll back");
        assertEq(token.balanceOf(BUYER), 0);
        assertEq(token.balanceOf(PLATFORM), 0);
        assertEq(token.balanceOf(AFFILIATE), 0);
        assertEq(token.balanceOf(vb.predicted), 0, "transferFrom should roll back");
    }

    function test_reverts_EmptyFlushTargets() public {
        PermitChainFlushBundler bundler = new PermitChainFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("permit-chain.empty");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit-chain.empty");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        PermitChainFlushBundler.PermitArgs memory p = _signHappyPermit(token, bundler, owner, pk, amount);

        address[] memory empty = new address[](0);
        vm.expectRevert(PermitChainFlushBundler.EmptyFlushTargets.selector);
        bundler.permitDeployAndSpendThenFlushChain(p, salt, vb.initCode, vb.sigs, vb.proofs, empty);

        assertEq(token.nonces(owner), 0, "guard should run before permit");
    }

    function test_reverts_TransferFromFailed() public {
        PermitChainFlushBundler bundler = new PermitChainFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        token.setReturnsFalseOnTransferFrom(true);
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("permit-chain.tf-false");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit-chain.tf-false");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        PermitChainFlushBundler.PermitArgs memory p = _signHappyPermit(token, bundler, owner, pk, amount);

        vm.expectRevert(PermitChainFlushBundler.TransferFromFailed.selector);
        bundler.permitDeployAndSpendThenFlushChain(p, salt, vb.initCode, vb.sigs, vb.proofs, _makeTargets(address(fwd)));

        assertEq(token.balanceOf(owner), amount);
        assertEq(token.nonces(owner), 0, "permit nonce should roll back");
    }

    function test_reverts_DeployFailed_onSaltCollision() public {
        PermitChainFlushBundler bundler = new PermitChainFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("permit-chain.collision");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit-chain.collision");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        vm.etch(vb.predicted, hex"6001");
        PermitChainFlushBundler.PermitArgs memory p = _signHappyPermit(token, bundler, owner, pk, amount);

        vm.expectRevert(PermitChainFlushBundler.DeployFailed.selector);
        bundler.permitDeployAndSpendThenFlushChain(p, salt, vb.initCode, vb.sigs, vb.proofs, _makeTargets(address(fwd)));

        assertEq(token.balanceOf(owner), amount);
        assertEq(token.nonces(owner), 0, "permit nonce should roll back");
    }
}
