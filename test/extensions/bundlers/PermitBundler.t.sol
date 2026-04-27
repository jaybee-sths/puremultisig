// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * PermitBundler 테스트 — 첫 번들러 확장 테스트의 레퍼런스 레이아웃.
 *
 * 어댑터 테스트와 구조적으로 비슷하나, 번들러이므로 ETH receive / flush
 * 개념이 없고 대신 "permit + transferFrom + deploy + spend"라는 오케스트레이션
 * 경로 전체가 한 함수로 압축된다.
 *
 * 축별 테스트:
 *   Unit    : permit 서명 헬퍼 검증, happy path (permit 성공 후 배포·spend 완료)
 *   Error   : permit expired / bad signature / transferFrom false / insufficient amount /
 *             salt 충돌
 *   E2E     : 실제 PureMultisigFactory 예측 주소와 본 번들러의 배포 주소 일치 확인,
 *             서명된 intent와 volt spend의 최종 결합
 */

import { Test } from "forge-std/Test.sol";
import { PermitBundler } from "../../../extensions/models/ephemeral-permit/bundlers/permit-bundler/PermitBundler.sol";
import { ERC20PermitMock } from "../../helpers/ERC20PermitMock.sol";

import { EphemeralMultisigSpend } from "../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";
import { PureMultisigFactory } from "../../../src/vaults/ephemeral/MultisigFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";

contract PermitBundlerTest is Test {
    bytes32 internal constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    address internal constant TO_RECIPIENT = address(0xB0B);
    uint256 internal constant THRESHOLD = 3;
    uint256 internal constant N_SIGNERS = 5;

    // --- permit 서명 생성 헬퍼 -------------------------------------------------

    struct PermitInputs {
        address token;
        address owner;
        uint256 ownerPk;
        address spender;
        uint256 value;
        uint256 deadline;
    }

    /// @dev EIP-2612 digest 계산 후 owner의 비공개키로 서명.
    ///      ERC20PermitMock의 DOMAIN_SEPARATOR와 PERMIT_TYPEHASH에 정확히 맞춤.
    function _signPermit(PermitInputs memory p) internal view returns (PermitBundler.PermitArgs memory args) {
        bytes32 domainSeparator = ERC20PermitMock(p.token).DOMAIN_SEPARATOR();
        uint256 nonce = ERC20PermitMock(p.token).nonces(p.owner);
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, p.owner, p.spender, p.value, nonce, p.deadline));
        bytes32 digest = keccak256(abi.encodePacked(bytes2(0x1901), domainSeparator, structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(p.ownerPk, digest);

        args = PermitBundler.PermitArgs({
            token: p.token, owner: p.owner, amount: p.value, deadline: p.deadline, v: v, r: r, s: s
        });
    }

    // --- intent 준비 (E2E 공통 헬퍼. Splitter 테스트의 _prepareE2E와 동일 패턴) ---

    struct VaultBundle {
        address predicted;
        bytes initCode;
        bytes[] sigs;
        bytes32[][] proofs;
    }

    function _prepareVault(
        PermitBundler bundler,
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

    // --- Unit: permit 헬퍼 자체 검증 ------------------------------------------

    function test_permit_helper_roundtrip() public {
        // 내부 서명 헬퍼가 ERC20PermitMock의 permit을 성공적으로 통과하는지 단독
        // 확인. 이게 실패하면 후속 E2E 테스트의 실패 원인이 번들러인지 헬퍼인지
        // 구분할 수 없으므로 먼저 격리 검증.
        ERC20PermitMock token = new ERC20PermitMock();
        (address owner, uint256 pk) = makeAddrAndKey("permit-helper-roundtrip");
        address spender = address(0xABCD);

        PermitBundler.PermitArgs memory args = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: pk,
                spender: spender,
                value: 100,
                deadline: block.timestamp + 1 hours
            })
        );

        token.permit(args.owner, spender, args.amount, args.deadline, args.v, args.r, args.s);
        assertEq(token.allowance(owner, spender), 100);
        assertEq(token.nonces(owner), 1);
    }

    // --- E2E happy path -------------------------------------------------------

    function test_permitDeployAndSpend_happyPath() public {
        PermitBundler bundler = new PermitBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        (address owner, uint256 ownerPk) = makeAddrAndKey("owner");
        uint256 amount = 500 ether;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit.happy");
        VaultBundle memory vb = _prepareVault(bundler, address(token), TO_RECIPIENT, amount, salt);

        PermitBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: ownerPk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        address returned = bundler.permitDeployAndSpend(p, salt, vb.initCode, vb.sigs, vb.proofs);

        assertEq(returned, vb.predicted, "deployed address != predicted");
        assertEq(token.balanceOf(TO_RECIPIENT), amount, "TO did not receive funds");
        assertEq(token.balanceOf(owner), 0, "owner balance should be drained");
        assertEq(token.balanceOf(vb.predicted), 0, "vault should be drained via spend+selfdestruct");
        assertEq(token.nonces(owner), 1, "permit nonce must have incremented");
    }

    function test_permitDeployAndSpend_tolerates_frontRunPermit_whenAllowanceExists() public {
        PermitBundler bundler = new PermitBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        (address owner, uint256 ownerPk) = makeAddrAndKey("owner.front-run");
        uint256 amount = 500 ether;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit.front-run");
        VaultBundle memory vb = _prepareVault(bundler, address(token), TO_RECIPIENT, amount, salt);

        PermitBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: ownerPk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        // 제3자가 같은 permit 서명을 토큰 컨트랙트에 먼저 제출한다. nonce는
        // 소모되지만 allowance[owner][bundler]는 충분히 생긴 상태다.
        token.permit(p.owner, address(bundler), p.amount, p.deadline, p.v, p.r, p.s);
        assertEq(token.nonces(owner), 1, "front-run permit should consume nonce");
        assertEq(token.allowance(owner, address(bundler)), amount, "front-run permit should grant allowance");

        address returned = bundler.permitDeployAndSpend(p, salt, vb.initCode, vb.sigs, vb.proofs);

        assertEq(returned, vb.predicted, "deployed address != predicted");
        assertEq(token.balanceOf(TO_RECIPIENT), amount, "TO did not receive funds");
        assertEq(token.balanceOf(owner), 0, "owner balance should be drained");
        assertEq(token.allowance(owner, address(bundler)), 0, "allowance should be consumed");
        assertEq(token.nonces(owner), 1, "bundler must not require a second permit nonce");
    }

    // --- Error: permit expired -----------------------------------------------

    function test_reverts_PermitExpired() public {
        PermitBundler bundler = new PermitBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        (address owner, uint256 ownerPk) = makeAddrAndKey("owner.expired");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit.expired");
        VaultBundle memory vb = _prepareVault(bundler, address(token), TO_RECIPIENT, amount, salt);

        // 과거 시점으로 deadline 지정.
        PermitBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: ownerPk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp // 경계값: 다음 줄에서 +1s 하면 > deadline
            })
        );
        vm.warp(block.timestamp + 1);

        vm.expectRevert(ERC20PermitMock.PermitExpired.selector);
        bundler.permitDeployAndSpend(p, salt, vb.initCode, vb.sigs, vb.proofs);
    }

    // --- Error: permit 서명 불일치 --------------------------------------------

    function test_reverts_InvalidPermitSignature() public {
        PermitBundler bundler = new PermitBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        (address owner, uint256 ownerPk) = makeAddrAndKey("owner.badsig");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit.badsig");
        VaultBundle memory vb = _prepareVault(bundler, address(token), TO_RECIPIENT, amount, salt);

        // 올바른 서명을 만든 뒤 amount 필드만 다르게 덮어 써서 서명 digest와 어긋나게 한다.
        PermitBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: ownerPk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );
        p.amount = amount + 1; // 서명된 value와 불일치 → ecrecover가 다른 주소를 돌려줌

        vm.expectRevert(ERC20PermitMock.InvalidPermitSignature.selector);
        bundler.permitDeployAndSpend(p, salt, vb.initCode, vb.sigs, vb.proofs);
    }

    // --- Error: transferFrom이 false를 반환 -----------------------------------

    function test_reverts_TransferFromFailed() public {
        PermitBundler bundler = new PermitBundler();
        ERC20PermitMock token = new ERC20PermitMock();
        token.setReturnsFalseOnTransferFrom(true); // mock이 강제로 false 반환

        (address owner, uint256 ownerPk) = makeAddrAndKey("owner.tf-false");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit.tf-false");
        VaultBundle memory vb = _prepareVault(bundler, address(token), TO_RECIPIENT, amount, salt);

        PermitBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: ownerPk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        vm.expectRevert(PermitBundler.TransferFromFailed.selector);
        bundler.permitDeployAndSpend(p, salt, vb.initCode, vb.sigs, vb.proofs);
    }

    // --- Error: CREATE2 충돌 --------------------------------------------------

    function test_reverts_DeployFailed_onSaltCollision() public {
        PermitBundler bundler = new PermitBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        (address owner, uint256 ownerPk) = makeAddrAndKey("owner.collision");
        uint256 amount = 100;
        token.mint(owner, amount);

        bytes32 salt = keccak256("permit.collision");
        VaultBundle memory vb = _prepareVault(bundler, address(token), TO_RECIPIENT, amount, salt);

        // 예측 주소에 미리 코드를 심어 CREATE2가 실패하게 만든다.
        vm.etch(vb.predicted, hex"6001");

        PermitBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: ownerPk,
                spender: address(bundler),
                value: amount,
                deadline: block.timestamp + 1 hours
            })
        );

        vm.expectRevert(PermitBundler.DeployFailed.selector);
        bundler.permitDeployAndSpend(p, salt, vb.initCode, vb.sigs, vb.proofs);
    }

    // --- Error: amount 불일치(볼트의 transfer가 잔액 부족으로 실패) -----------

    function test_reverts_whenPermitAmountLessThanVaultAmount() public {
        PermitBundler bundler = new PermitBundler();
        ERC20PermitMock token = new ERC20PermitMock();

        (address owner, uint256 ownerPk) = makeAddrAndKey("owner.shortfall");
        uint256 vaultAmount = 500 ether;
        uint256 permitAmount = 100 ether; // 볼트 요구보다 적음
        token.mint(owner, vaultAmount);

        bytes32 salt = keccak256("permit.shortfall");
        // intent AMOUNT = vaultAmount.
        VaultBundle memory vb = _prepareVault(bundler, address(token), TO_RECIPIENT, vaultAmount, salt);

        PermitBundler.PermitArgs memory p = _signPermit(
            PermitInputs({
                token: address(token),
                owner: owner,
                ownerPk: ownerPk,
                spender: address(bundler),
                value: permitAmount,
                deadline: block.timestamp + 1 hours
            })
        );

        // 볼트는 `IERC20.transfer(TO, AMOUNT=500e18)`을 시도하나 잔액 100e18 → 내부적으로 false.
        // ERC20PermitMock은 잔액 부족 시 InsufficientBalance revert.
        vm.expectRevert(ERC20PermitMock.InsufficientBalance.selector);
        bundler.permitDeployAndSpend(p, salt, vb.initCode, vb.sigs, vb.proofs);

        // 전체 revert가 실제 일어났는지 확인: owner 잔액 변화 없음, nonce 롤백됨.
        assertEq(token.balanceOf(owner), vaultAmount);
        assertEq(token.nonces(owner), 0, "permit nonce should have rolled back");
    }

    // --- 예측 주소 동등성 ----------------------------------------------------

    function test_predicted_address_matches_CREATE2_formula() public {
        PermitBundler bundler = new PermitBundler();
        bytes32 salt = keccak256("prediction-sanity");
        // 임의의 initCode — 실제 핵심은 deployer 주소가 bundler라는 점.
        bytes memory initCode = hex"600c60005560016000f3";

        address predicted = PureMultisigFactory.predictAddress(address(bundler), salt, initCode);
        address manual = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(bundler), salt, keccak256(initCode)))))
        );
        assertEq(predicted, manual, "predict() must follow raw CREATE2 formula");
    }
}
