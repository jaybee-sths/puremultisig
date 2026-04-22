// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * FlushBundler 테스트 — 3개 공식 어댑터와의 보편 호환성을 검증.
 *
 * 각 어댑터(LoggingForwarder / Splitter / FixedSplitter)에 대해 path c 사전-펀딩
 * 시나리오에서 deploy + spend + flush가 원자적으로 수행되는지 확인.
 */

import { Test } from "forge-std/Test.sol";
import { FlushBundler } from "../../../extensions/models/ephemeral-escrow/bundlers/flush-bundler/FlushBundler.sol";
import { LoggingForwarder } from "../../../extensions/common/adapters/logging-forwarder/LoggingForwarder.sol";
import { Splitter } from "../../../extensions/common/adapters/splitter/Splitter.sol";
import { FixedSplitter } from "../../../extensions/common/adapters/fixed-splitter/FixedSplitter.sol";
import { ERC20Mock } from "../../helpers/ERC20Mock.sol";

import { PureMultisigFactory } from "../../../src/vaults/ephemeral/MultisigFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";

contract FlushBundlerTest is Test {
    // 어댑터들의 이벤트 재선언 (vm.expectEmit 매칭용).
    event Forwarded(address indexed token, address indexed finalRecipient, uint256 amount, bytes32 indexed intentTag);
    event Split(address indexed token, uint256 totalAmount, bytes32 indexed intentTag);
    event FixedDistribution(address indexed token, uint256 received, uint256 remainder, bytes32 indexed intentTag);
    event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);

    bytes32 internal constant TAG = keccak256("flush-bundler-poc");
    uint256 internal constant THRESHOLD = 3;
    uint256 internal constant N_SIGNERS = 5;

    address internal constant RA = address(0xA1);
    address internal constant RB = address(0xB2);
    address internal constant RC = address(0xC3);
    address internal constant REMAINDER_R = address(0xDEAD);

    struct VaultBundle {
        address predicted;
        bytes initCode;
        bytes[] sigs;
        bytes32[][] proofs;
    }

    function _prepareVault(
        FlushBundler bundler,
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

    // -----------------------------------------------------------------------
    // 어댑터 1호: LoggingForwarder (ERC20, 단일 수령자)
    // -----------------------------------------------------------------------

    function test_atomic_flush_with_LoggingForwarder() public {
        FlushBundler bundler = new FlushBundler();
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), RA, TAG);

        uint256 amount = 500 ether;
        bytes32 salt = keccak256("flush.logfwd");

        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);

        // path c: 예측 주소로 직접 펀딩.
        token.mint(vb.predicted, amount);

        // 한 tx 안에서 Forwarded 이벤트가 반드시 발행되어야 함 —
        // FlushBundler 없이 BundlerHelper만 쓰면 이 시점엔 아직 flush 전이라 이벤트 없음.
        vm.expectEmit(true, true, true, true, address(fwd));
        emit Forwarded(address(token), RA, amount, TAG);

        bundler.deployAndSpendThenFlush(salt, vb.initCode, vb.sigs, vb.proofs, address(fwd));

        assertEq(token.balanceOf(RA), amount);
        assertEq(token.balanceOf(address(fwd)), 0, "forwarder drained");
    }

    // -----------------------------------------------------------------------
    // 어댑터 2호: Splitter (ERC20, 비율 분배)
    // -----------------------------------------------------------------------

    function test_atomic_flush_with_Splitter() public {
        FlushBundler bundler = new FlushBundler();
        ERC20Mock token = new ERC20Mock();

        address[] memory recips = new address[](3);
        (recips[0], recips[1], recips[2]) = (RA, RB, RC);
        uint256[] memory shares = new uint256[](3);
        (shares[0], shares[1], shares[2]) = (40, 35, 25);
        Splitter sp = new Splitter(address(token), recips, shares, TAG);

        uint256 amount = 1000;
        bytes32 salt = keccak256("flush.splitter");

        VaultBundle memory vb = _prepareVault(bundler, address(token), address(sp), amount, salt);
        token.mint(vb.predicted, amount);

        // Split 이벤트가 한 tx 안에서 발행되는지 확인.
        vm.expectEmit(true, false, true, true, address(sp));
        emit Split(address(token), amount, TAG);

        bundler.deployAndSpendThenFlush(salt, vb.initCode, vb.sigs, vb.proofs, address(sp));

        assertEq(token.balanceOf(RA), 400);
        assertEq(token.balanceOf(RB), 350);
        assertEq(token.balanceOf(RC), 250);
        assertEq(token.balanceOf(address(sp)), 0);
    }

    // -----------------------------------------------------------------------
    // 어댑터 3호: FixedSplitter (ERC20, 절대값 + 잔여분)
    // -----------------------------------------------------------------------

    function test_atomic_flush_with_FixedSplitter() public {
        FlushBundler bundler = new FlushBundler();
        ERC20Mock token = new ERC20Mock();

        address[] memory recips = new address[](3);
        (recips[0], recips[1], recips[2]) = (RA, RB, RC);
        uint256[] memory amounts = new uint256[](3);
        (amounts[0], amounts[1], amounts[2]) = (100, 50, 30);
        FixedSplitter fs = new FixedSplitter(address(token), recips, amounts, REMAINDER_R, TAG);

        uint256 vaultAmount = 300; // TOTAL_FIXED=180, remainder=120
        bytes32 salt = keccak256("flush.fixedsplitter");

        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fs), vaultAmount, salt);
        token.mint(vb.predicted, vaultAmount);

        vm.expectEmit(true, false, true, true, address(fs));
        emit FixedDistribution(address(token), vaultAmount, 120, TAG);

        bundler.deployAndSpendThenFlush(salt, vb.initCode, vb.sigs, vb.proofs, address(fs));

        assertEq(token.balanceOf(RA), 100);
        assertEq(token.balanceOf(RB), 50);
        assertEq(token.balanceOf(RC), 30);
        assertEq(token.balanceOf(REMAINDER_R), 120);
        assertEq(token.balanceOf(address(fs)), 0);
    }

    // -----------------------------------------------------------------------
    // Error: 볼트는 TO X로 보냈는데 flush는 Y에 호출 → Y의 NoBalance 전파
    // -----------------------------------------------------------------------

    function test_reverts_when_flush_target_has_no_balance() public {
        FlushBundler bundler = new FlushBundler();
        ERC20Mock token = new ERC20Mock();

        // 볼트 TO는 RA(EOA). flush 대상은 별도의 LoggingForwarder — 자산이 온 적 없으므로
        // flush()가 NoBalance revert.
        LoggingForwarder strandedFwd = new LoggingForwarder(address(token), RC, TAG);

        uint256 amount = 100;
        bytes32 salt = keccak256("flush.mismatch");
        VaultBundle memory vb = _prepareVault(bundler, address(token), RA, amount, salt);
        token.mint(vb.predicted, amount);

        vm.expectRevert(LoggingForwarder.NoBalance.selector);
        bundler.deployAndSpendThenFlush(salt, vb.initCode, vb.sigs, vb.proofs, address(strandedFwd));

        // 엄격 모드 확인: 전체 tx 롤백되어 RA도 자금을 받지 않음.
        assertEq(token.balanceOf(RA), 0, "strict mode: spend rolled back with flush");
    }

    // -----------------------------------------------------------------------
    // Error: salt 충돌
    // -----------------------------------------------------------------------

    function test_reverts_DeployFailed_onSaltCollision() public {
        FlushBundler bundler = new FlushBundler();
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), RA, TAG);

        uint256 amount = 100;
        bytes32 salt = keccak256("flush.collision");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        token.mint(vb.predicted, amount);

        vm.etch(vb.predicted, hex"6001");

        vm.expectRevert(FlushBundler.DeployFailed.selector);
        bundler.deployAndSpendThenFlush(salt, vb.initCode, vb.sigs, vb.proofs, address(fwd));
    }
}
