// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * v2 flex 가족이 interfaces/ 에 정의된 ABI와 구조적으로 호환되는지 검증.
 *
 * v1과 달리 flex 구현체는 `is IFlexMultisigVault` 를 직접 선언하므로, 컴파일
 * 시점에 이미 인터페이스 매칭이 강제된다. 그럼에도 본 테스트는 런타임에서도
 * 동일한 호환성이 유지되는지, 그리고 `TO()` getter가 **존재하지 않는다**는
 * flex-고유 성질을 함께 문서화한다.
 */

import { Test } from "forge-std/Test.sol";
import { FlexibleMultisigSpend } from "../../../src/vaults/flex/FlexibleMultisigSpend.sol";
import { IMultisigVaultCommon } from "../../../src/interfaces/IMultisigVaultCommon.sol";
import { IFlexMultisigVault } from "../../../src/interfaces/IFlexMultisigVault.sol";

contract FlexStructuralCompatibilityTest is Test {
    uint256 internal constant AMOUNT_VAL = 1 ether;
    uint256 internal constant EXPIRES = type(uint256).max;
    bytes32 internal constant ROOT = bytes32(uint256(0x1234));
    uint256 internal constant THRESH = 1;

    FlexibleMultisigSpend internal v2;

    function setUp() public {
        v2 = new FlexibleMultisigSpend({
            token: address(0), amount: AMOUNT_VAL, expiresAt: EXPIRES, signersRoot: ROOT, threshold: THRESH
        });
    }

    // --- 공통 인터페이스 (IMultisigVaultCommon) 매칭 ---

    function test_v2_satisfies_IMultisigVaultCommon() public view {
        IMultisigVaultCommon iface = IMultisigVaultCommon(address(v2));

        assertEq(iface.TOKEN(), v2.TOKEN());
        assertEq(iface.AMOUNT(), v2.AMOUNT());
        assertEq(iface.EXPIRES_AT(), v2.EXPIRES_AT());
        assertEq(iface.SIGNERS_ROOT(), v2.SIGNERS_ROOT());
        assertEq(iface.THRESHOLD(), v2.THRESHOLD());
        assertEq(iface.DOMAIN_SEPARATOR(), v2.DOMAIN_SEPARATOR());
    }

    // --- 가족별 인터페이스 (IFlexMultisigVault) 매칭 ---

    function test_v2_satisfies_IFlexMultisigVault_getters() public view {
        IFlexMultisigVault iface = IFlexMultisigVault(address(v2));

        assertEq(iface.TOKEN(), address(0));
        assertEq(iface.AMOUNT(), AMOUNT_VAL);
        assertEq(iface.EXPIRES_AT(), EXPIRES);
        assertEq(iface.SIGNERS_ROOT(), ROOT);
        assertEq(iface.THRESHOLD(), THRESH);
        assertEq(iface.DOMAIN_SEPARATOR(), v2.DOMAIN_SEPARATOR());
    }

    function test_v2_spend_signature_matches_IFlexMultisigVault() public {
        // 함수 디스패치 자체가 성공하는지 확인. 서명은 dummy라서 내부 검증에서
        // revert하지만, revert 경로에 도달했다는 것이 곧 spend(address, bytes[],
        // bytes32[][]) 시그니처가 인터페이스와 일치한다는 뜻.
        IFlexMultisigVault iface = IFlexMultisigVault(address(v2));

        bytes[] memory sigs = new bytes[](1);
        sigs[0] = new bytes(65);

        bytes32[][] memory proofs = new bytes32[][](1);
        proofs[0] = new bytes32[](0);

        vm.expectRevert();
        iface.spend(address(0xBEEF), sigs, proofs);
    }

    // --- flex-고유 성질: TO() getter 부재 ---

    function test_v2_does_not_expose_TO_getter() public view {
        // `TO()` selector = bytes4(keccak256("TO()")) = 0x2692c59f.
        // v1 ephemeral 볼트에는 존재, flex 볼트에는 없어야 함. staticcall이
        // 성공적으로 반환 데이터를 주면 getter가 존재한다는 뜻 — 실패해야 정상.
        (bool ok, bytes memory data) = address(v2).staticcall(abi.encodeWithSignature("TO()"));
        assertFalse(ok && data.length > 0, "flex must not expose TO() getter");
    }
}
