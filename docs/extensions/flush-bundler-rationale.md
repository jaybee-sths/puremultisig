# FlushBundler — 설계 근거

> 세 번째 번들러. 이 지점에서 번들러 카테고리의 기본 문법이 자리잡는다.

---

## 1. 왜 이 번들러가 필요한가 — "ERC20 2단계 문제"의 실체

LoggingForwarder / Splitter / FixedSplitter 세 어댑터 모두 동일한 구조적 문제를 가진다. ERC20 경로에서:

```
Stage 1: vault.spend()
    ├─ IERC20.transfer(TO, AMOUNT)    ← 훅 없음. 어댑터는 "조용히" 잔액 증가
    └─ selfdestruct(TO)

Stage 2: [외부 호출자]
    └─ adapter.flush()                ← 실제 분배 + 이벤트
```

두 Stage가 분리되면:

- **관찰 가능 중간 상태**: 어댑터가 자산을 보유한 채 정지한 블록 ~ 여러 블록에 이르는 "inert period" 존재
- **누가 flush하는가**: 호출자 미정. 봇, 릴레이어, 수령자 본인 등 누군가가 해야 함
- **악의적 타이밍**: 악의적 관찰자가 시장 조건을 보고 flush 타이밍 조정 가능(MEV 공간 생성)
- **인덱서**: Stage 1만 봐서는 "자금이 어댑터에 도달했다"만 알 수 있고 최종 분배 정보는 Stage 2 이벤트를 기다려야 함

FlushBundler는 Stage 1과 Stage 2를 같은 tx로 묶어 이 모든 문제를 해소.

---

## 2. 왜 "어댑터별 전용 번들러" 대신 "범용 1개"인가

**대안**: `SplitterBundler`, `LoggingForwarderBundler`, `FixedSplitterBundler` 각각 제작 — 각 번들러가 해당 어댑터와 타입 레벨로 결합.

**채택**: 하나의 `FlushBundler` + `IFlushable` 최소 인터페이스.

**이유**:
- 어댑터가 이미 공통으로 `flush()` 시그니처를 노출 → 추출 비용 0
- **새 어댑터 추가 시 자동 호환**: Timelock 등 향후 어댑터가 `flush()`만 구현하면 된다
- N배 중복 제거
- 인터페이스 결합만 있으므로 각 어댑터의 내부 로직 변경에 둔감

**대가**:
- 타입 안전성 약간 감소: 호출자가 `adapter`에 임의의 주소(flush를 구현 안 한 컨트랙트)를 넘기면 런타임에 revert. 그러나 컴파일 타임 체크는 원래 Solidity ABI 수준에서도 어렵고, 이 클래스의 런타임 실패는 테스트로 커버 가능.

### 2.1 "공통 인터페이스 추출 타이밍"의 증명

어댑터 3종이 `flush()` 시그니처를 공유하는 것은 **우연이 아닌 의도**다. LoggingForwarder 작성 시 "ERC20 경로는 flush로 수동 트리거"를 약속했고, Splitter/FixedSplitter가 그 패턴을 따랐다. 이제 FlushBundler가 이 약속을 이용한다 — 패턴이 소극적 "복붙"이 아니라 적극적 "프로토콜"이 된 순간.

---

## 3. 주요 설계 결정

### 3.1 엄격 모드 (All-or-Nothing) 선택

**대안**: `try / catch (bytes memory)` 으로 flush 실패를 swallow한 뒤 spend 결과는 유지.

**거절 이유**:
- spend 성공 + flush 실패 = 자산이 어댑터에 락. L3(어댑터 잔액 0 보장) 신뢰 훼손
- "일부 성공" 상태는 복구 경로 모호함 — 서명자가 기대한 동작이 아님
- 관대 모드가 필요하면 기존 `BundlerHelper` + 별도 flush tx 조합이 있음. FlushBundler는 "원자화 보장"이라는 명확한 가치 제공

### 3.2 사전-펀딩 전제 (path c)

**대안 A**: FlushBundler가 `payable`이 되어 ETH deposit도 같이 처리
**대안 B**: FlushBundler가 permit 입력을 받아 ERC20 입금까지 처리
**대안 C**: (채택) 펀딩은 별개 번들러 책임, FlushBundler는 deploy+spend+flush만

**이유**:
- A/B는 번들러를 "다기능"화 → 단일 책임 원칙 위배
- 조합 폭발 위험: DepositFlushBundler / PermitFlushBundler / PaymasterFlushBundler 등이 따로따로 생기게 됨
- 그럼에도 조합이 필요하면 별개 번들러로 만드는 편이 각각 단순 유지에 유리

**PermitFlushBundler의 존재 여지**는 rationale §5에 남긴다.

### 3.3 `adapter` 를 명시 파라미터로

**대안**: 볼트의 TO를 파싱해서 어댑터로 추정.

**거절**:
- initCode 해석 = B5 위반
- 체이닝 시나리오(FixedSplitter → Splitter)에서는 TO 외의 다른 어댑터를 flush해야 할 수 있음
- 명시적 파라미터가 의도를 투명하게 드러냄

### 3.4 `IFlushable`을 로컬 정의

PermitBundler가 `IERC20Permit`을 로컬 정의한 것과 동일 패턴. 공통 인터페이스를 별도 파일(periphery 등)로 빼지 않는 이유:
- 각 번들러 self-contained 유지 → 감사 시 한 파일로 완결
- 어댑터들은 자기 인터페이스를 노출하지 굳이 `IFlushable`을 import하지 않음 — 구조적 타이핑만 만족하면 됨

---

## 4. 번들러 3종의 축 정리 (3개 완성 시점의 재평가)

현재 번들러 현황:

| 번들러 | 역할 | 입력 | 출력 |
|--------|------|------|------|
| **PermitBundler** | ERC20 입금 + deploy + spend | permit 서명 + intent | 볼트 배포 완료 |
| **DepositBundler** | ETH 입금 + deploy + spend | msg.value + intent | 볼트 배포 완료 |
| **FlushBundler** | deploy + spend + flush | 사전-펀딩된 볼트 + adapter | 분배 완료 |

패턴이 뚜렷해짐 — 번들러는 **"볼트 생애주기의 특정 단계를 묶는 래퍼"**다:

```
  [입금] → [deploy + spend] → [flush]
  ↑                                 ↑
  PermitBundler / DepositBundler    FlushBundler
        (공통: BundlerHelper)
```

이 관점에서 향후 번들러는 이 단계들의 **조합**으로 정의된다:
- `PermitFlushBundler`: 입금(permit) + deploy + spend + flush (원자 완결)
- `DepositFlushBundler`: 입금(ETH) + deploy + spend + flush
- `PaymasterBundler`: 위 조합 + 가스 스폰서
- `BatchBundler`: 위 조합을 N번 반복

### 4.1 `BundlerOrchestrator` 같은 범용 패턴은?

`function execute(preHook, coreCall, postHook)` 같은 제네릭 오케스트레이터를 만들면 이 조합들이 하나의 컨트랙트로 통합 가능. 하지만:

- **신뢰 경계 확장**: 제네릭 post-hook은 "아무 함수나 호출 가능" → 번들러가 신뢰 대상이 되고, 악의적 post-hook이 자산 탈취 가능성
- **디버깅 악화**: 오케스트레이터 한 곳에서 모든 실패 경로가 섞임
- **가스 오버헤드**: 제네릭 디코딩 비용

판단: **제한적 조합(예: Permit+Flush)을 명시 번들러로 만드는 것이 안전**. 오케스트레이터는 먼 미래에 성숙도 충분할 때만.

---

## 5. 남은 작업 (rationale 끝에 표준으로 남기는 to-do)

### 5.1 PermitFlushBundler

PermitBundler의 전 과정(permit + transferFrom + deploy + spend) + 본 번들러의 flush를 한 tx에 처리. 실제 운영에서 가장 흔한 "permit + 어댑터 분배" 시나리오를 1 tx로 완결.

예상 구조:
```
function permitDeployAndSpendThenFlush(
    PermitArgs calldata p,
    bytes32 salt, bytes calldata initCode,
    bytes[] calldata sigs, bytes32[][] calldata proofs,
    address adapter
) external returns (address vault)
```

PermitBundler 70줄 + FlushBundler 30줄 ≈ 100줄 예상. 구현 난이도 낮음.

### 5.2 DepositFlushBundler

ETH 경로의 동일 조합. 단, ETH 어댑터는 대부분 `receive()`에서 자동 분배하므로 flush가 필요한 경우는 한정적 — 구현 우선순위 낮음.

### 5.3 어댑터 base 추출 (PassthroughAdapterBase)

`flush()` 시그니처가 정식 "프로토콜"로 격상됐으므로, 어댑터 base 추출 시 해당 함수를 **abstract 인터페이스**로 고정하는 것이 자연스러움. 네 번째 어댑터(Timelock 등) 추가 시점에 이 방향으로 진행.
