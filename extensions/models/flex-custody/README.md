# Model — flex-custody

> v2 flex 볼트 + **runtime destination** 기반 m-of-n custody 조합.

## 목적

발신자가 예측된 CREATE2 주소로 자금을 실제 잠그되, **수령자(`to`)를 지정하지 않고** 볼트를
두는 custody 모델. m-of-n이 향후 시점에 `to`를 합의한 순간 단일 tx로 해당 방향의 spend
가 발생. 분쟁/환불/3자 분배 등 방향 결정이 볼트 생성 이후로 지연될 수 있는 시나리오에
자연스러움. 비트코인 P2SH에 가장 가까운 멀티시그 의미.

## 구성

- **볼트 가족**: `src/vaults/flex/FlexibleMultisigSpend` (spec v2)
- **번들러** (현 시점):
  - 코어의 `src/vaults/flex/FlexBundlerHelper` — 최소 `deploy + spend(to, …)`
  - (예정) `bundlers/flex-flush-bundler/` — adapter flush까지 원자화

## 어떤 어댑터와 조합?

`extensions/common/adapters/` 전부 호환 (vault-agnostic). 릴리스 방향에 수수료 공제가
필요하면 `fixed-splitter`, 환불 방향이면 단순 `to=B` 또는 공제 없는 어댑터.

## 대표 시나리오

`docs/scenarios/p2p-trading-platform.md`의 **Model 3** (예정) — 실제 custody + 분쟁
결과에 따라 릴리스 ↔ 환불 방향을 같은 볼트에서 분기.

## ephemeral-escrow와의 차이

| 축 | ephemeral-escrow | flex-custody |
|---|---|---|
| `to` | 배포 시점에 immutable | spend 시점 runtime 인자 |
| 분쟁 환불 | 별도 CREATE2 주소 필요 (플랫폼 자본 흡수 관행) | 같은 볼트에서 m-of-n 재합의로 직접 처리 |
| 의미 | pre-signed tx의 on-chain 상응 | "m-of-n이 목적지까지 결정"하는 진짜 multisig |
| `EXPIRES_AT` | 필수 필드 | **0 = 무한 유효** (F3) — 장기 custody 허용 |

## 현재 gap

flex 전용 번들러 세트(flush·permit·etc)가 아직 없다. `FlexBundlerHelper` 단독으로 단순
release는 가능하나, FixedSplitter 같은 adapter flush까지 묶으려면 `flex-flush-bundler`
신규 구현이 필요함. 다음 세션 작업 1순위 (`CLAUDE.md §7`).
