# Splitter — 설계 근거

> `spec/extensions/splitter-v1.md`가 담은 결정들의 **왜**. LoggingForwarder-rationale과 같은 역할로, 두 번째 어댑터에서 추가로 등장한 고민들을 기록.

---

## 1. 이 확장의 목적

두 가지가 동시에 걸려 있다:

1. **실사용 기능**: 급여 분배, 공동 수익 배분, 수수료 N-way 정산 — 가장 흔한 "단일 이체를 여러 명에게" 패턴
2. **인프라 압력 테스트**: 배열 파라미터 · 정수 나눗셈 · N-way 호출 등 LoggingForwarder에 없던 복잡도가 어댑터 패턴 안에서 여전히 순수성을 유지할 수 있는가를 검증

두 목적이 한 방향으로 수렴했기에 이 확장이 선택되었다.

---

## 2. 주요 설계 결정

### 2.1 배열을 어떻게 "immutable" 처리할 것인가

**제약**: Solidity는 dynamic-array `immutable`을 지원하지 않음. `address[] immutable` 선언은 컴파일 에러.

**검토한 대안들**:

| 대안 | 판정 |
|------|------|
| A. Storage 배열 + setter 없음 + TOTAL_SHARES만 진짜 immutable | **채택** |
| B. Merkle root을 immutable로 저장, flush 시 (recipients, shares) preimage 제출 | UX 나쁨 — 호출자가 전체 배열을 항상 들고 다녀야 함 |
| C. 고정 크기 `address RECIPIENT_0, _1, …, _7` 8개 슬롯 하드코딩 | 유연성 0, 이벤트 경로가 추악해짐 |
| D. EIP-3448 MetaProxy로 runtime bytecode에 embed | I1(no DELEGATECALL) 위반 — 이미 §6.1에서 거절된 패턴 |
| E. 바이트코드에 직접 인코딩(Huff 수동 구성) | PoC 범위 밖, 유지보수 어려움 |

A가 "실질 immutable + 구현 단순" 균형. 설계 문서에 "setter 없음은 의미적 immutable과 동치"를 명시해 추후 감사자가 동일한 결론을 내리게 했다.

### 2.2 Dust를 어디로 보낼 것인가

`X * s[i] / totalShares`의 합은 정수 나눗셈 때문에 `X`에 약간 못 미친다. 남은 wei(최대 N-1)를 어떻게 처리할지 네 가지 옵션:

| 옵션 | 장단 |
|------|------|
| ① `recipients[0]`에 흡수 | **채택**. 예측 가능 · 단순 · 서명자가 0번의 역할을 명시적으로 인지 |
| ② 별도 `DUST_RECIPIENT` immutable | 복잡도↑. 실익 없음(0번을 dust-holder로 쓰면 되는 일) |
| ③ `dust != 0`이면 revert | UX 나쁨 — 매 인텐트마다 shares 합이 amount의 약수여야 함 |
| ④ 어댑터에 방치 | L3(잔액 0 보장) 위반. "관리 불가능한 자산"을 만드는 건 어댑터 철학에 반함 |

채택 이유:
- **결정론**: 어느 수령자가 dust를 받는지가 구성 시점에 고정돼 있어야 서명자가 commit할 수 있음
- **0번이라는 선택의 이유**: 인덱스 0은 "첫 번째 언급된 수령자" = 자연스러운 "대표"로 해석 가능. 관례적으로 treasury·DAO multisig·payroll 관리자 등이 이 자리에 간다

### 2.3 Paid 이벤트 발행 순서 (0번을 마지막에)

**구현상 이유**: dust는 "총합 - 다른 수령자들의 몫"으로 계산하는 것이 가장 단순. 그러려면 다른 수령자를 먼저 처리해야 함.

**부수 효과**: 이벤트 순서가 1 → 2 → … → N-1 → 0이 된다. 인덱서 측에서 혼동이 있을 수 있으므로 spec §3.3에 명시해 둠.

### 2.4 `shares[i] == 0` 허용

**문제**: 누군가 처음 구성 시에는 분배에 포함시키고 싶으나 이번 구성에서는 0%를 주고 싶은 상황(예: "팀원이긴 한데 이번 프로젝트 기여 없음").

**결정**: 허용. 0-amount `Paid` 이벤트도 발행 — 인덱서는 "이번 분배에서 이 주소는 0을 받았다"는 정보를 얻는다.

**대안이었던 것**: shares[i] == 0을 생성자에서 revert. 거절 이유 — "어차피 아무 자산도 안 가는데 왜 명단에 있는가"는 off-chain 의미론이지 on-chain 로직 문제가 아님.

### 2.5 자기 참조 차단 (`SelfRecipient`)

**공격 시나리오**: 누군가 `recipients[i] = address(this)`로 Splitter를 만들면, 분배 시 본 컨트랙트가 자기 자신에게 자산을 보내게 되어 잔액이 계속 쌓이고 L3(잔액 0 보장)가 깨짐. ETH의 경우 receive()가 재귀 호출되어 더 나쁜 상황 가능.

**방어**: 생성자에서 `recipients[i] == address(this)` 검사. 생성자 안에서도 `address(this)`는 이미 최종 배포 주소로 확정돼 있음(EVM CREATE 의미론). 따라서 이 검사는 배포 직전에 잡을 수 있다.

**테스트**: `vm.computeCreateAddress(msg.sender, nonce)`로 다음 배포 주소를 예측해서 recipients에 넣는 테스트를 작성. 이 기법은 다른 확장에서도 재사용 가능하므로 기록.

### 2.6 All-or-nothing (partial 분배 금지)

**대안이었던 것**: "수령자 i가 revert하면 그 사람 몫은 건너뛰고 나머지는 전송 + 이벤트".

**거절 이유**:
- 자산이 어댑터에 일부 남으면 L3 파괴
- "건너뛴 수령자의 몫은 어떻게 되는가"가 또 다른 복잡한 결정을 유발
- 악의적 수령자가 일부러 revert해서 자기 몫을 0번에게 몰아주는 경제가 생김

부수 효과: 운영자는 수령자 리스트를 꼼꼼히 검증해야 함. Splitter를 쓰기 위한 책임이 서명자에게 명확히 부여됨.

---

## 3. 구현상 함정 (향후 확장 작성자 학습)

### 3.1 생성자에서 `address(this)`는 이미 확정

Solidity 초보자가 헷갈리기 쉬운 지점. 생성자 코드가 실행될 때 `address(this)`는 이미 "이 CREATE(2)가 배치할 최종 주소"로 세팅되어 있다. 그래서 `SelfRecipient` guard는 생성자 내에서 정상 작동한다.

### 3.2 E2E 테스트의 ERC20 flow는 "2회 호출"을 반영해야 함

LoggingForwarder 테스트에서도 있었던 패턴이지만 Splitter에서도 반복. 볼트 spend는 `bundler.deployAndSpend` 1회, flush는 `sp.flush()` 1회. 두 호출 사이에는 어댑터가 자산을 **조용히 보유**한 상태이므로 중간 assert가 가능(테스트에서 실제로 확인).

### 3.3 `vm.computeCreateAddress` 활용

foundry의 `vm.computeCreateAddress(deployer, nonce)`는 다음 CREATE가 배치할 주소를 RLP 규칙에 따라 계산. 자기 참조 테스트나 사전 예측이 필요한 경우 요긴하다. `vm.getNonce(deployer)`와 조합.

### 3.4 이벤트 토픽 제한

`event Paid(..., address indexed recipient, uint256 amount, ...)`에서 amount는 indexed가 아님. indexed 슬롯은 4개 제한 + amount는 범위 검색이 의미 없어서 data 슬롯에 둠. 인덱서가 amount별 필터링을 원한다면 그건 off-chain 파싱의 몫.

---

## 4. LoggingForwarder와의 관계

두 어댑터는 **독립적**으로 유지한다. 코드 재사용(base contract 추출)을 하지 않은 이유:

- 각 확장이 self-contained해야 감사 경계가 분명해짐
- 공통 패턴이 아직 3개 이상 반복되지 않음 — 성급한 추상화 지양
- "pass-through adapter의 템플릿"은 문서 수준에서 확립하면 충분

세 번째 어댑터(아마 Timelock 계열)가 생기면 그때 공통 조상(예: `PassthroughAdapterBase`)을 추출하는 것이 적기.

---

## 5. 다음 단계에 남긴 힌트

- **SplitterBundler**: `vault.spend()` + `splitter.flush()`를 한 tx로 묶는 번들러 변형. LoggingBundler가 먼저 만들어지면 거의 동일 구조 → 둘을 묶어 generic `FlushBundler`로 일반화 가능
- **M-of-N 급여 시스템**: 같은 recipients/shares로 매주 intent만 바꿔 반복 사용. intentTag에 주차 정보를 넣어 인덱싱
- **Conditional splitter**: 조건부 비율이 필요하면 별개 어댑터(`ConditionalSplitter`)로 분리. 이 어댑터는 "조건" 자체가 immutable이 될 수 있는 형태여야 함(오라클 의존은 §6에서 거절)
