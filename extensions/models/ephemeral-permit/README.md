# Model — ephemeral-permit

> v1 ephemeral 볼트 + **EIP-2612 permit** 기반 pull 펀딩 조합.

## 목적

발신자가 실제 transfer tx를 내지 않고 permit 서명만으로 soft-commit하는 에스크로. 자금은
발신자 지갑에 **그대로 남아 있다가** 릴리스 tx 내에서 `permit → transferFrom → deploy → spend`
가 원자 실행된다. 발신자의 on-chain tx 0회로 UX 우위.

## 구성

- **볼트 가족**: `src/vaults/ephemeral/EphemeralMultisigSpend`
- **번들러**:
  - `bundlers/permit-bundler/` — permit + deploy + spend (adapter flush 없음)
  - `bundlers/permit-flush-bundler/` — 위 + adapter flush까지 한 tx에 묶기
  - `bundlers/permit-chain-flush-bundler/` — 위 + 여러 adapter flush를 순서대로 원자화

## 어떤 어댑터와 조합?

`extensions/common/adapters/` 어느 것이든. 실무에서는 `fixed-splitter`가 가장 흔함
(수수료 고정 공제 + 구매자 고정 수령).

## 대표 시나리오

`docs/scenarios/p2p-trading-platform.md`의 **Model 2** — 판매자 B가 permit 서명만 제출해
tx 0회로 거래 성사.

## 주의점 (ephemeral-escrow 대비 추가 리스크)

- **Griefing**: 자금이 실제로 잠기지 않음 → B가 permit 서명 후 지갑 잔액을 다른 곳으로
  이동시키면 릴리스 시점에 `transferFrom` 실패.  
  대응: 플랫폼이 A의 법정화폐 송금 **전**에 B 지갑 잔액을 실시간 확인. 잔액 이탈 감지 시
  즉시 거래 중단.
- **신뢰 가정**: "실질 잠금" 없이 UX로 커버하는 모델이므로 trust-minimization이 필요한
  거액 거래에는 `ephemeral-escrow` 또는 `flex-custody` 권장.
