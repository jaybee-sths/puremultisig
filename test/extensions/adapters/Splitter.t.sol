// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * Splitter 테스트.
 *
 * LoggingForwarder 테스트와 동일 레이아웃(Unit / Error / E2E-with-core).
 * 새로 추가된 축은 "분배 수학" — 반올림 · dust · shares[i]==0 케이스 · N명 분배.
 */

import { Test } from "forge-std/Test.sol";
import { Splitter } from "../../../extensions/common/adapters/splitter/Splitter.sol";
import { ERC20Mock } from "../../helpers/ERC20Mock.sol";

import { BundlerHelper } from "../../../src/vaults/ephemeral/BundlerHelper.sol";
import { PureMultisigFactory } from "../../../src/vaults/ephemeral/MultisigFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";

contract SplitterTest is Test {
    // 대상 컨트랙트와 동일 시그니처로 재선언 (vm.expectEmit 매칭용).
    event Split(address indexed token, uint256 totalAmount, bytes32 indexed intentTag);
    event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);

    bytes32 internal constant TAG = keccak256("splitter-poc");

    address internal constant A = address(0xA1);
    address internal constant B = address(0xB2);
    address internal constant C = address(0xC3);

    // --- 작은 헬퍼 --------------------------------------------------------------

    function _r3() internal pure returns (address[] memory r) {
        r = new address[](3);
        (r[0], r[1], r[2]) = (A, B, C);
    }

    function _s(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory s) {
        s = new uint256[](3);
        (s[0], s[1], s[2]) = (a, b, c);
    }

    // --- Unit: constructor / immutables ---------------------------------------

    function test_immutables_and_public_views() public {
        Splitter sp = new Splitter(address(0), _r3(), _s(40, 35, 25), TAG);
        assertEq(sp.TOKEN(), address(0));
        assertEq(sp.INTENT_TAG(), TAG);
        assertEq(sp.TOTAL_SHARES(), 100);
        assertEq(sp.recipientsLength(), 3);

        (address r0, uint256 sh0) = sp.recipientAt(0);
        assertEq(r0, A);
        assertEq(sh0, 40);

        (address r1, uint256 sh1) = sp.recipientAt(1);
        assertEq(r1, B);
        assertEq(sh1, 35);
    }

    function test_constructor_reverts_EmptyRecipients() public {
        address[] memory r = new address[](0);
        uint256[] memory s = new uint256[](0);
        vm.expectRevert(Splitter.EmptyRecipients.selector);
        new Splitter(address(0), r, s, TAG);
    }

    function test_constructor_reverts_LengthMismatch() public {
        address[] memory r = _r3();
        uint256[] memory s = new uint256[](2);
        s[0] = 50;
        s[1] = 50;
        vm.expectRevert(Splitter.LengthMismatch.selector);
        new Splitter(address(0), r, s, TAG);
    }

    function test_constructor_reverts_ZeroTotalShares() public {
        vm.expectRevert(Splitter.ZeroTotalShares.selector);
        new Splitter(address(0), _r3(), _s(0, 0, 0), TAG);
    }

    function test_constructor_reverts_SelfRecipient() public {
        // 다음 CREATE로 배포될 Splitter의 최종 주소를 미리 계산해서
        // recipients에 끼워 넣으면, 생성자 안의 `address(this)`가 바로 그 주소와
        // 일치하므로 SelfRecipient revert가 뜬다. foundry는 CREATE 주소 예측
        // 치트코드를 제공한다.
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        address[] memory r = new address[](3);
        r[0] = A;
        r[1] = predicted; // 자기 자신
        r[2] = C;
        vm.expectRevert(Splitter.SelfRecipient.selector);
        new Splitter(address(0), r, _s(1, 1, 1), TAG);
    }

    // --- Unit: ETH happy path (receive) — dust 없는 완벽 분배 ------------------

    function test_receive_ETH_exact_split() public {
        Splitter sp = new Splitter(address(0), _r3(), _s(40, 35, 25), TAG);

        // 100 wei라는 작은 단위로 맞춰 정확히 나눠떨어지게.
        uint256 amount = 100; // 40 / 35 / 25 wei가 각자에게.

        // 이벤트 순서 검증: Split(요약) → Paid(i=1) → Paid(i=2) → Paid(i=0, +dust=0)
        vm.expectEmit(true, false, true, true, address(sp));
        emit Split(address(0), amount, TAG);
        vm.expectEmit(true, true, true, true, address(sp));
        emit Paid(address(0), B, 35, TAG);
        vm.expectEmit(true, true, true, true, address(sp));
        emit Paid(address(0), C, 25, TAG);
        vm.expectEmit(true, true, true, true, address(sp));
        emit Paid(address(0), A, 40, TAG);

        (bool ok,) = address(sp).call{ value: amount }("");
        assertTrue(ok, "receive reverted");

        assertEq(A.balance, 40);
        assertEq(B.balance, 35);
        assertEq(C.balance, 25);
        assertEq(address(sp).balance, 0);
    }

    // --- Unit: dust가 A에게 흡수되는지 -----------------------------------------

    function test_receive_ETH_dust_goes_to_first_recipient() public {
        // shares 1/1/1, amount 10 → 몫 3/3/3, 합 9, dust 1. 0번(A)이 3+1=4.
        Splitter sp = new Splitter(address(0), _r3(), _s(1, 1, 1), TAG);
        (bool ok,) = address(sp).call{ value: 10 }("");
        assertTrue(ok);
        assertEq(A.balance, 4, "A should absorb dust");
        assertEq(B.balance, 3);
        assertEq(C.balance, 3);
        assertEq(address(sp).balance, 0, "no residual");
    }

    // --- Unit: shares[i] == 0인 수령자가 섞여 있을 때 --------------------------

    function test_receive_ETH_with_zero_share() public {
        // shares 50/0/50, amount 100. B는 0 받음(이벤트는 여전히 발행).
        Splitter sp = new Splitter(address(0), _r3(), _s(50, 0, 50), TAG);

        vm.expectEmit(true, false, true, true, address(sp));
        emit Split(address(0), 100, TAG);
        vm.expectEmit(true, true, true, true, address(sp));
        emit Paid(address(0), B, 0, TAG); // 0-amount 이벤트도 발행된다
        vm.expectEmit(true, true, true, true, address(sp));
        emit Paid(address(0), C, 50, TAG);
        vm.expectEmit(true, true, true, true, address(sp));
        emit Paid(address(0), A, 50, TAG);

        (bool ok,) = address(sp).call{ value: 100 }("");
        assertTrue(ok);
        assertEq(A.balance, 50);
        assertEq(B.balance, 0);
        assertEq(C.balance, 50);
    }

    // --- Unit: ERC20 happy path (flush) ----------------------------------------

    function test_flush_ERC20() public {
        ERC20Mock t = new ERC20Mock();
        Splitter sp = new Splitter(address(t), _r3(), _s(40, 35, 25), TAG);

        t.mint(address(sp), 1000 ether);

        sp.flush();

        assertEq(t.balanceOf(A), 400 ether);
        assertEq(t.balanceOf(B), 350 ether);
        assertEq(t.balanceOf(C), 250 ether);
        assertEq(t.balanceOf(address(sp)), 0);
    }

    // --- Unit: ETH residual flush ----------------------------------------------

    function test_flush_ETH_residual() public {
        Splitter sp = new Splitter(address(0), _r3(), _s(40, 35, 25), TAG);
        vm.deal(address(sp), 100);
        sp.flush();
        assertEq(A.balance, 40);
        assertEq(B.balance, 35);
        assertEq(C.balance, 25);
    }

    // --- Error paths -----------------------------------------------------------

    function test_receive_reverts_WrongAssetMode_onERC20Instance() public {
        ERC20Mock t = new ERC20Mock();
        Splitter sp = new Splitter(address(t), _r3(), _s(1, 1, 1), TAG);
        vm.expectRevert(Splitter.WrongAssetMode.selector);
        (bool ok,) = address(sp).call{ value: 1 ether }("");
        ok;
    }

    function test_flush_reverts_NoBalance_ETH() public {
        Splitter sp = new Splitter(address(0), _r3(), _s(1, 1, 1), TAG);
        vm.expectRevert(Splitter.NoBalance.selector);
        sp.flush();
    }

    function test_flush_reverts_NoBalance_ERC20() public {
        ERC20Mock t = new ERC20Mock();
        Splitter sp = new Splitter(address(t), _r3(), _s(1, 1, 1), TAG);
        vm.expectRevert(Splitter.NoBalance.selector);
        sp.flush();
    }

    function test_flush_reverts_TransferFailed_ERC20ReturnsFalse() public {
        ERC20Mock t = new ERC20Mock();
        Splitter sp = new Splitter(address(t), _r3(), _s(1, 1, 1), TAG);
        t.mint(address(sp), 100 ether);
        t.setReturnsFalse(true);
        vm.expectRevert(Splitter.TransferFailed.selector);
        sp.flush();
    }

    function test_receive_reverts_TransferFailed_whenFirstRecipientReverts() public {
        // A(0번)가 revert하면 분배 실패. partial 분배 방지 확인.
        RevertingReceiver bad = new RevertingReceiver();
        address[] memory r = new address[](3);
        r[0] = address(bad);
        r[1] = B;
        r[2] = C;
        Splitter sp = new Splitter(address(0), r, _s(40, 35, 25), TAG);

        vm.expectRevert(Splitter.TransferFailed.selector);
        (bool ok,) = address(sp).call{ value: 100 }("");
        ok;

        // revert가 맞다면 B/C의 잔액은 0이어야 한다(EVM이 상태 롤백).
        assertEq(B.balance, 0);
        assertEq(C.balance, 0);
    }

    // -----------------------------------------------------------------------
    // E2E: 볼트가 Splitter를 TO로 삼아 분배
    // -----------------------------------------------------------------------

    function _prepareE2E(
        BundlerHelper bundler,
        address token,
        address to,
        uint256 amount,
        uint256 expiresAt,
        uint256 threshold,
        bytes32 salt
    )
        internal
        returns (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs)
    {
        VaultHarness.Signer[] memory signers = VaultHarness.makeSigners(vm, 5);
        bytes32[] memory leaves = VaultHarness.leavesFor(signers);
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32 root = MerkleHelper.root(layers);

        initCode = PureMultisigFactory.computeInitCode(token, to, amount, expiresAt, root, threshold);
        predicted = PureMultisigFactory.predictAddress(address(bundler), salt, initCode);

        VaultHarness.Intent memory intent = VaultHarness.Intent({
            token: token, to: to, amount: amount, expiresAt: expiresAt, signersRoot: root, threshold: threshold
        });

        bytes32 ds = VaultHarness.computeDomainSeparator(block.chainid, predicted);
        bytes32 d = VaultHarness.digest(intent, ds);

        sigs = new bytes[](threshold);
        proofs = new bytes32[][](threshold);
        for (uint256 i = 0; i < threshold; i++) {
            sigs[i] = VaultHarness.sign(vm, signers[i].pk, d);
            proofs[i] = MerkleHelper.proofFor(layers, i);
        }
    }

    function test_e2e_ETH_vault_to_splitter() public {
        Splitter sp = new Splitter(address(0), _r3(), _s(40, 35, 25), TAG);
        BundlerHelper bundler = new BundlerHelper();

        uint256 amount = 1 ether; // 1e18 wei → 40%/35%/25% 완전 정수 분배

        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) = _prepareE2E(
            bundler, address(0), address(sp), amount, block.timestamp + 1 hours, 3, keccak256("e2e.eth.split")
        );

        vm.deal(predicted, amount);
        bundler.deployAndSpend(keccak256("e2e.eth.split"), initCode, sigs, proofs);

        assertEq(A.balance, 0.4 ether);
        assertEq(B.balance, 0.35 ether);
        assertEq(C.balance, 0.25 ether);
        assertEq(address(sp).balance, 0);
    }

    function test_e2e_ERC20_vault_plus_flush_to_splitter() public {
        ERC20Mock token = new ERC20Mock();
        Splitter sp = new Splitter(address(token), _r3(), _s(1, 1, 1), TAG);
        BundlerHelper bundler = new BundlerHelper();

        // 100으로 잡아 dust=1이 A에게 쌓이는 시나리오까지 e2e에서 확인.
        uint256 amount = 100;

        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) = _prepareE2E(
            bundler, address(token), address(sp), amount, block.timestamp + 1 hours, 3, keccak256("e2e.erc20.split")
        );

        token.mint(predicted, amount);

        bundler.deployAndSpend(keccak256("e2e.erc20.split"), initCode, sigs, proofs);
        assertEq(token.balanceOf(address(sp)), amount, "splitter holds ERC20 before flush");

        sp.flush();

        assertEq(token.balanceOf(A), 34); // 33 + dust 1
        assertEq(token.balanceOf(B), 33);
        assertEq(token.balanceOf(C), 33);
        assertEq(token.balanceOf(address(sp)), 0);
    }
}

/// @dev receive에서 revert하는 스텁. TransferFailed 경로 확인용.
contract RevertingReceiver {
    receive() external payable {
        revert("nope");
    }
}
