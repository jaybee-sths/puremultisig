// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  IEphemeralMultisigVault — v1 ephemeral 가족 인터페이스
 * =============================================================================
 *
 *  v1 `src/EphemeralMultisigSpend`의 외부 시그니처를 사후 추출한 인터페이스.
 *  v1 컨트랙트는 본 인터페이스를 `is IEphemeralMultisigVault` 로 **선언하지
 *  않는다** — 선언 추가는 v1 소스 수정 = 배포 바이트코드 변경 리스크.
 *
 *  대신 Solidity의 **구조적 타이핑**을 활용: 함수 시그니처가 일치하면 외부는
 *  `IEphemeralMultisigVault(addressOfV1Vault).spend(...)` 식으로 캐스팅 호출
 *  가능. 구조 호환성은 `test/interfaces/StructuralCompatibility.t.sol`가 검증.
 *
 *  ephemeral 가족의 본질적 차별점:
 *   - `TO`가 **생성 시점에 immutable로 확정**됨 (destination pre-commitment)
 *   - 서명자는 "이 주소 + 이 TO + 이 AMOUNT로 spend"에 서명
 *   - fund sender가 배포 전 intent를 검증 가능(sender-verifiable intent)
 *
 *  배경 문서: spec/interfaces.md §3.1, spec/v1.md
 * =============================================================================
 */

import { IMultisigVaultCommon } from "./IMultisigVaultCommon.sol";

/// @title IEphemeralMultisigVault
/// @notice v1 ephemeral 가족의 외부 ABI. 사후 추출된 인터페이스.
interface IEphemeralMultisigVault is IMultisigVaultCommon {
    /// @notice ephemeral 가족 고유: 수령자 주소가 immutable로 고정됨.
    function TO() external view returns (address);

    /// @notice m-of-n 서명 검증 후 `TO`에 `AMOUNT` 전송, 이어서 selfdestruct.
    /// @param sigs   서명자 주소 오름차순 기준의 서명 배열(정확히 THRESHOLD 개).
    /// @param proofs 각 서명자에 대응하는 Merkle proof(같은 길이).
    function spend(bytes[] calldata sigs, bytes32[][] calldata proofs) external;
}
