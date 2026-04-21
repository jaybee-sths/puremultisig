# DepositBundler

PermitBundler의 ETH 대응. 사용자는 `payable` 함수로 호출하며 `msg.value`에 자금을 같이 실어 보내고, 번들러가 (1) 예측 볼트 주소로 ETH forward (2) CREATE2 배포 (3) spend를 **한 트랜잭션**에 완결한다.

> 두 번째 번들러. PermitBundler와 쌍을 이뤄 "ETH / ERC20 입금 UX 대칭성" 확보.

## 플로우

```
msg.value = AMOUNT
  ↓
DepositBundler.depositDeployAndSpend(salt, initCode, sigs, proofs)
  ├─ predicted = CREATE2Address(this, salt, initCode)
  ├─ predicted.call{value: msg.value}("")       // 빈 계정 입금
  ├─ create2 deploy vault (initCode)
  └─ vault.spend(sigs, proofs)                  // TO로 전송 + selfdestruct
```

## PermitBundler와의 대조

|                  | PermitBundler (ERC20) | DepositBundler (ETH) |
|------------------|------------------------|----------------------|
| 입금 경로        | permit + transferFrom  | msg.value + call     |
| 사용자 tx        | 0 (서명만; 릴레이어 호출) | 1 (본인 호출) 또는 4337 |
| 토큰 표준 의존   | EIP-2612 permit 필수   | 없음                 |
| 초과 입금 처리   | 볼트에 락              | **selfdestruct로 TO 자동 수거** |
| 부족 입금        | TransferFailed revert  | TransferFailed revert |

## 초과 입금 동작의 중요 포인트

`msg.value > 볼트 AMOUNT` 일 때:
1. 예측 주소에 `msg.value` 전달
2. 볼트 배포 → `msg.value` 잔액 보유
3. `vault.spend`: `TO.call{value: AMOUNT}` → TO에 AMOUNT 전달
4. `selfdestruct(payable(TO))` → 남은 `msg.value - AMOUNT`가 TO에 합쳐져 전달
5. **최종: TO는 msg.value 전액 수령**

PermitBundler의 ERC20 경로와 달리 ETH는 selfdestruct가 초과분을 자동 수거하므로, "정확한 AMOUNT 맞추기"에 대한 UX 요구가 덜 엄격. 단, TO가 어댑터라면 초과분에 대해 어댑터의 규칙이 적용된다(Splitter라면 초과분까지 비율 분배 등).

## 사용 시 주의사항

- **msg.value < AMOUNT**: 볼트의 내부 transfer가 실패하며 core의 `TransferFailed` revert. tx 전체 롤백.
- **msg.value == 0**: 위와 동일 revert.
- **CREATE2 deployer = DepositBundler**: 오프체인 예측 주소 계산 시 반드시 `predictAddress(depositBundler, salt, initCode)` 사용. BundlerHelper·PermitBundler와 혼용 불가.

## 지원

- ✅ 모든 ETH PureMultisig 인텐트
- ❌ ERC20 인텐트 (`IERC20.transfer` 경로를 사용하지 않음 → 사용 시 볼트 내부 transfer 실패)

## 관련 파일

```
extensions/bundlers/deposit-bundler/
├── DepositBundler.sol                          ← 본 컨트랙트
├── README.md                                   ← 본 파일
└── STATUS.md                                   ← 감사 상태

test/extensions/bundlers/DepositBundler.t.sol   ← 6 tests
spec/extensions/deposit-bundler-v1.md           ← 정식 스펙
docs/extensions/deposit-bundler-rationale.md    ← 설계 근거
```
