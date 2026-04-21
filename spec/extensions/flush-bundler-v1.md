# FlushBundler — Extension Spec v1

## 1. 개요

어댑터 3종의 ERC20 2단계 문제를 원자화하는 pre-hook 번들러. `deploy → spend → adapter.flush()`를 한 트랜잭션에 실행. 볼트 자금 공급은 사전-펀딩 전제(path c).

## 2. 불변식 (B1–B6) — 번들러 공통 5개 + 엄격 모드

| # | 불변식 | 구현 근거 |
|---|--------|-----------|
| **B1** | 상태 변수 없음 | 스토리지 선언 없음 |
| **B2** | admin / owner / upgrade / pause 부재 | 해당 함수 없음 |
| **B3** | CREATE2 deployer 고정 | 본 컨트랙트가 자기 주소로 `create2` 실행 |
| **B4** | 실패 시 원자적 롤백 | 모든 실패 분기는 revert → tx 전체 롤백 |
| **B5** | initCode 해석 없음 | 내부 필드 파싱하지 않음 |
| **B6** | Strict flush | adapter.flush() revert 시 전체 tx 롤백 (partial 방지) |

## 3. 인터페이스

```solidity
interface IFlushable {
    function flush() external;
}

function deployAndSpendThenFlush(
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address adapter
) external returns (address vault);
```

## 4. Errors

| 오류 | 조건 |
|------|------|
| `DeployFailed()` | CREATE2 실패 |

core가 전파하는 오류: `TransferFailed` (볼트 내부, 잔액 부족 시)
어댑터가 전파하는 오류: `NoBalance` 등 (flush 호출 시)

## 5. 실행 순서

```
1. vault = create2(0, initCode, salt)
   → DeployFailed on vault == address(0)
2. EphemeralMultisigSpend(vault).spend(sigs, proofs)
   → core의 검증 경로 전파 (BadProof / NotSorted / TransferFailed / Expired 등)
3. IFlushable(adapter).flush()
   → 어댑터의 검증·분배·이벤트 발행 경로 전파
```

## 6. 사용 시나리오

### 6.1 Path c + ERC20 어댑터 (주요 타깃)

1. 사용자가 볼트 예측 주소로 ERC20 `transfer`
2. FlushBundler 호출 → deploy + spend + flush 원자 실행

### 6.2 Path c + ETH 어댑터 + 잔여 ETH

1. 사용자가 볼트 예측 주소로 ETH `send`
2. FlushBundler 호출
3. 볼트가 ETH 어댑터 TO로 send → 어댑터 receive() 자동 분배
4. volt selfdestruct로 잔여 ETH가 어댑터로 이동
5. FlushBundler가 `flush()` 호출 → 잔여 ETH 분배

단, 잔여가 0이면 어댑터가 `NoBalance` revert → B6에 의해 전체 롤백. 이 경로는 신중히 사용(잔여 있음이 확실할 때만).

### 6.3 체이닝 (adapter != intent의 TO)

FixedSplitter.REMAINDER_RECIPIENT가 다른 Splitter 인스턴스인 경우 등. 오프체인이 `adapter` 파라미터를 명시적으로 선택.

## 7. 가정

| 가정 | 위반 시 |
|------|---------|
| 볼트가 사전에 자금을 받음 | core의 TransferFailed |
| `adapter`가 `flush() external` 시그니처 구현 | 인터페이스 호출 revert |
| `adapter`가 flush 시점에 잔액 > 0 | 어댑터의 NoBalance revert |

## 8. 보안 경계

### 8.1 방어
- B1/B4/B5 — PermitBundler·DepositBundler와 동일
- B6 (strict flush) — partial 분배 상태 금지

### 8.2 방어하지 않음
- adapter 주소 선정 오류 (호출자 책임)
- intent의 TO와 adapter의 불일치 (의도된 체이닝인지 오류인지 구분 불가)

## 9. 버전 정책

- `ext/flush-bundler-v1.x.y`: patch (버그), minor (하위 호환)
- `ext/flush-bundler-v2.0.0`: breaking — 별도 스펙
