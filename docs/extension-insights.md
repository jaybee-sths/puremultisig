# PureMultisig — 확장 인사이트

> 이 문서는 **frozen된 코어를 건드리지 않고** PureMultisig 위에 무엇을 올릴 수 있는가에 대한 탐색 노트다.
> Spec v1과 handoff-notes가 "코어의 why"를 기록한다면, 본 문서는 **"코어 바깥의 가능성 공간"**을 정리한다.
> 모든 제안은 S1–S6, I1–I6 불변식을 건드리지 않는 것을 전제로 한다. 건드려야 하는 아이디어는 §6 경계선에 별도 기록한다.

---

## 1. 전제: 코어는 "확장을 외부로 밀어낸" 설계다

`EphemeralMultisigSpend`는 의도적으로 **두 개의 확장 훅**만 남기고 나머지를 전부 잘라냈다.

- **pre-hook** = 누가, 어떤 tx 구성으로 배포·spend를 트리거하는가 → `BundlerHelper` 계층에서 자유
- **post-hook** = 전송 이후 자산이 어떻게 흐르는가 → **TO 주소가 contract이면 무엇이든**

볼트 자체는 "서명 검증 → 단일 transfer → selfdestruct" 외에 아무것도 하지 않는다. 이 minimalism 덕분에 기능 확장은 **조합**으로 해결된다.

```mermaid
flowchart LR
    subgraph pre["pre-hook 영역 (자유)"]
        direction TB
        EOA[EOA / 지갑]
        Bundler[BundlerHelper 변형]
        AA[ERC-4337 Entrypoint]
    end

    subgraph core["frozen core (손대지 않음)"]
        direction TB
        Vault["EphemeralMultisigSpend\n(immutable intent)"]
    end

    subgraph post["post-hook 영역 (자유)"]
        direction TB
        EOA2[EOA 수령자]
        Adapter["TO = 어댑터 컨트랙트\n(splitter / swap / bridge / ...)"]
    end

    EOA -->|path c 순차 tx| Vault
    Bundler -->|path a deployAndSpend| Vault
    AA -->|path b initCode| Vault
    Vault -->|AMOUNT 단일 transfer| EOA2
    Vault -->|AMOUNT 단일 transfer| Adapter
```

"코어는 동결, 양 끝은 자유" — 이것이 본 문서의 유일한 전제다.

---

## 2. 확장축 A. TO 어댑터 패턴

TO는 intent에 박힌 단일 수령 주소다. 서명자는 **TO 주소에 대해 서명**하는 것이지 TO의 로직을 검증하지는 않는다. 따라서 TO가 immutable한 컨트랙트 인스턴스이고 그 행동이 공개·검증돼 있다면, 사실상 원하는 post-spend 로직을 자유롭게 붙일 수 있다.

### 2.1 어댑터 카탈로그

| 어댑터 | 목적 | 핵심 설계 조건 |
|--------|------|----------------|
| **Splitter** | 단일 이체를 N명에게 비율 배분 | 비율·수령자 목록이 어댑터 인스턴스 생성 시 immutable 바인딩 |
| **Timelock** | N일 후 최종 수령자에게 자동 해제 | 해제 시각·수령자 하드코딩, admin 없음 |
| **Swap-to-stable** | 받은 즉시 USDC 등으로 스왑 | slippage 최소 out 하드코딩, router 주소 immutable |
| **Bridge endpoint** | 다른 체인으로 전달 | 대상 체인 ID·수령자 immutable |
| **Streaming** | 일시금 → Sablier/Superfluid 스트림 | 스트림 파라미터 생성자에서 고정 |
| **Event-emitting wrapper** | 인텐트 단위 이벤트 발행 (코어의 이벤트 부재 해소) | 단순 forwarder + log, 수수료 0 |
| **Treasury hook** | DAO/멀티시그 입금 + 회계 이벤트 | 입금만, 인출 로직 별도 컨트랙트 |

### 2.2 TO 어댑터의 필수 조건 (위반 시 의도 약화)

```mermaid
flowchart TD
    Start([어댑터 설계 시작]) --> Q1{admin / upgrade<br/>존재하는가?}
    Q1 -->|Yes| Reject1[볼트 의도 변질 가능<br/>→ 어댑터 부적합]
    Q1 -->|No| Q2{모든 동작 파라미터가<br/>생성 시 immutable인가?}
    Q2 -->|No| Reject2[서명자가 동의한 행동이<br/>바뀔 수 있음 → 부적합]
    Q2 -->|Yes| Q3{revert 시 서명 재사용<br/>리스크를 수용 가능한가?}
    Q3 -->|No| Mitigate[EXPIRES_AT 단축 / <br/>재시도 로직 별도 설계]
    Q3 -->|Yes| Accept([어댑터 사용 가능])
    Mitigate --> Accept
```

### 2.3 예시 플로우: Splitter 어댑터

```mermaid
sequenceDiagram
    autonumber
    participant Signers as 서명자 m명
    participant Offchain as 오프체인 코디네이터
    participant Bundler as BundlerHelper
    participant Vault as EphemeralMultisigSpend
    participant Splitter as Splitter (TO)
    participant R1 as 수령자 A (40%)
    participant R2 as 수령자 B (35%)
    participant R3 as 수령자 C (25%)

    Note over Offchain: Splitter 주소를 TO로 한 intent 생성
    Signers->>Offchain: EIP-712 서명 × m
    Offchain->>Bundler: deployAndSpend(salt, initCode, sigs, proofs)
    Bundler->>Vault: CREATE2 배포
    Bundler->>Vault: spend(sigs, proofs)
    Vault->>Vault: 서명·proof 검증
    Vault->>Splitter: transfer(AMOUNT)
    Splitter->>R1: 40%
    Splitter->>R2: 35%
    Splitter->>R3: 25%
    Vault->>Vault: selfdestruct (EIP-6780)
```

---

## 3. 확장축 B. Bundler 계층 확장

`BundlerHelper`는 **스펙상 optional**이다(§4.3 path a). 따라서 이를 상속·대체·병렬 배치하는 것은 전적으로 자유롭다. Path (b) 4337·path (c) 순차 tx도 지원되므로 번들러는 **UX 편의 레이어**로 이해하면 된다.

### 3.1 번들러 변형 카탈로그

| 번들러 | 추가 기능 | UX 효과 |
|--------|-----------|---------|
| **BundlerHelper (현재)** | deploy + spend | 베이스라인 |
| **DepositBundler** | `msg.value` → 예측 주소 forward → deploy → spend | ETH 선입금 단계 제거 |
| **PermitBundler** | ERC-2612 permit → transferFrom → deploy → spend | ERC20 approve 왕복 제거 |
| **BatchBundler** | 여러 vault deployAndSpend를 한 tx에 | 급여·배치 분배 |
| **PaymasterBundler (4337)** | 가스 스폰서 + initCode 실행 | 완전 가스리스 UX |
| **MEV-protected bundler** | Flashbots/MEV-Share 전용 submit | 서명 mempool 노출 차단 |

### 3.2 PermitBundler 플로우 예시

```mermaid
sequenceDiagram
    autonumber
    actor User as 최초 입금자
    participant Token as ERC20 (permit 지원)
    participant PB as PermitBundler
    participant Vault as Vault (예측 주소)
    participant TO

    User->>Token: signPermit(spender=PB, amount, deadline)
    Note over User,PB: 서명만. approve tx 없음.
    User->>PB: fundAndSpend(permitSig, salt, initCode, sigs, proofs)
    PB->>Token: permit(user, PB, amount, ...)
    PB->>Token: transferFrom(user, Vault, amount)
    Note over Vault: 자금이 예측 주소로 즉시 들어감
    PB->>Vault: CREATE2 + spend
    Vault->>TO: AMOUNT 전송
    Vault->>Vault: selfdestruct
```

### 3.3 4337 Paymaster 통합 (path b 기반)

Spec §4.3 path (b)는 UserOperation의 `initCode` 필드에 볼트 배포 바이트코드를 싣는 경로다. 여기에 Paymaster만 붙이면 **사용자가 ETH 한 푼 없어도** 멀티시그 spend가 가능하다.

```mermaid
sequenceDiagram
    autonumber
    participant User as 사용자 스마트 계정
    participant Entry as ERC-4337 Entrypoint
    participant Paymaster as Paymaster
    participant Vault as Vault (initCode 배포)
    participant TO

    User->>Entry: UserOperation<br/>(initCode=vault 배포, callData=spend())
    Entry->>Paymaster: validatePaymasterUserOp
    Paymaster-->>Entry: 승인 (가스 스폰서)
    Entry->>Vault: CREATE2 배포 (initCode 실행)
    Entry->>Vault: spend(sigs, proofs) 호출
    Vault->>TO: AMOUNT 전송
    Vault->>Vault: selfdestruct
    Entry->>Paymaster: postOp (가스 정산)
```

---

## 4. 확장축 C. 오프체인 코디네이션

볼트가 "서명만 있으면 누구나 spend 가능"(S6) 구조이기 때문에 오프체인 레이어는 **인프라**일 뿐 권한이 없다. 이 성질이 오히려 강력한 생태계 확장성을 준다.

### 4.1 인텐트 마켓플레이스 모델

```mermaid
flowchart TB
    subgraph off["오프체인"]
        direction TB
        Signer1[서명자 1]
        Signer2[서명자 2]
        Signer3[서명자 m]
        Pool["인텐트 풀\n(서명 + initCode + proof)"]
        R1[릴레이어 A]
        R2[릴레이어 B]
        R3[릴레이어 C]

        Signer1 --> Pool
        Signer2 --> Pool
        Signer3 --> Pool

        Pool -.브로드캐스트.-> R1
        Pool -.브로드캐스트.-> R2
        Pool -.브로드캐스트.-> R3
    end

    subgraph on["온체인"]
        Vault[Vault]
        TO
    end

    R1 -->|경쟁적 submit| Vault
    R2 -.경쟁 탈락.-> Vault
    R3 -.경쟁 탈락.-> Vault
    Vault --> TO
```

- 서명자는 서명만 생성하고 오프체인 풀에 던지면 끝
- 여러 릴레이어가 같은 인텐트를 집어 submit 경쟁 → 한 명만 성공(CREATE2 주소 충돌로 나머지는 자동 실패)
- 릴레이어 수익 모델: fee-taking forwarder TO 또는 4337 paymaster 경로에 수수료 삽입

### 4.2 멀티체인 배포 모델

같은 `signersRoot`로 여러 체인에 벨트를 배포할 수 있지만, `chainId`가 `DOMAIN_SEPARATOR`에 포함돼 있어 **체인별로 서명을 분리**해야 한다. 이것이 오히려 안전한 multi-chain 자산 운영 패턴을 만든다.

| 시나리오 | 가능 여부 | 이유 |
|----------|-----------|------|
| 같은 signer 셋으로 체인별 독립 인텐트 운영 | ✅ | chainId 분리로 cross-chain replay 불가 |
| 한 체인 서명을 다른 체인에 재사용 | ❌ | digest 자체가 다름 |
| 동일 salt로 여러 체인 같은 주소 계산 | ✅ | CREATE2는 deterministic, initCode도 동일하면 주소 동일 |
| 한 서명으로 여러 체인 동시 spend | ❌ | 각 체인용 서명 따로 필요 |

---

## 5. 확장축 D. 관측·보조 레이어

코어가 이벤트를 발행하지 않는 것은 I1–I6의 부산물이 아니라 **minimalism의 선택**이다. 그러나 실운영에서 관측은 필수이므로 외부로 밀어내면 된다.

### 5.1 관측 어댑터 패턴

```mermaid
flowchart LR
    Vault[Vault] -->|AMOUNT transfer| LogTO["LoggingForwarder TO"]
    LogTO -->|emit Spend event| Indexer[(인덱서 / 서브그래프)]
    LogTO -->|forward 100%| Final[최종 수령자]
    Indexer --> UI[운영 대시보드]
    Indexer --> Alert[모니터링 / 알럿]
```

- `LoggingForwarder`는 단순 pass-through + event emission
- 수수료 0, 업그레이드 없음, 검증 비용 최소
- 이벤트 스키마 표준화하면 생태계 전체가 같은 인덱싱 기반 공유

### 5.2 헬스체크 / 드라이런 서비스

오프체인 서비스로 제공 가능한 것들:

- **주소 일치 검증**: 사용자가 입력한 파라미터로 계산한 예측 주소 = 볼트에 명시된 주소 인지 확인
- **서명 커버리지 검증**: 수집된 서명이 `threshold` 이상이고 모두 signersRoot 멤버인지
- **만료 알럿**: `EXPIRES_AT` 임박 시 서명자·릴레이어 알림
- **funding drift 감지**: 예측 주소 잔고 != AMOUNT 이면 경고

---

## 6. 경계선: 붙여선 안 되는 조합

아래는 "외부 컴포넌트처럼 보이지만 실제로는 S/I 불변식을 깨는" 패턴이다. 이런 니즈가 생기면 **별개 프로젝트·별개 vault family**로 가야 한다(v1 스펙 Appendix B의 versioning 정책과 같은 맥락).

```mermaid
flowchart TD
    Idea([확장 아이디어]) --> C1{볼트 코드/스토리지<br/>수정 필요?}
    C1 -->|Yes| Out1[별개 프로젝트<br/>v2 family]
    C1 -->|No| C2{서명자가 의도하지<br/>않은 상태 변화 도입?}
    C2 -->|Yes| Out2[별개 프로젝트]
    C2 -->|No| C3{서명 없이<br/>spend 우회 경로<br/>생성?}
    C3 -->|Yes| Out3[S3·S4 위반<br/>거절]
    C3 -->|No| C4{admin/upgrade/pause<br/>재도입?}
    C4 -->|Yes| Out4[S2 위반<br/>거절]
    C4 -->|No| OK([확장 가능])
```

### 6.1 거절 사례

| 제안 | 왜 거절되는가 |
|------|---------------|
| 볼트 내 다중 TO / 다중 amount | I1·S3: 단일 transfer 불변식 파괴. 대안: Splitter TO |
| 취소 / 긴급 정지 | S2·S3: admin 부재 원칙 파괴. 대안: 짧은 EXPIRES_AT |
| 서명자 rotation | immutable intent 파괴. 대안: 새 intent = 새 볼트 |
| 볼트 내 수수료 로직 | 단일 transfer 파괴. 대안: fee-taking TO 어댑터 |
| pre-condition 오라클 체크를 볼트에 삽입 | I3: 외부 결정 의존 파괴. 대안: 번들러 또는 signer가 off-chain에서 조건 평가 후 서명 |
| Factory를 proxy / clone 기반으로 전환 (EIP-1167, EIP-3448, CWIA 등) | I1(no DELEGATECALL) 정면 위반. I3(impl 의존) · S5(canonical impl = coordination point)도 약화. 가스 절감 ~300–400k이지만 감사 surface 확장과 신뢰 집중이 비대칭적으로 큼. 대안: creation code 자체를 Huff/Yul로 축소, BatchBundler로 분할상환, 또는 v2 family로 분리하여 trade-off를 사용자에게 명시적으로 노출 |

---

## 7. 조합 시 고려할 리스크

확장 조합이 쉽다는 것과 안전하다는 것은 다르다. 조합 시 반드시 점검할 것:

### 7.1 신뢰 경계의 이동

볼트만 감사하는 것으로는 부족하다. 실제 서명자는 **볼트 + TO 어댑터 + 번들러**의 조합을 이해한 상태로 서명해야 한다.

```mermaid
flowchart LR
    subgraph old["볼트만 있을 때"]
        T1([서명자 신뢰 경계]) --> V1[Vault]
    end
    subgraph new["조합 시"]
        T2([서명자 신뢰 경계]) --> V2[Vault]
        T2 --> A2[TO Adapter]
        T2 --> B2[Bundler]
    end
```

- TO가 업그레이더블 → 서명 시점과 실행 시점의 TO 행동이 다를 수 있음
- 번들러가 업그레이더블 → path (a) 선택 시 예측 주소가 바뀔 수 있음(CREATE2 deployer 변경)
- **대응**: TO·번들러 모두 immutable 인스턴스만 사용, 주소별 감사 상태를 공개 레지스트리로 관리

### 7.2 서명 재사용 윈도우

볼트는 EXPIRES_AT까지 같은 서명을 몇 번이든 받아들인다. Path (c) 순차 tx에서는 selfdestruct가 코드를 삭제하지 않으므로(EIP-6780) **볼트에 다시 자금이 들어오면 재실행 가능**하다.

| 경로 | 재사용 가능성 | 대응 |
|------|---------------|------|
| path (a) bundler | 선 배포 후 같은 tx spend, selfdestruct로 코드 삭제 → 재사용 불가 | OK |
| path (b) 4337 initCode | 동일 | OK |
| path (c) 순차 tx | selfdestruct 코드 삭제 X, 재펀딩 시 재실행 가능 | EXPIRES_AT ≤ 수 시간 권장, 재펀딩 모니터링 |

### 7.3 가스 비용 누적

볼트 spend 자체가 ~700–870k gas. 여기에 TO 어댑터(splitter 3분할 ~50k, swap ~150k, bridge ~200k) + 번들러 오버헤드(~20k) = **1M+ gas가 흔한 구간**이 된다.

- 고액·저빈도 이체에 최적화된 설계
- 일반 이체용이 아님을 UI에서 명시

---

## 8. 우선순위 권장 로드맵

코어는 frozen이므로 확장은 **별도 repo 또는 같은 repo 내 `adapters/`·`bundlers/` 디렉토리**로 관리하는 것을 권장한다.

```mermaid
gantt
    title PureMultisig 생태계 확장 로드맵 (제안)
    dateFormat YYYY-MM-DD
    axisFormat %m월
    section Phase 1 — UX 해소
    DepositBundler (ETH)          :p1a, 2026-05-01, 14d
    PermitBundler (ERC20)         :p1b, after p1a, 14d
    Event-emitting TO wrapper     :p1c, after p1a, 10d
    section Phase 2 — 검증된 어댑터 카탈로그
    Splitter 어댑터 + 감사        :p2a, after p1b, 21d
    Timelock 어댑터 + 감사        :p2b, after p2a, 14d
    Swap-to-stable 어댑터 + 감사  :p2c, after p2b, 21d
    section Phase 3 — 생태계
    4337 Paymaster 레퍼런스       :p3a, after p2a, 21d
    멀티체인 배포 가이드          :p3b, after p2b, 14d
    인텐트 마켓플레이스 spec      :p3c, after p3a, 30d
```

### 8.1 Phase 1 — UX 해소 (가장 투자 대비 효과 큼)

- **DepositBundler**: 선입금 UX 제거
- **PermitBundler**: ERC20 approve 왕복 제거
- **Event-emitting wrapper**: 코어 수정 없이 운영 관측성 확보

### 8.2 Phase 2 — 검증된 어댑터 카탈로그

Splitter·Timelock·Swap-to-stable 3종을 **공식 어댑터**로 지정하고 각각 감사. 이것만 있어도 "급여 분배", "정기 해제", "자동 환전" 3대 실사용 패턴이 커버된다.

### 8.3 Phase 3 — 생태계

4337 Paymaster·멀티체인·인텐트 마켓플레이스는 생태계 성숙도에 따라. 선행 Phase가 없으면 의미 없음.

---

## 9. 판단 기준 요약

확장 아이디어를 마주쳤을 때 다음 플로우로 빠르게 분류:

```mermaid
flowchart TD
    A([새 확장 아이디어]) --> B{어디에 붙는가?}
    B -->|볼트 내부| R1[❌ v2 family로<br/>별개 프로젝트]
    B -->|TO 위치| C{TO 조건 만족?<br/>§2.2 체크}
    B -->|번들러 레이어| D{4가지 배포 경로 중<br/>하나에 대응?}
    B -->|오프체인| E{온체인 권한<br/>새로 요구?}

    C -->|Yes| OK1([✅ TO 어댑터로 구현])
    C -->|No| R2[❌ 의도 약화<br/>→ 재설계]

    D -->|Yes| OK2([✅ 번들러 변형으로 구현])
    D -->|No| R3[❌ 코어 수정 필요<br/>→ v2]

    E -->|No| OK3([✅ 오프체인 서비스])
    E -->|Yes| R4[❌ S5·S6 검토 필요]
```

---

## 10. 결론

PureMultisig은 확장이 **불가능한** 설계가 아니라 **외부로 밀어낸** 설계다. Bitcoin Script가 단순한 채로 Lightning·sidechain·Taproot 생태계를 꽃피운 것과 같은 구조적 여유가 있다.

- 코어에 기능을 더하고 싶은 충동 → 거의 모두 **TO 어댑터 또는 번들러 변형**으로 해소 가능
- 해소 안 되는 것 → 원칙적으로 v2 family에서 다룰 일
- "무엇을 붙일 수 있는가"보다 **"붙여도 서명자의 의도가 변하지 않는가"**가 유일한 설계 기준

이 문서의 제안들은 전부 코어의 S1–S6, I1–I6를 건드리지 않는다. 그 경계 안에서 사용 가치는 이미 충분히 넓다.
