// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * FixedSplitter 테스트. Splitter 레이아웃(Unit / Error / E2E-with-core) 그대로.
 * 새 축: received vs TOTAL_FIXED의 3가지 관계 (정확 / 초과 / 부족).
 */

import { Test } from "forge-std/Test.sol";
import { FixedSplitter } from "../../../extensions/common/adapters/fixed-splitter/FixedSplitter.sol";
import { ERC20Mock } from "../../helpers/ERC20Mock.sol";

import { BundlerHelper } from "../../../src/vaults/ephemeral/BundlerHelper.sol";
import { PureMultisigFactory } from "../../../src/vaults/ephemeral/MultisigFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";

contract FixedSplitterTest is Test {
    event FixedDistribution(address indexed token, uint256 received, uint256 remainder, bytes32 indexed intentTag);
    event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);

    bytes32 internal constant TAG = keccak256("fixed-splitter-poc");

    address internal constant A = address(0xA1);
    address internal constant B = address(0xB2);
    address internal constant C = address(0xC3);
    address internal constant REMAINDER = address(0xDEAD);

    function _r3() internal pure returns (address[] memory r) {
        r = new address[](3);
        (r[0], r[1], r[2]) = (A, B, C);
    }

    function _amt3(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory x) {
        x = new uint256[](3);
        (x[0], x[1], x[2]) = (a, b, c);
    }

    // --- Unit: constructor / immutables ---------------------------------------

    function test_immutables_and_views() public {
        FixedSplitter f = new FixedSplitter(address(0), _r3(), _amt3(500, 300, 100), REMAINDER, TAG);
        assertEq(f.TOKEN(), address(0));
        assertEq(f.REMAINDER_RECIPIENT(), REMAINDER);
        assertEq(f.INTENT_TAG(), TAG);
        assertEq(f.TOTAL_FIXED(), 900);
        assertEq(f.recipientsLength(), 3);

        (address r0, uint256 a0) = f.recipientAt(0);
        assertEq(r0, A);
        assertEq(a0, 500);
    }

    function test_constructor_reverts_EmptyRecipients() public {
        address[] memory r = new address[](0);
        uint256[] memory x = new uint256[](0);
        vm.expectRevert(FixedSplitter.EmptyRecipients.selector);
        new FixedSplitter(address(0), r, x, REMAINDER, TAG);
    }

    function test_constructor_reverts_LengthMismatch() public {
        uint256[] memory x = new uint256[](2);
        x[0] = 1;
        x[1] = 2;
        vm.expectRevert(FixedSplitter.LengthMismatch.selector);
        new FixedSplitter(address(0), _r3(), x, REMAINDER, TAG);
    }

    function test_constructor_reverts_ZeroTotalFixed() public {
        vm.expectRevert(FixedSplitter.ZeroTotalFixed.selector);
        new FixedSplitter(address(0), _r3(), _amt3(0, 0, 0), REMAINDER, TAG);
    }

    function test_constructor_reverts_SelfRecipient_recipients() public {
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        address[] memory r = new address[](3);
        r[0] = A;
        r[1] = predicted;
        r[2] = C;
        vm.expectRevert(FixedSplitter.SelfRecipient.selector);
        new FixedSplitter(address(0), r, _amt3(1, 1, 1), REMAINDER, TAG);
    }

    function test_constructor_reverts_SelfRecipient_remainder() public {
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectRevert(FixedSplitter.SelfRecipient.selector);
        new FixedSplitter(address(0), _r3(), _amt3(1, 1, 1), predicted, TAG);
    }

    function test_constructor_allows_zero_remainder_recipient() public {
        // address(0)은 명시적 "burn" 의도로 허용.
        FixedSplitter f = new FixedSplitter(address(0), _r3(), _amt3(1, 1, 1), address(0), TAG);
        assertEq(f.REMAINDER_RECIPIENT(), address(0));
    }

    // --- Unit: ETH — 3가지 received 케이스 -------------------------------------

    function test_receive_exact_match_no_remainder_event() public {
        FixedSplitter f = new FixedSplitter(address(0), _r3(), _amt3(500, 300, 100), REMAINDER, TAG);

        // received == TOTAL_FIXED. FixedDistribution(remainder=0) + Paid×3, REMAINDER
        // 주소에는 Paid 이벤트 발행 안 됨.
        vm.expectEmit(true, false, true, true, address(f));
        emit FixedDistribution(address(0), 900, 0, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), A, 500, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), B, 300, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), C, 100, TAG);

        (bool ok,) = address(f).call{ value: 900 }("");
        assertTrue(ok);
        assertEq(A.balance, 500);
        assertEq(B.balance, 300);
        assertEq(C.balance, 100);
        assertEq(REMAINDER.balance, 0, "remainder recipient should be untouched");
        assertEq(address(f).balance, 0);
    }

    function test_receive_overflow_pays_remainder() public {
        FixedSplitter f = new FixedSplitter(address(0), _r3(), _amt3(500, 300, 100), REMAINDER, TAG);

        vm.expectEmit(true, false, true, true, address(f));
        emit FixedDistribution(address(0), 2000, 1100, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), A, 500, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), B, 300, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), C, 100, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), REMAINDER, 1100, TAG);

        (bool ok,) = address(f).call{ value: 2000 }("");
        assertTrue(ok);
        assertEq(A.balance, 500);
        assertEq(B.balance, 300);
        assertEq(C.balance, 100);
        assertEq(REMAINDER.balance, 1100);
        assertEq(address(f).balance, 0);
    }

    function test_receive_reverts_InsufficientAmount() public {
        FixedSplitter f = new FixedSplitter(address(0), _r3(), _amt3(500, 300, 100), REMAINDER, TAG);

        vm.expectRevert(FixedSplitter.InsufficientAmount.selector);
        (bool ok,) = address(f).call{ value: 500 }("");
        ok;

        // revert 후 자산 상태: 어댑터에도 수령자에도 아무것도 없음(tx 전체 롤백).
        assertEq(A.balance, 0);
        assertEq(address(f).balance, 0);
    }

    // --- Unit: ERC20 flush ----------------------------------------------------

    function test_flush_ERC20_exact() public {
        ERC20Mock t = new ERC20Mock();
        FixedSplitter f = new FixedSplitter(address(t), _r3(), _amt3(500, 300, 100), REMAINDER, TAG);
        t.mint(address(f), 900);

        f.flush();
        assertEq(t.balanceOf(A), 500);
        assertEq(t.balanceOf(B), 300);
        assertEq(t.balanceOf(C), 100);
        assertEq(t.balanceOf(REMAINDER), 0);
        assertEq(t.balanceOf(address(f)), 0);
    }

    function test_flush_ERC20_overflow() public {
        ERC20Mock t = new ERC20Mock();
        FixedSplitter f = new FixedSplitter(address(t), _r3(), _amt3(500, 300, 100), REMAINDER, TAG);
        t.mint(address(f), 1500);

        f.flush();
        assertEq(t.balanceOf(A), 500);
        assertEq(t.balanceOf(B), 300);
        assertEq(t.balanceOf(C), 100);
        assertEq(t.balanceOf(REMAINDER), 600);
        assertEq(t.balanceOf(address(f)), 0);
    }

    function test_flush_ERC20_reverts_InsufficientAmount() public {
        ERC20Mock t = new ERC20Mock();
        FixedSplitter f = new FixedSplitter(address(t), _r3(), _amt3(500, 300, 100), REMAINDER, TAG);
        t.mint(address(f), 100);

        vm.expectRevert(FixedSplitter.InsufficientAmount.selector);
        f.flush();

        // 자산은 어댑터에 그대로 남아 있어야 함. 재펀딩 후 재시도 가능.
        assertEq(t.balanceOf(address(f)), 100);
    }

    // --- Error paths ----------------------------------------------------------

    function test_receive_reverts_WrongAssetMode() public {
        ERC20Mock t = new ERC20Mock();
        FixedSplitter f = new FixedSplitter(address(t), _r3(), _amt3(1, 1, 1), REMAINDER, TAG);
        vm.expectRevert(FixedSplitter.WrongAssetMode.selector);
        (bool ok,) = address(f).call{ value: 1 ether }("");
        ok;
    }

    function test_flush_reverts_NoBalance_ETH() public {
        FixedSplitter f = new FixedSplitter(address(0), _r3(), _amt3(1, 1, 1), REMAINDER, TAG);
        vm.expectRevert(FixedSplitter.NoBalance.selector);
        f.flush();
    }

    function test_flush_reverts_NoBalance_ERC20() public {
        ERC20Mock t = new ERC20Mock();
        FixedSplitter f = new FixedSplitter(address(t), _r3(), _amt3(1, 1, 1), REMAINDER, TAG);
        vm.expectRevert(FixedSplitter.NoBalance.selector);
        f.flush();
    }

    function test_flush_reverts_TransferFailed_ERC20Returns_false() public {
        ERC20Mock t = new ERC20Mock();
        FixedSplitter f = new FixedSplitter(address(t), _r3(), _amt3(1, 1, 1), REMAINDER, TAG);
        t.mint(address(f), 10);
        t.setReturnsFalse(true);
        vm.expectRevert(FixedSplitter.TransferFailed.selector);
        f.flush();
    }

    function test_receive_reverts_TransferFailed_whenRecipientReverts() public {
        RevertingReceiver bad = new RevertingReceiver();
        address[] memory r = new address[](3);
        r[0] = address(bad);
        r[1] = B;
        r[2] = C;
        FixedSplitter f = new FixedSplitter(address(0), r, _amt3(100, 50, 30), REMAINDER, TAG);

        vm.expectRevert(FixedSplitter.TransferFailed.selector);
        (bool ok,) = address(f).call{ value: 180 }("");
        ok;

        // revert가 맞다면 나머지 수령자들도 0(상태 롤백).
        assertEq(B.balance, 0);
        assertEq(C.balance, 0);
    }

    // --- 기능 특화 케이스 -----------------------------------------------------

    function test_amounts_zero_entry_allowed() public {
        FixedSplitter f = new FixedSplitter(address(0), _r3(), _amt3(1000, 0, 500), REMAINDER, TAG);

        vm.expectEmit(true, false, true, true, address(f));
        emit FixedDistribution(address(0), 1500, 0, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), A, 1000, TAG);
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), B, 0, TAG); // 0 지급도 이벤트는 발행
        vm.expectEmit(true, true, true, true, address(f));
        emit Paid(address(0), C, 500, TAG);

        (bool ok,) = address(f).call{ value: 1500 }("");
        assertTrue(ok);
        assertEq(B.balance, 0);
    }

    // -----------------------------------------------------------------------
    // E2E: 볼트 → FixedSplitter 통합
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

    function test_e2e_ETH_vault_to_fixed_splitter_overflow() public {
        FixedSplitter f = new FixedSplitter(address(0), _r3(), _amt3(0.5 ether, 0.3 ether, 0.1 ether), REMAINDER, TAG);
        BundlerHelper bundler = new BundlerHelper();

        uint256 amount = 1 ether; // TOTAL_FIXED(0.9) + remainder 0.1

        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) = _prepareE2E(
            bundler, address(0), address(f), amount, block.timestamp + 1 hours, 3, keccak256("e2e.eth.fixed")
        );

        vm.deal(predicted, amount);
        bundler.deployAndSpend(keccak256("e2e.eth.fixed"), initCode, sigs, proofs);

        assertEq(A.balance, 0.5 ether);
        assertEq(B.balance, 0.3 ether);
        assertEq(C.balance, 0.1 ether);
        assertEq(REMAINDER.balance, 0.1 ether);
        assertEq(address(f).balance, 0);
    }

    function test_e2e_ERC20_vault_plus_flush_exact_match() public {
        ERC20Mock token = new ERC20Mock();
        FixedSplitter f = new FixedSplitter(address(token), _r3(), _amt3(100, 50, 30), REMAINDER, TAG);
        BundlerHelper bundler = new BundlerHelper();

        uint256 amount = 180; // 정확 매칭

        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) = _prepareE2E(
            bundler, address(token), address(f), amount, block.timestamp + 1 hours, 3, keccak256("e2e.erc20.fixed")
        );
        token.mint(predicted, amount);
        bundler.deployAndSpend(keccak256("e2e.erc20.fixed"), initCode, sigs, proofs);
        assertEq(token.balanceOf(address(f)), amount);

        f.flush();

        assertEq(token.balanceOf(A), 100);
        assertEq(token.balanceOf(B), 50);
        assertEq(token.balanceOf(C), 30);
        assertEq(token.balanceOf(REMAINDER), 0);
        assertEq(token.balanceOf(address(f)), 0);
    }
}

contract RevertingReceiver {
    receive() external payable {
        revert("nope");
    }
}
