// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  IFlexMultisigVault — v2 flex 가족 인터페이스 (구현 예정)
 * =============================================================================
 *
 *  flex 가족의 외부 ABI. **구현체(families/flex/FlexibleMultisigSpend)는 아직
 *  작성되지 않음** — 본 인터페이스 먼저 고정해서 외부 toolchain이 "v2 볼트가
 *  어떻게 생길 것인가"를 스펙 레벨로 미리 알 수 있게 한다.
 *
 *  ephemeral과의 차별점:
 *   - `TO`가 immutable 아님. spend 시점에 인자로 전달
 *   - 따라서 `TO()` getter가 **없음** — 본 인터페이스가 IMultisigVaultCommon만
 *     확장하고 ephemeral처럼 `TO()`를 추가하지 않는 것이 그 구조적 차이
 *   - 같은 볼트에서 m-of-n이 합의하는 destination을 자유롭게 결정
 *   - "Bitcoin P2SH 스타일 custody" 모델
 *
 *  digest 바인딩:
 *   - intent digest는 여전히 `to`를 포함 — 서명자는 spend 시점의 `to`에 대해 서명
 *   - 같은 볼트에 대해 다른 `to`로 재서명하면 다른 digest → 다른 서명
 *   - 즉 서명은 여전히 destination-bound이나, destination이 volt 주소에는
 *     bind되지 않음 (이것이 flex의 본질)
 *
 *  구현 시 유의:
 *   - single-use 유지 (spend 후 selfdestruct) → I2 보존
 *   - 나머지 immutable은 v1과 동일 (token, amount, expiresAt, signersRoot,
 *     threshold, domainSeparator)
 *   - digest에 `to` 포함해 EIP-712로 서명
 *
 *  배경 문서: spec/interfaces.md §3.2, (예정) spec/v2.md
 * =============================================================================
 */

import { IMultisigVaultCommon } from "./IMultisigVaultCommon.sol";

/// @title IFlexMultisigVault
/// @notice v2 flex 가족의 외부 ABI. 구현체는 `families/flex/` 작성 예정.
interface IFlexMultisigVault is IMultisigVaultCommon {
    /// @notice m-of-n 서명 검증 후 `to`로 `AMOUNT` 전송 + selfdestruct.
    /// @dev    `to`는 spend 시점에 결정. digest는 반드시 `to`를 포함해 서명됨.
    /// @param  to     이번 spend의 수령자 주소.
    /// @param  sigs   서명자 주소 오름차순 기준의 서명 배열.
    /// @param  proofs 각 서명자의 Merkle proof.
    function spend(address to, bytes[] calldata sigs, bytes32[][] calldata proofs) external;
}
