// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * PermitFlushBundler 테스트.
 *
 * PermitBundler 테스트(permit 경로)와 FlushBundler 테스트(3-adapter 호환)의 합성.
 * 주요 검증 축:
 *   - Happy path with FixedSplitter (P2P 시나리오 대표)
 *   - Happy path with Splitter · LoggingForwarder (IFlushable 보편 호환)
 *   - 각 단계 실패 시 원자 롤백 (permit nonce 롤백 포함)
 */

import { Test } from "forge-std/Test.sol";
import {
    PermitFlushBundler
} from "../../../extensions/models/ephemeral-permit/bundlers/permit-flush-bundler/PermitFlushBundler.sol";
import { ERC20PermitMock } from "../../helpers/ERC20PermitMock.sol";

import { FixedSplitter } from "../../../extensions/common/adapters/fixed-splitter/FixedSplitter.sol";
import { Splitter } from "../../../extensions/common/adapters/splitter/Splitter.sol";
import { LoggingForwarder } from "../../../extensions/common/adapters/logging-forwarder/LoggingForwarder.sol";

import { EphemeralMultisigSpend } from "../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";
import { PureMultisigFactory } from "../../../src/vaults/ephemeral/MultisigFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";

contract PermitFlushBundlerTest is Test {
    bytes32 internal constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    // 어댑터 이벤트 재선언 (vm.expectEmit 매칭용)
    event FixedDistribution(address indexed token, uint256 received, uint256 remainder, bytes32 indexed intentTag);
    event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);
    event Forwarded(address indexed token, address indexed finalRecipient, uint256 amount, bytes32 indexed intentTag);
    event Split(address indexed token, uint256 totalAmount, bytes32 indexed intentTag);

    uint256 internal constant THRESHOLD = 3;
    uint256 internal constant N_SIGNERS = 5;
    bytes32 internal constant TAG = keccak256("permit-flush-poc");

    address internal constant BUYER = address(0xA1);
    address internal constant PLATFORM = address(0xDEADBEEF);

    // --- permit 서명 헬퍼 (PermitBundler 테스트와 동일 패턴) ------------------

    struct PermitInputs {
        address token;
        address owner;
        uint256 ownerPk;
        address spender;
        uint256 value;
        uint256 deadline;
    }

    function _signPermit(PermitInputs memory p) internal view returns (PermitFlushBundler.PermitArgs memory args) {
        bytes32 ds = ERC20PermitMock(p.token).DOMAIN_SEPARATOR();
        uint256 nonce = ERC20PermitMock(p.token).nonces(p.owner);
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, p.owner, p.spender, p.value, nonce, p.deadline));
        bytes32 digest = keccak256(abi.encodePacked(bytes2(0x1901), ds, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(p.ownerPk, digest);
        args = PermitFlushBundler.PermitArgs({
            token: p.token, owner: p.owner, amount: p.value, deadline: p.deadline, v: v, r: r, s: s
        });
    }

    // --- vault intent 준비 ----------------------------------------------------

    struct VaultBundle {
        address predicted;
        bytes initCode;
        bytes[] sigs;
        bytes32[][] proofs;
    }

    function _prepareVault(
        PermitFlushBundler bundler,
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
    // Happy path: P2P 시나리오 재현 (FixedSplitter)
    // -----------------------------------------------------------------------

    function test_p2p_scenario_with_FixedSplitter() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        // docs/scenarios/p2p-trading-platform.md 예시 수치 그대로:
        //   B(seller) 입금 1010, A(buyer) 수령 990, Platform 수수료 20.
        address[] memory recips = new address[](1);
        recips[0] = BUYER;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 990;
        FixedSplitter fs = new FixedSplitter(address(token), recips, amounts, PLATFORM, TAG);

        (address seller, uint256 sellerPk) = makeAddrAndKey("seller.B");
        uint256 depositAmount = 1010;
        token.mint(seller, depositAmount);

        bytes32 salt = keccak256("p2p.trade.001");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fs), depositAmount, salt);

        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: seller,
                ownerPk: sellerPk,
                spender: address(bundler),
                value: depositAmount,
                deadline: block.timestamp + 1 hours
            })
        );

        // 한 tx 안에서 분배·이벤트가 모두 일어나야 함.
        vm.expectEmit(true, false, true, true, address(fs));
        emit FixedDistribution(address(token), 1010, 20, TAG);
        vm.expectEmit(true, true, true, true, address(fs));
        emit Paid(address(token), BUYER, 990, TAG);
        vm.expectEmit(true, true, true, true, address(fs));
        emit Paid(address(token), PLATFORM, 20, TAG);

        address vault = bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(fs));

        assertEq(vault, vb.predicted, "deployed address mismatch");
        assertEq(token.balanceOf(BUYER), 990, "buyer net");
        assertEq(token.balanceOf(PLATFORM), 20, "platform fee");
        assertEq(token.balanceOf(seller), 0, "seller drained");
        assertEq(token.balanceOf(address(fs)), 0, "adapter drained");
        assertEq(token.nonces(seller), 1, "permit nonce consumed");
    }

    function test_permitDeployAndSpendThenFlush_tolerates_frontRunPermit_whenAllowanceExists() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("seller.front-run.flush");
        uint256 amount = 500;
        token.mint(owner, amount);

        bytes32 salt = keccak256("pf.front-run");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        // 제3자가 같은 permit 서명을 먼저 제출해 nonce를 소모한다. 번들러는
        // permit 재호출 실패를 보더라도 이미 충분한 allowance가 있으면 계속 진행한다.
        token.permit(p.owner, address(bundler), p.amount, p.deadline, p.v, p.r, p.s);
        assertEq(token.nonces(owner), 1, "front-run permit should consume nonce");
        assertEq(token.allowance(owner, address(bundler)), amount, "front-run permit should grant allowance");

        vm.expectEmit(true, true, true, true, address(fwd));
        emit Forwarded(address(token), BUYER, amount, TAG);

        address vault = bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(fwd));

        assertEq(vault, vb.predicted, "deployed address mismatch");
        assertEq(token.balanceOf(BUYER), amount, "buyer did not receive funds");
        assertEq(token.balanceOf(owner), 0, "owner balance should be drained");
        assertEq(token.balanceOf(address(fwd)), 0, "adapter drained");
        assertEq(token.allowance(owner, address(bundler)), 0, "allowance should be consumed");
        assertEq(token.nonces(owner), 1, "bundler must not require a second permit nonce");
    }

    // -----------------------------------------------------------------------
    // Happy path: Splitter (비율 분배) 호환성
    // -----------------------------------------------------------------------

    function test_happy_with_Splitter() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        address[] memory recips = new address[](2);
        (recips[0], recips[1]) = (BUYER, PLATFORM);
        uint256[] memory shares = new uint256[](2);
        (shares[0], shares[1]) = (99, 1); // 99:1
        Splitter sp = new Splitter(address(token), recips, shares, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("seller.split");
        uint256 amount = 1000;
        token.mint(owner, amount);

        bytes32 salt = keccak256("pf.split");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(sp), amount, salt);
        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(sp));

        // shares=99:1, amount=1000 → BUYER 990, PLATFORM 10
        assertEq(token.balanceOf(BUYER), 990);
        assertEq(token.balanceOf(PLATFORM), 10);
    }

    // -----------------------------------------------------------------------
    // Happy path: LoggingForwarder (단일 수령자) 호환성
    // -----------------------------------------------------------------------

    function test_happy_with_LoggingForwarder() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("seller.logfwd");
        uint256 amount = 500;
        token.mint(owner, amount);

        bytes32 salt = keccak256("pf.logfwd");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        vm.expectEmit(true, true, true, true, address(fwd));
        emit Forwarded(address(token), BUYER, amount, TAG);

        bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(fwd));

        assertEq(token.balanceOf(BUYER), amount);
        assertEq(token.balanceOf(address(fwd)), 0);
    }

    // -----------------------------------------------------------------------
    // Error: permit 만료
    // -----------------------------------------------------------------------

    function test_reverts_PermitExpired() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("owner.expired");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("pf.expired");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);

        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp
            })
        );
        vm.warp(block.timestamp + 1);

        vm.expectRevert(ERC20PermitMock.PermitExpired.selector);
        bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(fwd));
    }

    // -----------------------------------------------------------------------
    // Error: permit 서명 불일치
    // -----------------------------------------------------------------------

    function test_reverts_InvalidPermitSignature() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("owner.badsig");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("pf.badsig");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);

        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );
        p.amount = amount + 1; // 서명된 value와 불일치

        vm.expectRevert(ERC20PermitMock.InvalidPermitSignature.selector);
        bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(fwd));
    }

    // -----------------------------------------------------------------------
    // Error: transferFrom false
    // -----------------------------------------------------------------------

    function test_reverts_TransferFromFailed() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        token.setReturnsFalseOnTransferFrom(true);
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("owner.tf");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("pf.tf");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);
        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        vm.expectRevert(PermitFlushBundler.TransferFromFailed.selector);
        bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(fwd));
    }

    // -----------------------------------------------------------------------
    // Error: salt 충돌
    // -----------------------------------------------------------------------

    function test_reverts_DeployFailed_onSaltCollision() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        LoggingForwarder fwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("owner.collide");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("pf.collide");
        VaultBundle memory vb = _prepareVault(bundler, address(token), address(fwd), amount, salt);

        vm.etch(vb.predicted, hex"6001");

        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        vm.expectRevert(PermitFlushBundler.DeployFailed.selector);
        bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(fwd));
    }

    // -----------------------------------------------------------------------
    // Error: flush 대상이 빈 어댑터 → NoBalance → 전체 롤백 + nonce 복원
    // -----------------------------------------------------------------------

    function test_reverts_when_flush_target_empty_and_nonce_rolls_back() public {
        PermitFlushBundler bundler = new PermitFlushBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        // 볼트 TO는 EOA인데 flush 대상은 별개의 빈 어댑터.
        LoggingForwarder strandedFwd = new LoggingForwarder(address(token), BUYER, TAG);

        (address owner, uint256 pk) = makeAddrAndKey("owner.noflush");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("pf.noflush");
        // 볼트가 TO=BUYER로 전송하므로 strandedFwd에는 자산이 가지 않음 → flush() NoBalance.
        VaultBundle memory vb = _prepareVault(bundler, address(token), BUYER, amount, salt);

        PermitFlushBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        vm.expectRevert(LoggingForwarder.NoBalance.selector);
        bundler.permitDeployAndSpendThenFlush(p, salt, vb.initCode, vb.sigs, vb.proofs, address(strandedFwd));

        // 원자성 검증: 전체 롤백으로 owner 잔액·nonce 복원.
        assertEq(token.balanceOf(owner), amount, "owner balance restored");
        assertEq(token.nonces(owner), 0, "permit nonce rolled back");
        assertEq(token.balanceOf(BUYER), 0, "BUYER should not have received anything");
    }
}
