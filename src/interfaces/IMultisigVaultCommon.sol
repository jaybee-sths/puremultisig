// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  IMultisigVaultCommon — PureMultisig 가족 공통 immutable 인터페이스
 * =============================================================================
 *
 *  모든 멀티시그 가족(ephemeral / flex / ...)이 공통으로 노출하는 immutable
 *  getter 집합. "가족 내 어느 볼트든 최소한 이 6개 getter는 보장한다"는
 *  ABI-level 계약.
 *
 *  이 인터페이스는 v1 `EphemeralMultisigSpend`가 **이미 frozen 배포된 이후**
 *  작성됨. 그럼에도 v1 컨트랙트가 구조적으로 100% 호환되는 이유:
 *   - v1은 `address public immutable TOKEN;` 같이 public immutable로 선언
 *   - Solidity 컴파일러는 public immutable에 대해 자동으로 `function TOKEN()
 *     external view returns (address)` getter를 생성
 *   - 생성된 getter의 시그니처가 본 인터페이스와 정확히 일치
 *   - 따라서 v1에 `is IMultisigVaultCommon` 선언을 추가하지 않아도 외부에서는
 *     `IMultisigVaultCommon(v1_address).TOKEN()` 식으로 문제없이 호출 가능
 *
 *  이 속성 덕분에 v1 바이트코드·주소·해시를 **1byte도 수정하지 않고도** 공통
 *  인터페이스 추상화를 사후 도입할 수 있다. v1 frozen 약속 완전 보존.
 *
 *  배경 문서: spec/interfaces.md §2.1
 * =============================================================================
 */

/// @title IMultisigVaultCommon
/// @notice 가족 공통 immutable getter. 모든 PureMultisig 볼트가 노출.
interface IMultisigVaultCommon {
    /// @notice 관리 대상 자산. `address(0)` = ETH, 그 외 = ERC20 컨트랙트 주소.
    function TOKEN() external view returns (address);

    /// @notice 이체할 금액(토큰 단위).
    function AMOUNT() external view returns (uint256);

    /// @notice intent 만료 시각(unix seconds). 초과 후 spend 불가.
    function EXPIRES_AT() external view returns (uint256);

    /// @notice 서명자 집합 Merkle root (더블 해시된 leaf 기반).
    function SIGNERS_ROOT() external view returns (bytes32);

    /// @notice m-of-n의 m(필요한 서명자 수).
    function THRESHOLD() external view returns (uint256);

    /// @notice EIP-712 domain separator. 볼트 주소마다 고유.
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}
