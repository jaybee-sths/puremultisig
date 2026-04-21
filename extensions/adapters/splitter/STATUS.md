# Splitter — Status

| 항목 | 값 |
|------|-----|
| **Version** | v0.1.0 (pre-release) |
| **Compatible core** | `core-v1.0.0`+ |
| **Audit** | ⚠️ UNAUDITED — 내부 리뷰만 수행 |
| **Mainnet deployments** | 없음 |
| **Testnet deployments** | 없음 |
| **Last updated** | 2026-04-21 |

## 자동 검사

- `FOUNDRY_PROFILE=ext forge test --match-contract SplitterTest` — 17 tests 통과
- `FOUNDRY_PROFILE=all forge test` — 52 tests 통과 (core 23 + ext 29)
- `forge fmt --check` — 통과

## 알려진 제약 (설계상 의도)

1. 비표준 ERC20 (USDT, fee-on-transfer, rebase) 미지원
2. 수령자 중 1명이라도 revert하면 분배 tx 전체 revert (no partial)
3. dust는 항상 `recipients[0]`에게 귀속
4. 배포 후 recipients/shares 변경 불가 → 분배 오류 시 새 인스턴스 배포 필요

## 변경 이력

### v0.1.0 — 2026-04-21
- 최초 구현
- 두 번째 어댑터 레퍼런스 (LoggingForwarder 패턴 확장: 1 → N 수령자)
- 17 tests (Unit 7 + Error 5 + E2E 2 + 순수 로직 3)
