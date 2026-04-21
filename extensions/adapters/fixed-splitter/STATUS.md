# FixedSplitter — Status

| 항목 | 값 |
|------|-----|
| **Version** | v0.1.0 (pre-release) |
| **Compatible core** | `core-v1.0.0`+ |
| **Audit** | ⚠️ UNAUDITED — 내부 리뷰만 수행 |
| **Mainnet deployments** | 없음 |
| **Testnet deployments** | 없음 |
| **Last updated** | 2026-04-21 |

## 자동 검사

- `FOUNDRY_PROFILE=ext forge test --match-contract FixedSplitterTest` — 21 tests 통과
- `FOUNDRY_PROFILE=all forge test` — 73 tests 통과 (core 23 + ext 50)
- `forge fmt --check` — 통과

## 알려진 제약 (설계상 의도)

1. 비표준 ERC20 (USDT, fee-on-transfer, rebase) 미지원
2. 수령자·REMAINDER_RECIPIENT 중 1명이라도 revert하면 분배 tx 전체 revert
3. `received < TOTAL_FIXED`면 `InsufficientAmount` revert → 자산은 어댑터에 그대로 유지되어 재펀딩으로 복구 가능
4. 배포 후 recipients/amounts/REMAINDER_RECIPIENT 변경 불가 → 구성 오류 시 새 인스턴스 배포 필요

## 변경 이력

### v0.1.0 — 2026-04-21
- 최초 구현
- 세 번째 어댑터 레퍼런스. Splitter와 쌍을 이뤄 "분배"의 두 축(비율/절대값) 완성
- 21 tests (Unit 7 + Error 6 + Special 1 + E2E 2 + 경계 케이스 5)
