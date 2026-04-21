# FlushBundler — Status

| 항목 | 값 |
|------|-----|
| **Version** | v0.1.0 (pre-release) |
| **Compatible core** | `core-v1.0.0`+ |
| **Compatible adapters** | LoggingForwarder v0.1.0+, Splitter v0.1.0+, FixedSplitter v0.1.0+ (미래 어댑터도 `flush()` 노출 시 자동 호환) |
| **Audit** | ⚠️ UNAUDITED |
| **Mainnet deployments** | 없음 |
| **Testnet deployments** | 없음 |
| **Last updated** | 2026-04-21 |

## 자동 검사

- `FOUNDRY_PROFILE=ext forge test --match-contract FlushBundlerTest` — 5 tests 통과
- `FOUNDRY_PROFILE=all forge test` — 92 tests 통과 (core 23 + ext 69)
- `forge fmt --check` — 통과

## 알려진 제약 (설계상 의도)

1. 사전-펀딩(path c) 전제. 자금 자체는 공급하지 않음 — 입금은 DepositBundler/PermitBundler 담당
2. 엄격 모드: flush 실패 시 전체 tx 롤백
3. 어댑터가 `function flush() external` 시그니처 노출 시에만 호환
4. permit 입금과 flush를 한 tx에 묶으려면 향후 `PermitFlushBundler` 필요

## 변경 이력

### v0.1.0 — 2026-04-21
- 최초 구현. 세 번째 번들러
- 어댑터 3종 공통의 ERC20 2단계 문제 해결
- 5 tests (3 adapter happy path + 2 error path)
