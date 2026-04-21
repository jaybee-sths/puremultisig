# PermitBundler — Extension Spec v1

> Normative spec. 첫 번들러 확장의 레퍼런스.

## 1. 개요

EIP-2612 `permit` 서명을 활용해 ERC20 PureMultisig 인텐트를 **한 트랜잭션**에 완결하는 pre-hook 번들러. 사용자는 permit 서명 + intent 서명(m-of-n 중 본인 몫) 2개만 생성하며, 어떤 tx도 직접 보내지 않는다.

## 2. 불변식 (B1–B5) — 번들러 전용

어댑터 L1–L7와 구분하기 위해 `B` 접두어 사용.

| # | 불변식 | 구현 근거 |
|---|--------|-----------|
| **B1** | 상태 변수 없음 | 스토리지 선언 없음. 호출마다 새 상태 유출 0 |
| **B2** | admin / owner / upgrade / pause 부재 | 해당 함수 없음 |
| **B3** | CREATE2 deployer 고정 | 본 컨트랙트가 자기 주소로 `create2` 실행 → 예측 주소가 `PermitBundler`에 결합 |
| **B4** | 실패 시 원자적 롤백 | 모든 실패 분기는 revert로 tx 전체 롤백. permit nonce까지 복원 |
| **B5** | initCode 해석 없음 | 볼트 AMOUNT 등의 내부 필드를 파싱하지 않음. core 사양과의 결합 최소화 |

## 3. 인터페이스

### 3.1 PermitArgs

```solidity
struct PermitArgs {
    address token;
    address owner;
    uint256 amount;    // = 볼트 AMOUNT (오프체인 책임)
    uint256 deadline;
    uint8 v;
    bytes32 r;
    bytes32 s;
}
```

### 3.2 Entry point

```solidity
function permitDeployAndSpend(
    PermitArgs calldata p,
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs
) external returns (address vault);
```

### 3.3 Errors

| 오류 | 원인 |
|------|------|
| `DeployFailed()` | CREATE2 충돌(동일 salt 선점) 또는 initCode 실행 실패 |
| `TransferFromFailed()` | `IERC20.transferFrom`이 `false` 반환 |

아래 오류는 **토큰 컨트랙트**가 발생시킨다 (PermitBundler가 아님):
- `PermitExpired` / `InvalidPermitSignature` (EIP-2612 표준)
- `InsufficientBalance` (볼트 spend 시 AMOUNT 부족)
- 토큰별 기타 실패

## 4. 실행 순서

```
1. IERC20Permit(token).permit(owner, this, amount, deadline, v, r, s)
     → allowance[owner][this] = amount
     → nonces[owner] += 1
     → 실패 시 토큰 컨트랙트가 revert (e.g. PermitExpired)

2. predicted = CREATE2Address(this, salt, keccak(initCode))

3. IERC20(token).transferFrom(owner, predicted, amount)
     → 실패(false) 시 TransferFromFailed

4. vault = create2(0, ptr, len, salt)  // assembly
     → vault == 0 이면 DeployFailed

5. EphemeralMultisigSpend(vault).spend(sigs, proofs)
     → 서명 검증 + TO 전송 + selfdestruct
     → 실패 시 core의 에러 전파 (TransferFailed / BadProof 등)
```

모든 단계가 성공하면 `return vault`. 어느 단계든 실패하면 **tx 전체 revert** → permit nonce 롤백 → 사용자 같은 서명으로 재시도 가능.

## 5. 가정

| 가정 | 위반 시 |
|------|---------|
| `p.token`이 EIP-2612 permit 구현 | permit 호출 revert |
| `p.amount == 볼트 AMOUNT` (오프체인 도구가 보장) | 초과 시 자금 락 / 부족 시 revert |
| 토큰이 표준 `transferFrom(from, to, amount) → bool` | ABI decode 실패로 revert 또는 오동작 |
| `salt`가 현재 blockchain state에서 미사용 | DeployFailed |
| 서명자 intent 서명이 `predicted` 주소 기준으로 계산됨 | spend 단계에서 BadProof/NotSorted 등 |

## 6. 보안 경계

### 6.1 방어

- 상태 비저장 → reentrancy / state corruption 표면 0 (B1)
- 원자성 보장 → 부분 성공으로 인한 allowance 누수 0 (B4)
- initCode 파싱 없음 → core 변경에 둔감 (B5)

### 6.2 방어하지 않음

- `permitArgs.amount`와 볼트 AMOUNT 불일치 (오프체인 책임)
- 사용자가 다른 주소에 이미 permit을 발급해서 nonce가 이미 증가한 상태 (순서 책임)
- 토큰 컨트랙트의 버그 / 표준 어긋남
- 악의적 릴레이어가 같은 permit으로 다른 `initCode`·`salt` 조합 실행 (permit는 `spender=bundler, value=amount` 까지만 묶음. 그 뒤 어떤 intent를 만들지는 릴레이어가 선택 가능)

### 6.3 6.2 네 번째에 대한 보충

이 취약성은 PermitBundler 고유 문제가 아닌 permit 그 자체의 특성이다. 실전에서 완화:
- permit을 **실제 PureMultisig intent 실행 직전**에만 생성 (유통 금지)
- deadline을 짧게 (수 분~수 시간)
- 오프체인 도구가 "permit은 bundler 호출 순간 만들어서 즉시 사용" 패턴 강제

## 7. 버전 정책

- `ext/permit-bundler-v1.x.y`: patch (버그), minor (하위 호환 추가)
- `ext/permit-bundler-v2.0.0`: breaking — 별도 스펙 문서
