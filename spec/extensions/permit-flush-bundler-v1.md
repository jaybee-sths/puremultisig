# PermitFlushBundler — Extension Spec v1

## 1. 개요

PureMultisig ERC20 인텐트의 **입금 + 릴리스 + 분배**를 한 트랜잭션에 완결하는 pre-hook 번들러. PermitBundler(permit 입금)와 FlushBundler(어댑터 flush)의 직접 합성.

## 2. 불변식 (B1–B6 전수) — permit 계열 + strict flush 결합

| # | 불변식 | 구현 근거 |
|---|--------|-----------|
| **B1** | 상태 변수 없음 | 스토리지 선언 없음 |
| **B2** | admin / owner / upgrade / pause 부재 | 해당 함수 없음 |
| **B3** | CREATE2 deployer 고정 | 본 컨트랙트가 자기 주소로 `create2` 실행 |
| **B4** | 실패 시 원자적 롤백 | 모든 실패 분기는 revert → tx 전체 롤백 (permit nonce 포함) |
| **B5** | initCode 해석 없음 | 내부 필드 파싱하지 않음 |
| **B6** | Strict flush | `adapter.flush()` revert 시 전체 tx 롤백 (partial 방지) |

## 3. 인터페이스

### 3.1 PermitArgs

```solidity
struct PermitArgs {
    address token;
    address owner;
    uint256 amount;   // = 볼트 AMOUNT (오프체인 책임)
    uint256 deadline;
    uint8 v;
    bytes32 r;
    bytes32 s;
}
```

PermitBundler의 동일 이름 구조체와 **구조 동일**. 확장 간 직접 import 의존 피하기 위해 각 번들러에서 독자 선언.

### 3.2 Entry point

```solidity
function permitDeployAndSpendThenFlush(
    PermitArgs calldata p,
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address adapter
) external returns (address vault);
```

### 3.3 Errors

| 오류 | 조건 |
|------|------|
| `DeployFailed()` | CREATE2 실패 |
| `TransferFromFailed()` | `IERC20.transferFrom`이 false 반환 |

토큰 컨트랙트가 전파하는 오류 (permit / transferFrom 경로): `PermitExpired` / `InvalidPermitSignature` / `InsufficientBalance` 등. 본 번들러는 그대로 bubble-up.

어댑터가 전파하는 오류 (flush 경로): `NoBalance` / `TransferFailed` 등. B6에 의해 전체 tx 롤백.

Core가 전파하는 오류 (spend 경로): `BadProof` / `NotSorted` / `Expired` / `TransferFailed` 등.

## 4. 실행 순서

```
1. IERC20Permit(p.token).permit(p.owner, this, p.amount, p.deadline, v, r, s)
   → allowance 세팅, nonce 증가
   → 실패 시 토큰 컨트랙트 revert

2. predicted = keccak(0xff || this || salt || keccak(initCode))[12:]

3. IERC20(p.token).transferFrom(p.owner, predicted, p.amount)
   → 실패(false) 시 TransferFromFailed

4. vault = create2(0, initCode, salt)  [assembly]
   → vault == address(0) 시 DeployFailed

5. EphemeralMultisigSpend(vault).spend(sigs, proofs)
   → core 검증 경로 전파 (BadProof / NotSorted / TransferFailed / Expired)

6. IFlushable(adapter).flush()
   → 어댑터 검증·분배·이벤트 경로 전파
```

어느 단계든 revert → 전체 tx 롤백 → **permit nonce까지 복원** → 사용자는 같은 서명으로 재시도 가능.

## 5. 가정

| 가정 | 위반 시 |
|------|---------|
| `p.token`이 EIP-2612 permit 구현 | permit 호출 revert |
| `p.amount == 볼트 AMOUNT` | 초과: 초과분 볼트에 락 / 부족: spend 시 TransferFailed |
| 토큰 표준 `transferFrom(from, to, amount) → bool` | ABI decode 실패로 revert |
| `salt` 미사용 | DeployFailed |
| intent 서명이 `predicted` 기준 | core의 BadProof |
| `adapter`가 `function flush() external` 구현 | 인터페이스 호출 revert |
| `adapter`가 flush 시점에 잔액 > 0 | 어댑터의 NoBalance revert |

## 6. 보안 경계

### 6.1 방어

- B1–B6 모두 준수 → reentrancy / partial state / external-dep 노출 0
- permit + flush 합성이 단일 contract 내에서 직접 수행 → 중간 컨트랙트 개입 여지 없음

### 6.2 방어하지 않음

- `p.amount` 와 볼트 AMOUNT 불일치 (오프체인 책임)
- permit 서명의 외부 유통 (릴레이어가 다른 intent로 재사용 시도 → 단, amount·spender가 묶여 있어 범위 제한됨)
- 어댑터·토큰 컨트랙트 버그

### 6.3 permit 릴레이 리스크 상세

permit은 `spender=this, value=amount`만 서명에 묶는다. 이후 릴레이어가 **같은 permit을 다른 `initCode`·`salt`·`adapter` 조합에 사용**할 여지가 있다. 완화:

- 오프체인: permit을 실제 tx 발사 직전에만 생성하고 즉시 소비 (유통 금지)
- `deadline`을 짧게 (수 분~수 시간)
- 신뢰할 수 있는 릴레이어 인프라만 서명 전달

## 7. 버전 정책

- `ext/permit-flush-bundler-v1.x.y`: patch (버그), minor (하위 호환)
- `ext/permit-flush-bundler-v2.0.0`: breaking — 별도 스펙
