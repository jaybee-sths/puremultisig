# 비트코인식 멀티시그 on ERC20 — 설계 논의 문서

## 논의 목표

ERC20 스마트컨트랙트 환경에서 **비트코인의 P2SH m-of-n 멀티시그의 본질적 성질**을 가장 순수하게 구현하는 방법 탐색.

## 비트코인 멀티시그의 '순수성'이란?

비트코인 P2SH 멀티시그의 핵심 성질 6가지:

| # | 성질 | 설명 |
|---|------|------|
| S1 | **Statelessness** | 스크립트는 상태를 저장하지 않음. 검증은 매번 scriptSig+scriptPubKey로 자기완결 |
| S2 | **No admin / immutable** | 업그레이드·오너·일시정지 없음. 일단 배포되면 규칙 불변 |
| S3 | **Threshold on signatures only** | m-of-n은 오직 서명 수로 결정. 역할·권한 계층 없음 |
| S4 | **Signatures bind the message** | 서명은 트랜잭션 자체(sighash)에 결합. replay·malleability 방지 |
| S5 | **No on-chain coordination** | 서명 수집은 off-chain. 체인은 최종 검증만 수행 |
| S6 | **Equal peers** | 모든 서명자는 대칭적 역할. owner·proposer·executor 구분 없음 |

## ERC20으로 가져올 때의 긴장

ERC20는 **계정 모델 + 상태 보유**라서 UTXO 모델과 근본 차이가 있습니다. 직접 이식 불가능한 지점:

- UTXO는 개별 소각(spend)되지만 ERC20 잔고는 공용 상태 → **replay 방지용 nonce가 필수**
- 비트코인 sighash ≠ Ethereum tx hash → 서명 스킴 재설계 필요 (EIP-712 권장)
- UTXO는 조건을 UTXO 자체가 짊어지지만, ERC20는 컨트랙트 로직이 짊어짐 → 컨트랙트가 **스스로 자산을 보관**하는 금고 형태가 현실적

## 대상 평가 대안

A. **Stateless vault + off-chain signing** (가장 순수에 가까움)
B. **Gnosis Safe 스타일 풀 상태 지갑** (가장 현실적이지만 '순수'와 거리 있음)
C. **Schnorr / MuSig2 집계 서명** (Bitcoin Taproot식 — 이론적으론 가장 근접)
D. **BLS 집계 + EIP-712** (현대적 하이브리드)

## 평가 축

- 순수성 (S1~S6 충족도)
- 가스 비용
- UX (서명 수집·실패 복구)
- 보안 가정 (secp256k1 precompile 의존, 랜덤성 요구 등)
- 업그레이드 경로 / 함정

## 열린 질문

1. nonce를 어떻게 관리해야 S1(statelessness)을 최대한 보존하면서 replay를 막을 수 있나?
2. Schnorr/MuSig2는 Solidity에서 precompile 없이 실용적으로 검증 가능한가?
3. '순수성'을 일부 양보하고 실용성을 취할 때 **절대 타협할 수 없는 불변식**은 무엇인가?
4. ETH/ERC20의 approve+transferFrom 패턴이 멀티시그 금고와 어떻게 충돌/결합해야 하는가?
