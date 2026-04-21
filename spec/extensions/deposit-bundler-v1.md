# DepositBundler — Extension Spec v1

## 1. 개요

ETH PureMultisig 인텐트를 한 트랜잭션에 완결하는 pre-hook 번들러. `msg.value`를 예측 볼트 주소로 forward한 뒤 CREATE2 배포와 spend를 연속 실행한다.

## 2. 불변식 (B1–B5) — PermitBundler와 동일 세트

| # | 불변식 | 구현 근거 |
|---|--------|-----------|
| **B1** | 상태 변수 없음 | 스토리지 선언 없음 |
| **B2** | admin / owner / upgrade / pause 부재 | 해당 함수 없음 |
| **B3** | CREATE2 deployer 고정 | 본 컨트랙트가 자기 주소로 `create2` 실행 |
| **B4** | 실패 시 원자적 롤백 | 모든 실패 분기는 revert → tx 전체 롤백 |
| **B5** | initCode 해석 없음 | 내부 필드 파싱하지 않음 |

## 3. 인터페이스

```solidity
function depositDeployAndSpend(
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs
) external payable returns (address vault);
```

`payable` 함수. `msg.value`가 볼트 AMOUNT와 정확히 일치하는 것이 통상 패턴이지만, 초과도 허용(초과분은 selfdestruct로 TO에 합산).

## 4. Errors

| 오류 | 조건 |
|------|------|
| `DeployFailed()` | CREATE2 실패 (salt 충돌 / initCode 실행 오류) |
| `DepositFailed()` | 예측 주소로의 ETH 입금 실패 (방어적 — 거의 발생 불가) |

core가 전파하는 오류:
- `TransferFailed` (EphemeralMultisigSpend): msg.value < AMOUNT 시 볼트 내부 transfer 실패

## 5. 실행 순서

```
1. predicted = CREATE2Address(this, salt, keccak(initCode))
2. predicted.call{value: msg.value}("")   → DepositFailed on !ok
3. vault = create2(msg.value_remaining=0, ptr, len, salt)  [assembly]
   (실제로 create2의 value는 0 — 예측 주소는 이미 balance를 가짐)
   → DeployFailed on vault == address(0)
4. EphemeralMultisigSpend(vault).spend(sigs, proofs)
```

## 6. ETH 경로의 고유 동작

### 6.1 `msg.value == 볼트 AMOUNT` (정상)

볼트가 AMOUNT 전액을 TO로 전달 후 잔액 0으로 selfdestruct. TO는 AMOUNT 수령.

### 6.2 `msg.value > 볼트 AMOUNT` (초과 입금)

1. 볼트가 `call{value: AMOUNT}`로 TO에 AMOUNT 전달
2. 볼트 잔액 = `msg.value - AMOUNT` 남음
3. `selfdestruct(payable(TO))`가 남은 잔액을 TO로 강제 전송 (EIP-6780)
4. TO는 최종적으로 `msg.value` 전액 수령

ERC20 경로(PermitBundler)에서는 초과분이 볼트에 락되는 반면, ETH는 selfdestruct 메커니즘으로 자동 수거됨 — 구조적 차이.

### 6.3 `msg.value < 볼트 AMOUNT` (부족 입금)

볼트의 `call{value: AMOUNT}`가 잔액 부족으로 실패 → `TransferFailed` revert → tx 전체 롤백. 예측 주소로 보낸 ETH도 원위치(= msg.sender).

## 7. 가정

| 가정 | 위반 시 |
|------|---------|
| intent TOKEN == address(0) (ETH 인텐트) | 볼트 내부 transfer가 ERC20 경로를 타지 못해 실패 |
| `salt` 미사용 | DeployFailed |
| 서명된 intent가 `predicted` 기준 | core의 BadProof 등 |
| `msg.value >= 볼트 AMOUNT` | TransferFailed |

## 8. 보안 경계

### 8.1 방어
- 상태 비저장 / reentrancy surface 0 (B1)
- 원자성 (B4)
- initCode 파싱 없음 (B5)

### 8.2 방어하지 않음
- msg.value와 볼트 AMOUNT 관계 검증 (오프체인 책임)
- TO 주소 선정 오류

## 9. 버전 정책

- `ext/deposit-bundler-v1.x.y`: patch (버그), minor (하위 호환)
- `ext/deposit-bundler-v2.0.0`: breaking — 별도 스펙
