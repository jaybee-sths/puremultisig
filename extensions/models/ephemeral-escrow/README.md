# Model — ephemeral-escrow

> v1 ephemeral 볼트 + **사전 펀딩**(transfer 또는 msg.value) 기반 단방향 릴리스 조합.

## 목적

수령자(`to`)가 거래 개시 시점에 확정되는 에스크로 케이스. 발신자가 예측된 CREATE2
주소로 자산을 실제 이동시킨 뒤, m-of-n 서명이 모이면 단일 tx로 `deploy + spend + (optional flush)`
가 원자 실행된다. 비트코인 pre-signed transaction의 on-chain 상응물.

## 구성

- **볼트 가족**: `src/vaults/ephemeral/EphemeralMultisigSpend`
- **번들러**:
  - `bundlers/flush-bundler/` — 사전 펀딩된 ERC20/ETH + adapter flush 원자화
  - `bundlers/chain-flush-bundler/` — 사전 펀딩 + 여러 adapter flush를 순서대로 원자화
  - `bundlers/deposit-bundler/` — ETH 전용. msg.value를 볼트 배포 tx에 동봉

## 어떤 어댑터와 조합?

어댑터는 `extensions/common/adapters/`. 전부 호환:
- `fixed-splitter` — 수수료 고정 분배 (P2P escrow 권장)
- `splitter` — 비율 분배
- `logging-forwarder` — 이벤트만 찍고 전량 포워딩

## 대표 시나리오

`docs/scenarios/p2p-trading-platform.md`의 **Model 1** — 판매자 B가 예측 볼트 주소로 직접
transfer하는 표준 P2P 에스크로.

## 제한

- 수령자 `to`가 배포 시점에 immutable로 박힘 → 분쟁 시 환불은 별도 intent(= 다른
  CREATE2 주소) 필요. 구조적 한계는 scenario 문서 §7 참조. 환불까지 양방향으로 다루려면
  `flex-custody` model 고려.
