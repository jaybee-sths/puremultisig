# LoggingForwarder — Status

| 항목 | 값 |
|------|-----|
| **Version** | v0.1.0 (pre-release) |
| **Compatible core** | `core-v1.0.0`+ |
| **Audit** | ⚠️ UNAUDITED — 내부 리뷰만 수행. 외부 감사 전 실자금 투입 금지 |
| **Mainnet deployments** | 없음 |
| **Testnet deployments** | 없음 |
| **Last updated** | 2026-04-21 |

## 감사 상태 상세

- **내부 리뷰**: 설계 단계에서 `docs/extension-insights.md §2.2` 필수조건 점검 완료
- **자동 검사**:
  - `FOUNDRY_PROFILE=ext forge test` — 12 tests 통과
  - `FOUNDRY_PROFILE=all forge test` — core 통합 2 tests 포함 35 tests 통과
  - `forge fmt --check` — 통과
- **외부 감사**: 미수행. 실자금 투입 전 최소 1회 권장

## 알려진 제약 (설계상 의도)

1. ERC20 인스턴스에 ETH 유입 시 락 — 복구 함수 없음
2. Non-standard ERC20 (USDT, fee-on-transfer, rebase) 미지원
3. `FINAL_RECIPIENT` revert 시 볼트 spend도 실패 → 서명 재사용 윈도우 주의

## 변경 이력

### v0.1.0 — 2026-04-21
- 최초 구현 (PoC)
- 확장 인프라(extensions/ 구조, CI split, ext foundry profile) 첫 검증 사례
- Unit/Error/E2E 12 tests
