# PermitFlushBundler — Status

| 항목 | 값 |
|------|-----|
| **Version** | v0.1.0 (pre-release) |
| **Compatible core** | `core-v1.0.0`+ |
| **Compatible adapters** | LoggingForwarder v0.1.0+, Splitter v0.1.0+, FixedSplitter v0.1.0+ |
| **Audit** | ⚠️ UNAUDITED |
| **Mainnet deployments** | 없음 |
| **Testnet deployments** | 없음 |
| **Last updated** | 2026-04-21 |

## 자동 검사

- `FOUNDRY_PROFILE=ext forge test --match-contract PermitFlushBundlerTest` — 8 tests 통과
- `FOUNDRY_PROFILE=all forge test` — 100 tests 통과 (core 23 + ext 77)
- `forge fmt --check` — 통과

## 알려진 제약 (설계상 의도)

1. EIP-2612 permit 미지원 토큰 비호환 (legacy USDT 등)
2. ERC20 경로 전용 — ETH는 향후 DepositFlushBundler 또는 별개 조합
3. `p.amount == 볼트 AMOUNT` 보장은 오프체인 책임 (B5: initCode 파싱 없음)
4. 예측 주소 deployer = PermitFlushBundler 주소. PermitBundler / FlushBundler / DepositBundler 예측 주소와 모두 다름
5. `adapter.flush()` revert 시 전체 tx 롤백 (B6: strict flush)

## 변경 이력

### v0.1.0 — 2026-04-21
- 최초 구현. **네 번째 번들러**
- PermitBundler + FlushBundler의 직접 합성 (상속·래핑 없음)
- docs/scenarios/p2p-trading-platform.md Model 2 경로의 gap을 채움
- 8 tests (3 adapter happy + 5 error path + nonce 롤백 원자성 검증)
