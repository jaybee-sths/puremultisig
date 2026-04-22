// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * FlexFlushBundler 테스트 — flex vault + 3개 공식 어댑터 호환성 + 안전성 검증.
 *
 * v1 FlushBundler.t.sol의 flex 대응. 달라지는 부분은 `to`가 spend 시점 인자이며
 * 서명 digest에 바인딩된다는 점. tampered-to 공격 시 vault 내부에서 revert한다.
 */

import { Test } from "forge-std/Test.sol";
import {
    FlexFlushBundler
} from "../../../extensions/models/flex-custody/bundlers/flex-flush-bundler/FlexFlushBundler.sol";
import { LoggingForwarder } from "../../../extensions/common/adapters/logging-forwarder/LoggingForwarder.sol";
import { Splitter } from "../../../extensions/common/adapters/splitter/Splitter.sol";
import { FixedSplitter } from "../../../extensions/common/adapters/fixed-splitter/FixedSplitter.sol";
import { ERC20Mock } from "../../helpers/ERC20Mock.sol";

import { PureMultisigFlexFactory } from "../../../src/vaults/flex/FlexFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";
import { FlexVaultHarness } from "../../helpers/FlexVaultHarness.sol";

contract FlexFlushBundlerTest is Test {
    // 어댑터 이벤트 재선언 (vm.expectEmit 매칭용)
    event Forwarded(address indexed token, address indexed finalRecipient, uint256 amount, bytes32 indexed intentTag);
    event Split(address indexed token, uint256 totalAmount, bytes32 indexed intentTag);
    event FixedDistribution(address indexed token, uint256 received, uint256 remainder, bytes32 indexed intentTag);
    event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);

    bytes32 internal constant TAG = keccak256("flex-flush-bundler-poc");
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

    /// @dev flex intent를 빌드하고 예측 주소·서명·proof까지 준비. v1 FlushBundler
    ///      테스트의 _prepareVault와 구조 동일, digest 계산만 flex 헬퍼로 대체.
    function _prepareVault(
        FlexFlushBundler bundler,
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

    // -----------------------------------------------------------------------
    // 어댑터 1호: LoggingForwarder (ERC20, 단일 수령자)
    // -----------------------------------------------------------------------

    function test_atomic_flush_with_LoggingForwarder() public {
        FlexFlushBundler bundler = new FlexFlushBundler();
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), RA, TAG);

        uint256 amount = 500 ether;
        bytes32 salt = keccak256("flex.flush.logfwd");

        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        token.mint(vb.predicted, amount);

        vm.expectEmit(true, true, true, true, address(fwd));
        emit Forwarded(address(token), RA, amount, TAG);

        bundler.deployAndSpendThenFlush(salt, vb.initCode, address(fwd), vb.sigs, vb.proofs, address(fwd));

        assertEq(token.balanceOf(RA), amount);
        assertEq(token.balanceOf(address(fwd)), 0, "forwarder drained");
    }

    // -----------------------------------------------------------------------
    // 어댑터 2호: Splitter (ERC20, 비율 분배)
    // -----------------------------------------------------------------------

    function test_atomic_flush_with_Splitter() public {
        FlexFlushBundler bundler = new FlexFlushBundler();
        ERC20Mock token = new ERC20Mock();

        address[] memory recips = new address[](3);
        (recips[0], recips[1], recips[2]) = (RA, RB, RC);
        uint256[] memory shares = new uint256[](3);
        (shares[0], shares[1], shares[2]) = (40, 35, 25);
        Splitter sp = new Splitter(address(token), recips, shares, TAG);

        uint256 amount = 1000;
        bytes32 salt = keccak256("flex.flush.splitter");

        VaultBundle memory vb = _prepareVault(bundler, address(token), address(sp), amount, salt);
        token.mint(vb.predicted, amount);

        vm.expectEmit(true, false, true, true, address(sp));
        emit Split(address(token), amount, TAG);

        bundler.deployAndSpendThenFlush(salt, vb.initCode, address(sp), vb.sigs, vb.proofs, address(sp));

        assertEq(token.balanceOf(RA), 400);
        assertEq(token.balanceOf(RB), 350);
        assertEq(token.balanceOf(RC), 250);
        assertEq(token.balanceOf(address(sp)), 0);
    }

    // -----------------------------------------------------------------------
    // 어댑터 3호: FixedSplitter (P2P Model 3 릴리스 방향 시나리오)
    // -----------------------------------------------------------------------

    function test_atomic_flush_with_FixedSplitter_releaseDirection() public {
        FlexFlushBundler bundler = new FlexFlushBundler();
        ERC20Mock token = new ERC20Mock();

        // Model 3 릴리스 방향: B → A(buyer) 990 + Platform(remainder) 20. 거래액 1010.
        address[] memory recips = new address[](1);
        recips[0] = RA;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 990;
        FixedSplitter fs = new FixedSplitter(address(token), recips, amounts, REMAINDER_R, TAG);

        uint256 vaultAmount = 1010;
        bytes32 salt = keccak256("flex.flush.release");

        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fs), vaultAmount, salt);
        token.mint(vb.predicted, vaultAmount);

        vm.expectEmit(true, false, true, true, address(fs));
        emit FixedDistribution(address(token), 1010, 20, TAG);
        vm.expectEmit(true, true, true, true, address(fs));
        emit Paid(address(token), RA, 990, TAG);
        vm.expectEmit(true, true, true, true, address(fs));
        emit Paid(address(token), REMAINDER_R, 20, TAG);

        bundler.deployAndSpendThenFlush(salt, vb.initCode, address(fs), vb.sigs, vb.proofs, address(fs));

        assertEq(token.balanceOf(RA), 990);
        assertEq(token.balanceOf(REMAINDER_R), 20);
        assertEq(token.balanceOf(address(fs)), 0);
    }

    // -----------------------------------------------------------------------
    // Model 3 환불 방향: 같은 볼트 구성으로 다른 to(= seller 복귀) 서명 시나리오
    // 수수료 공제 없음을 확인하기 위해 FixedSplitter가 아니라 LoggingForwarder 사용
    // -----------------------------------------------------------------------

    function test_atomic_flush_with_LoggingForwarder_refundDirection() public {
        FlexFlushBundler bundler = new FlexFlushBundler();
        ERC20Mock token = new ERC20Mock();

        address seller = address(0xB0B);
        // 환불은 수수료 공제 없음 — seller가 입금한 전액 1010을 그대로 되돌림.
        LoggingForwarder refundFwd = new LoggingForwarder(address(token), seller, TAG);

        uint256 vaultAmount = 1010;
        bytes32 salt = keccak256("flex.flush.refund");

        VaultBundle memory vb = _prepareVault(bundler, address(token), address(refundFwd), vaultAmount, salt);
        token.mint(vb.predicted, vaultAmount);

        vm.expectEmit(true, true, true, true, address(refundFwd));
        emit Forwarded(address(token), seller, vaultAmount, TAG);

        bundler.deployAndSpendThenFlush(salt, vb.initCode, address(refundFwd), vb.sigs, vb.proofs, address(refundFwd));

        assertEq(token.balanceOf(seller), vaultAmount, "seller did not receive full refund");
        assertEq(token.balanceOf(address(refundFwd)), 0);
    }

    // -----------------------------------------------------------------------
    // Error: 릴레이어가 `to` 파라미터를 변조 → vault 서명 검증 실패 → 전체 revert.
    // -----------------------------------------------------------------------

    function test_reverts_whenCallerTampersWithTo() public {
        FlexFlushBundler bundler = new FlexFlushBundler();
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder legitFwd = new LoggingForwarder(address(token), RA, TAG);
        LoggingForwarder attackerFwd = new LoggingForwarder(address(token), address(0xBAD), TAG);

        uint256 amount = 100 ether;
        bytes32 salt = keccak256("flex.flush.tamper");

        // 서명은 legitFwd에 바인딩.
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(legitFwd), amount, salt);
        token.mint(vb.predicted, amount);

        // 공격자가 attackerFwd로 리다이렉트 시도. vault 내부 digest mismatch → revert.
        vm.expectRevert();
        bundler.deployAndSpendThenFlush(
            salt, vb.initCode, address(attackerFwd), vb.sigs, vb.proofs, address(attackerFwd)
        );
    }

    // -----------------------------------------------------------------------
    // Error: flush 대상이 IFlushable을 구현하지 않음 → 전체 revert
    //       (vault spend는 이미 이뤄졌으나 flush 실패로 tx revert → 볼트 배포도 롤백)
    // -----------------------------------------------------------------------

    function test_reverts_whenAdapterLacksFlush() public {
        FlexFlushBundler bundler = new FlexFlushBundler();
        ERC20Mock token = new ERC20Mock();

        // 단순 EOA-like 주소 — flush() 없음.
        address eoa = address(0xCAFE);

        uint256 amount = 100 ether;
        bytes32 salt = keccak256("flex.flush.noiface");

        VaultBundle memory vb = _prepareVault(bundler, address(token), eoa, amount, salt);
        token.mint(vb.predicted, amount);

        vm.expectRevert();
        bundler.deployAndSpendThenFlush(salt, vb.initCode, eoa, vb.sigs, vb.proofs, eoa);
    }

    // -----------------------------------------------------------------------
    // Error: CREATE2 salt 충돌 → DeployFailed
    // -----------------------------------------------------------------------

    function test_reverts_DeployFailed_onSaltCollision() public {
        FlexFlushBundler bundler = new FlexFlushBundler();
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), RA, TAG);

        uint256 amount = 100 ether;
        bytes32 salt = keccak256("flex.flush.saltcollision");

        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        vm.etch(vb.predicted, hex"6001");

        vm.expectRevert(FlexFlushBundler.DeployFailed.selector);
        bundler.deployAndSpendThenFlush(salt, vb.initCode, address(fwd), vb.sigs, vb.proofs, address(fwd));
    }
}
