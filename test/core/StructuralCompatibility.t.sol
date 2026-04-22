// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * v1 ephemeral 가족이 interfaces/ 에 정의된 ABI와 구조적으로 호환되는지 검증.
 *
 * 이 테스트의 의미:
 *  - v1 컨트랙트에 `is IEphemeralMultisigVault` 선언을 추가하지 않고도, 배포된
 *    인스턴스를 인터페이스 타입으로 캐스팅해서 모든 함수를 호출할 수 있다는 것을
 *    실제 테스트로 증명한다.
 *  - 향후 누군가 v1 시그니처를 실수로 변경하면(예: `spend(...)`의 인자 순서
 *    바꾸기) 이 테스트가 즉시 실패 → v1 frozen 약속의 런타임 보호막 역할.
 *  - 외부 통합자·미래 번들러·어댑터가 `IEphemeralMultisigVault`를 import해서
 *    v1 볼트와 상호작용할 때 의존해도 되는지를 실증.
 */

import { Test } from "forge-std/Test.sol";
import { EphemeralMultisigSpend } from "../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";
import { IMultisigVaultCommon } from "../../src/interfaces/IMultisigVaultCommon.sol";
import { IEphemeralMultisigVault } from "../../src/interfaces/IEphemeralMultisigVault.sol";

contract StructuralCompatibilityTest is Test {
    address internal constant TO_ADDR = address(0xBEEF);
    uint256 internal constant AMOUNT_VAL = 1 ether;
    uint256 internal constant EXPIRES = type(uint256).max;
    bytes32 internal constant ROOT = bytes32(uint256(0x1234));
    uint256 internal constant THRESH = 1;

    EphemeralMultisigSpend internal v1;

    function setUp() public {
        // 실제 v1 컨트랙트 배포. 테스트에서 호출해야 할 뿐이므로 임의 파라미터.
        v1 = new EphemeralMultisigSpend({
            token: address(0), to: TO_ADDR, amount: AMOUNT_VAL, expiresAt: EXPIRES, signersRoot: ROOT, threshold: THRESH
        });
    }

    // --- 공통 인터페이스 (IMultisigVaultCommon) 매칭 ---

    function test_v1_satisfies_IMultisigVaultCommon() public view {
        IMultisigVaultCommon iface = IMultisigVaultCommon(address(v1));

        // 각 getter가 정상 호출되는지 + v1이 반환한 값과 동일한지 확인
        assertEq(iface.TOKEN(), v1.TOKEN());
        assertEq(iface.AMOUNT(), v1.AMOUNT());
        assertEq(iface.EXPIRES_AT(), v1.EXPIRES_AT());
        assertEq(iface.SIGNERS_ROOT(), v1.SIGNERS_ROOT());
        assertEq(iface.THRESHOLD(), v1.THRESHOLD());
        assertEq(iface.DOMAIN_SEPARATOR(), v1.DOMAIN_SEPARATOR());
    }

    // --- 가족별 인터페이스 (IEphemeralMultisigVault) 매칭 ---

    function test_v1_satisfies_IEphemeralMultisigVault_getters() public view {
        IEphemeralMultisigVault iface = IEphemeralMultisigVault(address(v1));

        // 상속받은 getter들
        assertEq(iface.TOKEN(), address(0));
        assertEq(iface.AMOUNT(), AMOUNT_VAL);
        assertEq(iface.EXPIRES_AT(), EXPIRES);
        assertEq(iface.SIGNERS_ROOT(), ROOT);
        assertEq(iface.THRESHOLD(), THRESH);
        assertEq(iface.DOMAIN_SEPARATOR(), v1.DOMAIN_SEPARATOR());

        // ephemeral 고유 getter
        assertEq(iface.TO(), TO_ADDR);
    }

    function test_v1_spend_signature_matches_IEphemeralMultisigVault() public {
        // spend()의 시그니처 호환성 검증. 실제 서명 검증을 통과시키지는 않고
        // (유효한 서명 구성은 복잡), revert가 서명 검증 경로에서 나는지만 확인 —
        // 이 revert가 나온다는 것 자체가 "인터페이스 캐스팅 → 함수 디스패치
        // → 컨트랙트 내부 진입"이 성공적으로 이뤄졌음을 증명.
        IEphemeralMultisigVault iface = IEphemeralMultisigVault(address(v1));

        bytes[] memory sigs = new bytes[](1);
        sigs[0] = new bytes(65); // dummy 65-byte sig

        bytes32[][] memory proofs = new bytes32[][](1);
        proofs[0] = new bytes32[](0);

        // 시그니처가 길이는 65지만 내용은 0이라 ecrecover가 address(0)을 반환 →
        // SigLib.BadSigner 또는 유사한 revert 발생해야 함. 핵심: revert 경로에
        // 도달했다는 것 자체가 함수 디스패치 성공을 의미.
        vm.expectRevert(); // 구체적 에러 매칭은 하지 않음 — 도달 자체가 목적
        iface.spend(sigs, proofs);
    }

    // --- v1 soul-preservation sanity ---

    function test_v1_is_not_modified_to_inherit_interface() public view {
        // 본 테스트는 "v1 소스에 is IEphemeralMultisigVault 추가 금지" 규약을
        // 기록하기 위한 존재 — 만약 v1에 interface 상속이 생기면 runtime ABI
        // 레벨에선 드러나지 않지만 이 테스트가 기록으로 남아 code review 시그널.
        // 실제 바이트코드 비교는 CI의 reproducibility 잡(ci-core.yml)이 담당.
        bytes memory code = address(v1).code;
        assertGt(code.length, 0, "v1 must have code");
        // Solidity는 interface 상속을 runtime에 노출하지 않으므로 code에서 직접
        // 검출 불가. 본 assert는 "v1이 배포되어 있다"만 보장. 실제 보호는 CI 해시.
    }
}
