# DepositBundler — Status

| 항목 | 값 |
|------|-----|
| **Version** | v0.1.0 (pre-release) |
| **Compatible core** | `core-v1.0.0`+ |
| **Audit** | ⚠️ UNAUDITED |
| **Mainnet deployments** | 없음 |
| **Testnet deployments** | 없음 |
| **Last updated** | 2026-04-21 |

## 자동 검사

- `FOUNDRY_PROFILE=ext forge test --match-contract DepositBundlerTest` — 6 tests 통과
- `FOUNDRY_PROFILE=all forge test` — 87 tests 통과 (core 23 + ext 64)
- `forge fmt --check` — 통과

## 알려진 제약 (설계상 의도)

1. ETH 전용. ERC20 인텐트에 사용 시 볼트 내부 transfer 실패
2. msg.value < AMOUNT 시 revert (core의 TransferFailed)
3. 예측 주소 계산 시 `deployer = DepositBundler` — 다른 번들러와 혼용 불가
4. 초과 msg.value는 selfdestruct로 TO에 합산 전달 (ERC20과 다른 동작)

## 변경 이력

### v0.1.0 — 2026-04-21
- 최초 구현. 두 번째 번들러
- PermitBundler와 쌍을 이뤄 ETH/ERC20 입금 UX 대칭성 확보
- 6 tests
