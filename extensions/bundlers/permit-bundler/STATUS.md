# PermitBundler — Status

| 항목 | 값 |
|------|-----|
| **Version** | v0.1.0 (pre-release) |
| **Compatible core** | `core-v1.0.0`+ |
| **Audit** | ⚠️ UNAUDITED — 내부 리뷰만 수행 |
| **Mainnet deployments** | 없음 |
| **Testnet deployments** | 없음 |
| **Last updated** | 2026-04-21 |

## 자동 검사

- `FOUNDRY_PROFILE=ext forge test --match-contract PermitBundlerTest` — 8 tests 통과
- `FOUNDRY_PROFILE=all forge test` — 81 tests 통과 (core 23 + ext 58)
- `forge fmt --check` — 통과

## 알려진 제약 (설계상 의도)

1. EIP-2612 permit 미지원 토큰 비호환 (legacy USDT 등)
2. ERC20 경로 전용 (ETH는 별도 번들러 필요)
3. `permitArgs.amount`가 볼트 AMOUNT과 불일치하면 자금 락 또는 revert
4. 예측 주소 계산 시 `deployer = PermitBundler` — BundlerHelper와 혼용 불가

## 변경 이력

### v0.1.0 — 2026-04-21
- 최초 구현. **첫 번들러 확장**
- `extensions/bundlers/` 디렉토리 첫 착륙지점 + 번들러 테스트 레이아웃 정립
- `test/helpers/ERC20PermitMock.sol` 추가 (SHARED zone)
- 8 tests (Unit 2 + Error 5 + Sanity 1)
