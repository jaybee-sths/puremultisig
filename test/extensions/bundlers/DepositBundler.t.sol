// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * DepositBundler 테스트.
 * PermitBundler 테스트와 동일 구조(Happy / Error / Sanity), ETH 경로 전용.
 */

import { Test } from "forge-std/Test.sol";
import {
    DepositBundler
} from "../../../extensions/models/ephemeral-escrow/bundlers/deposit-bundler/DepositBundler.sol";

import { EphemeralMultisigSpend } from "../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";
import { PureMultisigFactory } from "../../../src/vaults/ephemeral/MultisigFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";

contract DepositBundlerTest is Test {
    address internal constant TO_RECIPIENT = address(0xB0B);
    uint256 internal constant THRESHOLD = 3;
    uint256 internal constant N_SIGNERS = 5;

    struct VaultBundle {
        address predicted;
        bytes initCode;
        bytes[] sigs;
        bytes32[][] proofs;
    }

    /// @dev ETH 인텐트 vault 준비. PermitBundler 테스트의 _prepareVault와 동일 패턴.
    function _prepareVault(
        DepositBundler bundler,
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

        v.initCode =
            PureMultisigFactory.computeInitCode(address(0), to, amount, block.timestamp + 1 hours, root, THRESHOLD);
        v.predicted = PureMultisigFactory.predictAddress(address(bundler), salt, v.initCode);

        VaultHarness.Intent memory intent = VaultHarness.Intent({
            token: address(0),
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

    // --- Happy path ----------------------------------------------------------

    function test_depositDeployAndSpend_happyPath() public {
        DepositBundler bundler = new DepositBundler();
        uint256 amount = 1.5 ether;
        bytes32 salt = keccak256("deposit.happy");

        VaultBundle memory vb = _prepareVault(bundler, TO_RECIPIENT, amount, salt);

        uint256 beforeBal = TO_RECIPIENT.balance;

        address vault = bundler.depositDeployAndSpend{ value: amount }(salt, vb.initCode, vb.sigs, vb.proofs);

        assertEq(vault, vb.predicted, "deployed address != predicted");
        assertEq(TO_RECIPIENT.balance - beforeBal, amount, "TO did not receive ETH");
    }

    // --- 초과 입금: selfdestruct로 TO에 자동 수거 확인 --------------------------

    function test_depositDeployAndSpend_overfunded_extra_goes_to_TO() public {
        DepositBundler bundler = new DepositBundler();
        uint256 amount = 1 ether;
        uint256 deposit = 2.5 ether; // 1.5 ether 초과
        bytes32 salt = keccak256("deposit.overfund");

        VaultBundle memory vb = _prepareVault(bundler, TO_RECIPIENT, amount, salt);

        uint256 beforeBal = TO_RECIPIENT.balance;
        bundler.depositDeployAndSpend{ value: deposit }(salt, vb.initCode, vb.sigs, vb.proofs);

        // AMOUNT 만큼은 vault.spend의 call로, 초과분은 selfdestruct로 전달 → 합계가
        // 결국 deposit와 같다. ETH 경로의 고유 속성(파일 상단 주석 참조).
        assertEq(TO_RECIPIENT.balance - beforeBal, deposit, "TO should receive full deposit via spend + selfdestruct");
        // EIP-6780 note: post-selfdestruct code 삭제는 tx 경계에서만 관찰되므로
        // 이 함수 프레임 안에서는 vault.code가 여전히 존재한다 (core 테스트의
        // EphemeralMultisigSpend.t.sol::test_spend_ETH_happyPath 동일 이슈).
        // 대신 잔액이 0인지 확인.
        assertEq(vb.predicted.balance, 0, "vault should have no residual ETH");
    }

    // --- 부족 입금: 볼트 spend의 TransferFailed --------------------------------

    function test_reverts_whenUnderfunded() public {
        DepositBundler bundler = new DepositBundler();
        uint256 amount = 1 ether;
        uint256 deposit = 0.5 ether; // 부족
        bytes32 salt = keccak256("deposit.underfund");

        VaultBundle memory vb = _prepareVault(bundler, TO_RECIPIENT, amount, salt);

        // 볼트가 내부에서 `TO.call{value: AMOUNT=1e18}` 시도 → 잔액 0.5e18 → ok=false →
        // EphemeralMultisigSpend.TransferFailed revert. bundler 레벨이 아닌 core revert가
        // 전파된다.
        vm.expectRevert(EphemeralMultisigSpend.TransferFailed.selector);
        bundler.depositDeployAndSpend{ value: deposit }(salt, vb.initCode, vb.sigs, vb.proofs);

        // 전체 롤백 확인: 예측 주소도 컨트랙트가 남지 않아야 함.
        assertEq(vb.predicted.code.length, 0);
    }

    // --- msg.value == 0: 위와 동일한 TransferFailed 경로 -----------------------

    function test_reverts_whenZeroValue() public {
        DepositBundler bundler = new DepositBundler();
        uint256 amount = 1 ether;
        bytes32 salt = keccak256("deposit.zero");

        VaultBundle memory vb = _prepareVault(bundler, TO_RECIPIENT, amount, salt);

        vm.expectRevert(EphemeralMultisigSpend.TransferFailed.selector);
        bundler.depositDeployAndSpend{ value: 0 }(salt, vb.initCode, vb.sigs, vb.proofs);
    }

    // --- salt 충돌 → DeployFailed ---------------------------------------------

    function test_reverts_DeployFailed_onSaltCollision() public {
        DepositBundler bundler = new DepositBundler();
        uint256 amount = 1 ether;
        bytes32 salt = keccak256("deposit.collision");

        VaultBundle memory vb = _prepareVault(bundler, TO_RECIPIENT, amount, salt);

        // 예측 주소에 미리 code 심어 CREATE2 실패 유도.
        vm.etch(vb.predicted, hex"6001");

        vm.expectRevert(DepositBundler.DeployFailed.selector);
        bundler.depositDeployAndSpend{ value: amount }(salt, vb.initCode, vb.sigs, vb.proofs);
    }

    // --- 예측 주소 동등성 ----------------------------------------------------

    function test_predicted_address_matches_CREATE2_formula() public {
        DepositBundler bundler = new DepositBundler();
        bytes32 salt = keccak256("deposit.sanity");
        bytes memory initCode = hex"600c60005560016000f3";

        address predicted = PureMultisigFactory.predictAddress(address(bundler), salt, initCode);
        address manual = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(bundler), salt, keccak256(initCode)))))
        );
        assertEq(predicted, manual);
    }
}
