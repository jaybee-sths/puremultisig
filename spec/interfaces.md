# PureMultisig — Interfaces Family Spec

> 멀티시그 **가족(family)** 간 공통 계약을 정의한다. v1 ephemeral (`src/vaults/ephemeral/EphemeralMultisigSpend.sol`), v2 flex (`src/vaults/flex/FlexibleMultisigSpend.sol`), 그리고 이후 가족들이 공유하는 getter와 가족별 spend 시그니처를 분리 기록.
>
> 본 spec은 `src/`의 v1 reference implementation과 **별개의 frozen 영역**으로 운영된다. 문서 자체는 `spec/v1.md`가 약속한 것들에 영향을 주지 않으며, v1 컨트랙트는 본 인터페이스를 **구조적으로 매칭**(is 선언 없이 시그니처로 호환)한다.

## 0. 전제

- 인터페이스는 ABI-level 계약만 정의. 내부 구현·불변식·스토리지 레이아웃은 가족별 spec(`spec/v1.md`, `spec/v2.md` 등)이 담당.
- 인터페이스가 정의된 후에는 v1처럼 **frozen**. 필드·함수 추가는 호환 파괴이므로 새 버전 인터페이스(`IMultisigVaultCommonV2` 등)로 분기.

## 1. 가족 분류

```
PureMultisig 가족
├── ephemeral  (v1)           — src/vaults/ephemeral/EphemeralMultisigSpend.sol
│   특징: TO가 immutable, deposit 시점에 destination 확정
│   "sender-verifiable intent" 모델
│
├── flex       (v2)           — src/vaults/flex/FlexibleMultisigSpend.sol
│   특징: TO가 spend 시점에 결정됨, custody 모델
│   "Bitcoin P2SH에 가까운 flex-destination" 모델
│
└── (미래 가족들)
```

각 가족은:
- 자체 `spec/<family>-v<N>.md` 보유
- 자체 Factory 라이브러리 (가족별 `computeInitCode`)
- 본 interfaces를 준수

## 2. 공통 인터페이스

### 2.1 `IMultisigVaultCommon`

모든 가족 볼트가 공통으로 노출하는 immutable getter. v1은 이미 `public immutable` 필드 덕분에 자동으로 호환(Solidity가 해당 getter 생성).

```solidity
interface IMultisigVaultCommon {
    function TOKEN() external view returns (address);         // 0 = ETH
    function AMOUNT() external view returns (uint256);
    function EXPIRES_AT() external view returns (uint256);
    function SIGNERS_ROOT() external view returns (bytes32);
    function THRESHOLD() external view returns (uint256);
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}
```

**가족 공통 속성** (모든 가족이 반드시 제공):
- 자산 식별자(`TOKEN`)
- 이체 금액(`AMOUNT`)
- 만료 시각(`EXPIRES_AT`)
- 서명자 집합 커밋(`SIGNERS_ROOT`)
- threshold(`THRESHOLD`)
- EIP-712 domain(`DOMAIN_SEPARATOR`)

**가족별 상이한 속성**은 이 인터페이스에 넣지 않음. 가족 전용 인터페이스가 처리.

## 3. 가족별 인터페이스

### 3.1 `IEphemeralMultisigVault` (v1)

v1 `EphemeralMultisigSpend`의 구조적 매칭. v1 컨트랙트에 `is IEphemeralMultisigVault` 선언을 **추가하지 않는다** — v1 frozen 약속 유지.

```solidity
interface IEphemeralMultisigVault is IMultisigVaultCommon {
    /// @notice v1 고유: 목적지가 immutable
    function TO() external view returns (address);

    /// @notice m-of-n 서명 검증 후 TO로 AMOUNT 전송 + selfdestruct
    /// @param sigs   정렬된 서명자 주소 오름차순 기준의 서명 배열
    /// @param proofs 서명자별 Merkle proof
    function spend(bytes[] calldata sigs, bytes32[][] calldata proofs) external;
}
```

### 3.2 `IFlexMultisigVault` (v2)

```solidity
interface IFlexMultisigVault is IMultisigVaultCommon {
    /// @notice m-of-n 서명 검증 후 지정된 `to`로 AMOUNT 전송 + selfdestruct
    /// @dev v2 고유: 목적지가 spend 시점에 결정됨. digest는 to를 포함.
    function spend(address to, bytes[] calldata sigs, bytes32[][] calldata proofs) external;
}
```

주의: `IFlexMultisigVault`는 `TO()` getter를 **가지지 않음** — flex 가족의 본질적 차별점.

## 4. 인터페이스 호환성 규약

### 4.1 하위 호환성 (가족 v1.x 내부)

같은 가족의 minor 버전 업그레이드는 인터페이스 추가만 허용:
- 함수 추가 OK (단, 새 인터페이스 파일로 — `IEphemeralMultisigVaultV11` 같은)
- 기존 함수 시그니처 변경 금지
- 이벤트 추가 OK

### 4.2 가족 간 호환성

가족 간 공통 인터페이스(`IMultisigVaultCommon`)는 **모든 가족이 준수**해야 함. 공통 부분을 깨는 새 가족은 별개 계통으로 분류.

### 4.3 v1 컨트랙트의 사후 매칭 원칙

v1 `EphemeralMultisigSpend`는 본 인터페이스 정의 **이전에 frozen**되었다. 인터페이스 작성 시점에 v1 시그니처를 사후 참조해서 맞추는 것은 허용 — 그러나 반대로 인터페이스 정의 이후 v1을 수정하는 것은 금지.

실질: 본 spec 작성 중 v1 시그니처와 불일치를 발견하면, **인터페이스 쪽을 v1에 맞춰 조정**. v1은 건드리지 않는다.

## 5. 디렉토리 구조

```
interfaces/                          🔒 frozen 영역
├── IMultisigVaultCommon.sol        (본 spec §2.1)
├── IEphemeralMultisigVault.sol     (본 spec §3.1)
└── IFlexMultisigVault.sol          (본 spec §3.2)

test/interfaces/
└── StructuralCompatibility.t.sol   v1·v2가 구조적으로 인터페이스와 호환되는지 검증
```

## 6. 인터페이스 frozen 정책

본 `spec/interfaces.md`는 **frozen**이다. 수정 기준:

| 상황 | 허용 경로 |
|------|-----------|
| 기존 인터페이스에 함수 추가 | ❌ 금지 (새 인터페이스 파일로 분리) |
| 새 가족 대응 인터페이스 추가 | ✅ 허용 (`IXxxMultisigVault.sol` 신규) |
| 오타·문서 개선 | ✅ patch 허용 (인터페이스 ABI 불변 유지) |
| 가족 통합·재구성 | 새 spec 버전(`spec/interfaces-v2.md`)으로 분리 |

## 7. 버전 태깅

- `interfaces-v1.0.0`: 본 spec + 3개 인터페이스 파일 최초 공개
- `interfaces-v1.x.y`: patch 수정 (docs only, ABI 불변)
- `interfaces-v2.0.0`: 가족 재구성 등 breaking 변경

## 8. v1 frozen 약속과의 관계

본 spec은 v1 약속을 **어기지 않는다**:

- v1 `src/` 파일 수정 없음
- v1 배포 바이트코드·해시 변경 없음
- v1 CREATE2 예측 주소 변경 없음
- v1 `spec/v1.md` 내용 불변

본 spec은 **추가** 영역으로, v1을 사후 설명하는 관점(공통 인터페이스 + 가족 분류)을 제공할 뿐.
