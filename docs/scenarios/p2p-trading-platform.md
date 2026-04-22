# 시나리오 — P2P 거래 플랫폼

> 비트코인 기반 P2P 거래 플랫폼(LocalBitcoins / Paxful 스타일)이 이더리움 ERC20·ETH 거래로 확장하면서 PureMultisig + 확장 7종을 수수료 운영 수익 모델의 기반으로 사용하는 사례.
>
> 본 문서는 "이 플랫폼을 지금 만들 수 있는가"의 실무 점검표이자, Model 1(transfer) ↔ Model 2(permit) 상호운용을 위한 확장 구성 가이드.
>
> **업데이트 (2026-04-21)**: 본 문서가 제기한 `PermitFlushBundler` gap이 구현 완료(§8) → Model 1과 Model 2가 **동등하게 운영 가능**.
>
> **가족 선택 노트 (2026-04-22)**: 본 문서의 Model 1 / Model 2는 모두 **v1 ephemeral** 가족을 전제로 작성됨 — destination `to`(= FixedSplitter 주소)가 거래 개설 시점에 확정되고 볼트 배포 전에 계산되는 게 자연스럽기 때문. v2 **flex** 가족은 같은 볼트에서 릴리스 ↔ 환불 양방향이 가능한 custody 모델 — §7.1 옵션 2 계열(dual-intent)을 단일 볼트로 대체할 수 있어 분쟁 UX 재설계 시 후보. flex 전용 번들러는 아직 없으므로 (§10.2) 현 시점 운영은 ephemeral 기반이 유일한 완성 경로.

## 목차

1. 비즈니스 모델
2. 전체 거래 흐름
3. Phase 1 — 매칭 (오프체인)
4. Phase 2 — 판매자 입금 (Model 1 vs Model 2)
5. Phase 3 — 법정화폐 결제 (오프체인)
6. Phase 4 — 릴리스 실행
7. 분쟁·환불 경로의 구조적 한계
8. Model 2 상호운용: `PermitFlushBundler` 구현 (v0.1.0)
9. 플랫폼 운영 체크리스트
10. 결론 및 다음 단계

---

## 1. 비즈니스 모델

### 참여자

| 역할 | 주소 표기 | 책임 |
|------|-----------|------|
| 판매자 B | `B_addr` | ERC20 보유 + 판매 의사. 에스크로에 입금 |
| 구매자 A | `A_addr` | 법정화폐 지급 + ERC20 수령 |
| 플랫폼 | `Platform` | 매칭 엔진, 중재자, 번들러 릴레이어 |

### 거래 경제 (샘플)

| 항목 | 금액 | 비고 |
|------|------|------|
| 거래 액수 | 1000 USDC | A가 법정화폐로 지급할 상응액 |
| 플랫폼 수수료 (각측 1%) | 10 USDC | |
| 판매자 B 입금액 | **1010 USDC** | 거래 액수 + B의 수수료 |
| 구매자 A 수령액 | **990 USDC** | 거래 액수 − A의 수수료 |
| 플랫폼 수익 (per trade) | **20 USDC** | 양측 수수료 합 |

### 서명자 구성

**2-of-3 threshold** = {A, B, Platform}.
- 정상 경로: B + Platform (A의 법정화폐 수령 확인 후)
- 분쟁 경로 1 (B가 수령 확인 거부): A + Platform
- 분쟁 경로 2 (A가 미지급 주장): B + Platform으로 환불 (§7 한계 참조)

---

## 2. 전체 거래 흐름

```mermaid
flowchart TB
    subgraph phase1["Phase 1 — 매칭 (오프체인)"]
        M["플랫폼: salt · 서명자셋 · 어댑터 결정<br/>예측 볼트 주소 생성"]
    end

    subgraph phase2["Phase 2 — 판매자 입금"]
        direction LR
        M1["Model 1 — transfer<br/>(B가 실제 잠금)"]
        M2["Model 2 — permit<br/>(B가 서명만)"]
    end

    subgraph phase3["Phase 3 — 오프라인 법정화폐 결제"]
        Off["A → B 은행이체<br/>B 입금 확인"]
    end

    subgraph phase4["Phase 4 — 릴리스"]
        Release["B + Platform 서명 → 번들러 실행<br/>FixedSplitter가 A(990) + Platform(20)로 분배"]
    end

    phase1 --> phase2 --> phase3 --> phase4

    M1 -.분기.-> Release
    M2 -.분기.-> Release
```

---

## 3. Phase 1 — 매칭 (오프체인)

매칭 엔진이 buy / sell order를 쌍지은 직후 플랫폼 백엔드가 다음을 순차 수행:

### 3.1 거래 고유 `salt` 생성

```js
salt = keccak256(tradeId || B_address || A_address || timestamp)
intentTag = keccak256("trade-" + tradeId)
```

### 3.2 서명자 셋 구성

```js
// 2-of-3: 주소 오름차순 정렬 필수 (core의 서명 검증 로직)
signers = sort([A_addr, B_addr, Platform_addr])
signersRoot = computeSignersRoot(signers)  // Merkle double-hashed leaves
```

### 3.3 어댑터(FixedSplitter) 인스턴스 배포

**왜 Splitter가 아닌 FixedSplitter인가**:
- Splitter(비율)는 입금액에 비례 분배 → B가 정확히 1010을 안 넣으면 A의 수령액이 틀어짐(위험)
- FixedSplitter(절대값)는 A에게 **고정 990** 지급을 보장
  - B가 1020을 넣어도 A는 정확히 990 수령 (초과 30은 REMAINDER=Platform)
  - B가 1000만 넣으면 `InsufficientAmount` revert → 거래 자동 중단 (보호 장치)

```js
fixedSplitter = deploy FixedSplitter(
    token: USDC,
    recipients: [A_addr],               // 구매자만 수령자로
    amounts: [990 * 10**6],             // A의 고정 지급액
    remainderRecipient: Platform_wallet, // 초과분은 플랫폼 (= 최소 20)
    intentTag: intentTag
)
```

### 3.4 예측 볼트 주소 계산

```js
initCode = factory.computeInitCode(
    USDC, fixedSplitter.addr, 1010e6, expiresAt=T+24h, signersRoot, threshold=2
)

// Model 1 경로: FlushBundler가 CREATE2 실행
predictedForFlush  = predictAddress(flushBundler, salt, initCode)

// Model 2 경로: PermitFlushBundler가 실행
predictedForPermit = predictAddress(permitFlushBundler, salt, initCode)
```

### 3.5 플랫폼 UI에 노출

- B에게 (Model 1 선택 시): `predictedForFlush`를 "입금 주소"로 제시
- B에게 (Model 2 선택 시): permit 서명 UI를 제시
- A에게: "B 입금 완료 후 법정화폐 송금" 준비 상태
- 내부 DB: `{ tradeId, salt, predictedForFlush, fixedSplitter, signersRoot, intentHash, model }`

---

## 4. Phase 2 — 판매자 B의 입금 (두 모델)

### 4.1 Model 1 — transfer (표준 P2P 에스크로)

```mermaid
sequenceDiagram
    participant B as 판매자 B
    participant USDC
    participant Vault as predictedForFlush<br/>(코드 없음)
    participant Indexer as 플랫폼 인덱서

    B->>USDC: transfer(predictedForFlush, 1010e6)
    USDC->>Vault: balance += 1010
    USDC-->>Indexer: Transfer 이벤트
    Indexer->>Indexer: 해당 주소 입금 감지 → DB에 "funded" 마크
    Indexer-->>B: UI에 "입금 확인됨" 표시
    Indexer-->>A: UI에 "이제 법정화폐 보내세요" 활성화
```

**특성**
- B는 평범한 ERC20 transfer 1회. 번들러 불필요.
- 자금이 **물리적으로 잠긴 상태** — CREATE2 불변식이 잠금 메커니즘.
- 플랫폼 인덱서가 `USDC.Transfer(_, predictedForFlush, _)` 이벤트 구독으로 감지.
- B가 입금 후 마음 바꿔도 자금 회수 불가 — 릴리스 인텐트 또는 별도 환불 인텐트(= 다른 CREATE2 주소)에 해당하는 서명 수집이 선행돼야 함.

### 4.2 Model 2 — permit (고급 UX, `PermitFlushBundler` v0.1.0로 지원)

```mermaid
sequenceDiagram
    participant B
    participant Platform as 플랫폼 서버
    participant BWallet as B 지갑<br/>(아직 USDC 보유)

    Note over Platform: 1010e6 permit 요청 UI
    B->>Platform: signPermit(spender=PermitFlushBundler, value=1010e6, deadline=T+24h)
    Platform->>Platform: permit 서명 저장 (DB)
    Note over Platform,B: 자금은 B 지갑에 그대로. 잠김 없음, soft commitment 상태.
```

**특성 & 제약**
- B의 tx 0회 (서명만). UX 압도적 우위.
- **자금은 B 지갑에 그대로** — B가 마음 바꾸면 다른 곳에 쓰거나 이체 가능 → griefing 가능.
- griefing 결과: 릴리스 시점에 `transferFrom` 실패 → 거래 실패, 단 **도난은 발생 안 함** (A의 법정화폐는 B의 지갑 잔액 확인 후 송금하므로).
- 필수 UX 방어 장치: 플랫폼이 "A의 법정화폐 송금 전 B 지갑 잔액 실시간 확인" 필수. 잔액이 permit value 아래로 떨어지면 즉시 거래 중단, A에게 송금 보류 알림.

### 4.3 두 모델 선택 기준 (플랫폼 운영 레버)

| 상황 | 모델 | 이유 |
|------|------|------|
| 신규 B / KYC 낮음 | Model 1 강제 | 실제 잠금으로 신뢰 최소화 |
| 고신뢰 B / 반복 거래 | Model 2 허용 | UX 우위, tx 비용 절감 |
| 거액 (>10k USDC) | Model 1 강제 | griefing 리스크 수용 불가 |
| 소액 + 빠른 매칭 필요 | Model 2 | 빠른 매칭·빠른 취소 |

---

## 5. Phase 3 — 오프라인 합의

```mermaid
sequenceDiagram
    participant A as 구매자 A
    participant Platform
    participant B as 판매자 B
    participant Bank as 은행

    Platform-->>A: "B 입금 확인, 법정화폐 보내세요"
    A->>Bank: 1,320,000 KRW 이체 (B의 계좌)
    A->>Platform: "송금 완료" 마크 + 거래 참조번호
    Platform-->>B: "A가 송금했다고 주장. 계좌 확인하세요"
    B->>Bank: 입금 확인
    B->>Platform: "입금 받았음" 마크
    Platform->>Platform: 릴리스 단계 준비<br/>(intent digest 생성 + B·Platform 서명 요청)
```

**플랫폼 운영 포인트**
- A의 "송금 완료 주장"과 B의 "확인"의 시차가 분쟁 창구 개방. 보통 타이머(예: 15~30분) 후 B 미응답 시 자동 분쟁 에스컬레이션.
- 플랫폼은 이 단계에서 어떤 온체인 액션도 수행하지 않음 — 서명 수집은 Phase 4.

---

## 6. Phase 4 — 릴리스 실행

### 6.1 정상 경로 (B + Platform 합의)

```mermaid
sequenceDiagram
    autonumber
    participant B
    participant P as Platform
    participant Srv as 플랫폼 서버
    participant FB as FlushBundler
    participant Vault
    participant FS as FixedSplitter
    participant A
    participant PW as Platform 지갑

    Note over B,P: intent digest 구성 (vault 기준 EIP-712)
    B->>Srv: sig_B = sign(digest)
    P->>Srv: sig_P = sign(digest)

    Note over Srv: threshold=2 만족. 서명자 주소 오름차순 정렬
    Srv->>FB: deployAndSpendThenFlush(<br/>salt, initCode,<br/>[sig_sorted], [proof_sorted],<br/>fixedSplitter)

    FB->>Vault: CREATE2 배포
    Vault->>Vault: spend: sig 검증 + Merkle proof 검증
    Vault->>FS: USDC.transfer(fixedSplitter, 1010)
    Vault->>Vault: selfdestruct(fixedSplitter)

    FB->>FS: flush()
    FS->>FS: received=1010, TOTAL_FIXED=990, remainder=20
    FS->>FS: emit FixedDistribution(USDC, 1010, 20, tag)
    FS->>A: USDC.transfer(A, 990)
    FS->>FS: emit Paid(USDC, A, 990, tag)
    FS->>PW: USDC.transfer(PW, 20)
    FS->>FS: emit Paid(USDC, PW, 20, tag)

    Srv-->>Srv: 인덱서가 이벤트 감지 → tradeId 완료 처리
```

**핵심 사실**
- 한 트랜잭션에서 `deploy + spend + flush + 분배` 완료. 중간 관찰 윈도우 0.
- A는 990 USDC 수령. 플랫폼은 20 USDC 수령. B는 온체인에서 아무것도 받지 않음(법정화폐는 Phase 3에서 이미 수령).
- 릴레이어는 누구든 가능. 보통 플랫폼이 대신 호출(가스 대납) → 20 USDC 수수료에서 흡수.

### 6.2 분쟁 경로 (B 서명 거부 시)

```mermaid
sequenceDiagram
    participant A
    participant P as Platform
    participant B
    participant Srv as 플랫폼 중재

    Note over A,B: B가 "입금 안 받았다" 주장
    A->>Srv: 은행 이체 증빙 제출 (계좌번호/이체 영수증)
    B->>Srv: 반박 또는 미응답
    Srv->>Srv: 수동 검토 (수일 가능)

    alt A 손 (법정화폐 실제 송금됨)
        Srv->>A: "A 손. 릴리스 진행"
        A->>Srv: sig_A
        P->>Srv: sig_P
        Srv->>Srv: [A, P] 2개 서명으로 FlushBundler 호출
        Note over Srv: 정상 경로와 동일 플로우.<br/>서명자만 B 대신 A.
    else B 손 (A의 증빙 불충분)
        Srv->>B: "B 손. 환불 진행"
        Note over Srv: ⚠️ 환불은 별개 인텐트 필요 — §7 참조
    end
```

**2-of-3의 위력**: 서명자가 3명이라 어떤 2명 조합이든 합의하면 릴리스 가능. B가 거부해도 A + Platform 가능.

---

## 7. 환불 구조의 구조적 한계

ephemeral 볼트의 `TO`는 immutable. "릴리스 to A" 와 "환불 to B"는 서로 다른 intent → 서로 다른 CREATE2 주소. (flex 볼트는 이 제약이 없어 같은 볼트에서 방향 선택 가능 — §0 가족 선택 노트 참조.)

### 7.1 선택지 비교

| 옵션 | 설명 | 평가 |
|------|------|------|
| **옵션 1**: 릴리스 주소에만 자금 두고 환불 불가 | 자금은 릴리스 경로에만. 플랫폼이 자사 지갑에서 B에게 수동 환불 + 향후 릴리스로 회수 | ✅ 실무 권장 |
| **옵션 2**: 양방향 대비 (dual-intent pre-registration) | 릴리스 · 환불 주소 각각 사전 계산. B가 한쪽에만 입금 → 그 방향만 가능 | 복잡도↑, UX 혼란 |
| **옵션 3**: 분쟁 결과를 어댑터가 immutable로 분기 | 분쟁 결과가 immutable이어야 쓸모 있는데 현실 분쟁은 가변 → I3 외부 의존 위반 | ❌ 구현 불가 |

### 7.2 실무 권장: 옵션 1 (플랫폼 흡수)

실제 LocalBitcoins / Paxful 등이 택하는 접근. 수수료 수익이 환불 비용을 상쇄:

```
거래 100건 × 20 USDC = 2000 USDC 월 수익
분쟁 환불 10건 × 1010 USDC 손실 흡수 → 단기 불가

→ 플랫폼 자사 운영자본으로 환불 선처리 후 B에게 청구
→ B가 응하지 않으면 블랙리스트 + 향후 거래 차단
```

PureMultisig의 single-intent 모델은 **분쟁 없는 단방향 릴리스**에 최적화되어 있고, 분쟁 환불은 플랫폼 비즈니스 로직이 해결해야 하는 영역 — spec v1.md §7의 "Not suitable for" 명시와 일치.

---

## 8. Model 2 상호운용: `PermitFlushBundler` v0.1.0

> **구현 완료 (2026-04-21)**. 본 문서가 제기한 gap이 해당 번들러로 채워짐.
> 파일: `extensions/models/ephemeral-permit/bundlers/permit-flush-bundler/PermitFlushBundler.sol`
> 상세: `extensions/models/ephemeral-permit/bundlers/permit-flush-bundler/README.md`

### 8.1 수행 범위

`permit → transferFrom → deploy → spend → flush` 5단계를 한 트랜잭션에 원자적으로 실행:

```solidity
function permitDeployAndSpendThenFlush(
    PermitArgs calldata p,
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address adapter
) external returns (address vault);
```

어느 단계든 실패 → tx 전체 revert → **permit nonce까지 롤백** → 사용자는 같은 서명으로 재시도 가능.

### 8.2 번들러 커버리지 매트릭스 (4종 완성 시점)

| 입금 \ 후처리 | 어댑터 flush 불필요 | 어댑터 flush 필요 |
|---------------|----------------------|---------------------|
| ERC20 permit  | PermitBundler        | **PermitFlushBundler** |
| ETH msg.value | DepositBundler       | (미구현) DepositFlushBundler |
| 사전 펀딩     | BundlerHelper (core) | FlushBundler        |

P2P 시나리오의 **Model 1(사전펀딩)** = FlushBundler, **Model 2(permit)** = PermitFlushBundler. 두 모델이 동등한 완성도로 지원됨.

### 8.3 테스트로 확인된 P2P 시나리오

`test/extensions/bundlers/PermitFlushBundler.t.sol::test_p2p_scenario_with_FixedSplitter`:

- 판매자 B가 1010 USDC permit 서명
- 볼트 AMOUNT=1010, TO=FixedSplitter(recipients=[A], amounts=[990], REMAINDER=Platform)
- 한 tx에서 A가 990, Platform이 20 USDC 수령
- B의 tx 0회 완결
- 이벤트 `FixedDistribution(USDC, 1010, 20, tag)` + `Paid(USDC, A, 990, tag)` + `Paid(USDC, Platform, 20, tag)` 발행

### 8.4 Model 1 vs Model 2 번들러 선택 정리

```mermaid
flowchart TD
    Start([거래 개설]) --> Q{어느 모델?}
    Q -->|Model 1<br/>(transfer)| M1[FlushBundler 사용<br/>Path c 사전 펀딩]
    Q -->|Model 2<br/>(permit)| M2[PermitFlushBundler 사용<br/>permit 서명으로 입금+릴리스 원자화]
    M1 --> Predict1["predicted = predictAddress(flushBundler, salt, initCode)"]
    M2 --> Predict2["predicted = predictAddress(permitFlushBundler, salt, initCode)"]
    Predict1 --> RelM1[deployAndSpendThenFlush]
    Predict2 --> RelM2[permitDeployAndSpendThenFlush]
    RelM1 --> Final[A 990 + Platform 20 USDC]
    RelM2 --> Final
```

**주의**: 두 번들러의 예측 주소가 **다르다**. 거래 개설 시점에 어느 번들러를 쓸지 확정 → 그 번들러 주소로 예측 → intent 서명. 릴리스 시점에 번들러를 바꾸면 서명 무효가 됨. 플랫폼 UI가 모델을 확정해 B와 A에게 제시해야 함.

---

## 9. 플랫폼 운영 체크리스트

### 9.1 인프라 맵

```mermaid
flowchart LR
  subgraph server["플랫폼 서버"]
    Match[매칭 엔진]
    PCalc[예측 주소 계산]
    SigColl[서명 수집 UI]
    Relay[번들러 릴레이어]
    Idx[이벤트 인덱서]
    Wallet[플랫폼 운영 지갑<br/>= 수수료 수령]
    Arbit[분쟁 중재 UI]
  end

  subgraph onchain["온체인"]
    FS["FixedSplitter 인스턴스<br/>(거래마다 새로)"]
    FB["FlushBundler<br/>PermitFlushBundler"]
    Vault["CREATE2 Vault<br/>(거래마다 새로)"]
  end

  Match --> PCalc --> SigColl
  SigColl --> Relay --> FB
  FB --> Vault --> FS
  FS -.이벤트.-> Idx
  Idx -.현황.-> Match
  Wallet -.수수료.-> Wallet
  Arbit -.개입 서명.-> SigColl
```

### 9.2 온체인 비용 추정

| 항목 | 가스 | ETH (@20 gwei) | USDC 환산 (@ 2000 $/ETH) |
|------|------|----------------|--------------------------|
| FixedSplitter 배포 | ~150k | 0.003 | ~6 USDC |
| Vault 배포 + spend + flush | ~500k | 0.010 | ~20 USDC |
| 거래당 합계 | ~650k | 0.013 | ~26 USDC |

**판단**: 거래당 수수료 20 USDC < 가스 비용 26 USDC → **현재 시세에서 플랫폼이 가스 대납 시 손실 가능**.
- 대응 1: 수수료 올림 (1% → 1.5% 또는 최소 수수료 설정)
- 대응 2: 4337 Paymaster로 B·A에게 가스 부담 전가 UX 유지
- 대응 3: L2 배포 (가스 1/10 ~ 1/100)

### 9.3 수수료 수집 경제

`FixedSplitter.REMAINDER_RECIPIENT = 플랫폼 지갑`이므로:
- 모든 거래의 수수료가 자동으로 플랫폼 지갑에 누적
- 배치 정산 불필요, 실시간 on-chain 집계
- `Paid(USDC, Platform_wallet, _, _)` 이벤트 인덱싱 → 월별 수수료 수익 표를 block-accurate로 산출 (감사·회계 친화적)

### 9.4 리스크 프로파일 비교

| 리스크 | Model 1 | Model 2 |
|--------|---------|---------|
| B의 griefing (입금 후 미서명) | 2-of-3 분쟁 경로로 해결 | B가 지갑에서 자금 이동 → 릴리스 실패 |
| B의 잔액 이탈 감지 | N/A (자금 잠김) | 플랫폼이 실시간 잔액 모니터링 필수 |
| A의 미결제 후 법정화폐 취소 | 2-of-3 B+Platform 환불 → 오프체인 처리 | 동일 |
| 분쟁 해결 비용 | 플랫폼 흡수 | 동일 |
| 구현 현재 가능 여부 | ✅ FlushBundler v0.1.0 | ✅ PermitFlushBundler v0.1.0 |

### 9.5 EXPIRES_AT 설계

- 거래 시한에 맞춰 설정 (예: 24h)
- 너무 길게 두면 서명 재사용 윈도우 확대
- 너무 짧으면 분쟁 창구 닫힘
- 권장: 거래 타입별 기본값 (송금 1h, 실물 배송 72h 등)

### 9.6 intentTag 운영

- `intentTag = keccak256("trade-" + tradeId)` 규칙 고정
- 인덱서가 이 값으로 off-chain DB ↔ on-chain 이벤트 1:1 매핑
- 감사 시: tradeId → intentTag → on-chain 이벤트 전체 조회 가능

---

## 10. 결론 및 다음 단계

### 10.1 지금 당장 가능한 것

**Model 1 · Model 2 모두 현재 확장 7종으로 완전 운영 가능** (2026-04-21 기준).

Model 1 (transfer 기반) 컴포넌트:
- `extensions/common/adapters/fixed-splitter/FixedSplitter.sol` — 수수료 분배
- `extensions/models/ephemeral-escrow/bundlers/flush-bundler/FlushBundler.sol` — 원자화 릴리스
- `core: EphemeralMultisigSpend` / `BundlerHelper` / `PureMultisigFactory`

Model 2 (permit 기반) 컴포넌트:
- `extensions/common/adapters/fixed-splitter/FixedSplitter.sol` — 동일
- `extensions/models/ephemeral-permit/bundlers/permit-flush-bundler/PermitFlushBundler.sol` — permit + 입금 + 릴리스 5단계 원자화
- core 동일

두 모델 모두 **비트코인 P2P 플랫폼과 동등 이상의 ERC20 P2P 거래 서비스** 제공 가능. Model 2는 UX 압도적 우위(판매자 tx 0회).

### 10.2 중장기 확장 후보 (우선순위 순)

1. **L2 배포** (Base / Arbitrum / Optimism) — 거래당 가스를 $1 미만으로 낮춤. 필수.
2. **4337 Paymaster 통합** — B/A가 ETH를 안 가져도 거래 성사. 모바일 사용자 대상.
3. **분쟁 중재 DAO** — 플랫폼 단독 중재에서 다자 중재로 확장. 신뢰 분산.
4. **다자 거래 어댑터** — 한 거래에 3자 이상 개입(예: 거간인, 물류 업자) 시 FixedSplitter의 추가 수령자로 확장.

### 10.3 본 시나리오가 PureMultisig 스펙과 충돌하는 지점

- 분쟁 환불은 구조적으로 PureMultisig 모델 밖 → **플랫폼 비즈니스 로직으로 해결**
- Model 2는 "자금 실질 잠금"이 없어 엄격한 trust-minimization 요구 시 부적합
- 대규모 거래(수십억 원 단위)는 PureMultisig보다 Safe 같은 다중-tx 멀티시그가 적합 — 스펙 §7 "Not suitable for" 그대로

---

## 관련 문서

- [`spec/v1.md`](../../spec/v1.md) — core spec (frozen)
- [`docs/extension-insights.md`](../extension-insights.md) — 확장 철학·판단 트리
- [`extensions/common/adapters/fixed-splitter/`](../../extensions/common/adapters/fixed-splitter/) — 본 시나리오의 분배 어댑터
- [`extensions/models/ephemeral-escrow/bundlers/flush-bundler/`](../../extensions/models/ephemeral-escrow/bundlers/flush-bundler/) — Model 1 경로의 릴리스 번들러
- [`extensions/models/ephemeral-permit/bundlers/permit-bundler/`](../../extensions/models/ephemeral-permit/bundlers/permit-bundler/) — permit 단독
- [`extensions/models/ephemeral-permit/bundlers/permit-flush-bundler/`](../../extensions/models/ephemeral-permit/bundlers/permit-flush-bundler/) — Model 2 경로(permit + flush)
