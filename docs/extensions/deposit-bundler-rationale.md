# DepositBundler — 설계 근거

> PermitBundler-rationale와 쌍. 두 번들러를 나란히 놓고 읽으면 "번들러 축의 두 입금 방식"이 드러난다.

---

## 1. 왜 "두 번째 번들러"에 DepositBundler인가

PermitBundler가 ERC20의 approve UX를 해결한 뒤 남는 자연스러운 대칭성 — ETH 입금 UX도 같은 수준으로 끌어올리는 것. extension-insights.md §3.1의 후보 6개 중:

- DepositBundler: 구현 ~40줄, 명백한 대칭성
- BatchBundler: 더 복잡, 기본 패턴 위의 2차 기능
- PaymasterBundler: 4337 의존으로 학습 곡선 큼
- MEV-protected: 인프라 세팅 무거움

가장 작은 작업량으로 "두 번들러가 서로 대칭"이라는 패턴을 완성할 수 있는 것이 DepositBundler.

---

## 2. 주요 설계 결정

### 2.1 "msg.value를 예측 주소로 직접 forward" vs "번들러가 잠시 보유 후 create2 value로 전달"

**대안**: create2의 value 인자에 msg.value를 직접 넣어 "컨트랙트 생성 순간" 입금.

**채택**: 먼저 `predicted.call{value}("")`로 예측 주소에 잔액을 쌓은 뒤, 별도의 `create2(0, ...)`로 코드만 배포.

**이유**:
- EVM은 "empty account + balance" 상태의 주소에 create2로 코드를 심는 것을 허용. 순서를 "입금 → 배포"로 가져가면 논리가 선형적이고 디버깅 시 중간 상태 관찰 가능.
- create2의 value 인자에 msg.value를 넣는 방식도 가능하지만, 그러려면 assembly의 create2 opcode stack에 msg.value를 올려야 함 → 코드 약간 더 복잡.
- 두 방식 모두 같은 최종 상태를 만드므로 "읽기 쉬운 쪽"을 택함.

### 2.2 `DepositFailed` 에러를 둔 이유

`predicted.call{value}("")`는 **거의 항상 성공**한다 — 빈 계정으로의 ETH 송금은 표준 EVM 동작. 그럼에도 `ok` 반환값을 검사하고 `DepositFailed`를 던지는 이유:

- **방어적 프로그래밍**: 혹시 예측 주소에 이미 이상한 코드가 등장(또 다른 CREATE2로 누가 선점)했고 그 코드가 receive를 revert시킨다면 `ok = false`가 됨. 해당 상황에선 이후 create2도 실패할 텐데, 에러를 명확히 구분해서 디버깅에 도움.
- **문서화**: 에러 이름이 "여기서 실패할 수 있다"를 자체 설명.
- 비용: extra check 1회. 무시 가능.

### 2.3 `amount 검증 안 함` 원칙 유지

PermitBundler와 마찬가지로 `msg.value`와 볼트 AMOUNT의 관계를 번들러에서 검증하지 않는다. B5(initCode 파싱 없음) 준수. 오프체인 도구의 책임.

**단** DepositBundler는 amount 불일치에 대한 결과가 PermitBundler와 다르게 좀 더 관대함:
- msg.value > AMOUNT: selfdestruct가 초과분 수거 → TO에 합산 → **자금 손실 없음**
- msg.value < AMOUNT: core의 TransferFailed → tx 롤백 → **자금 손실 없음**

PermitBundler의 "초과분 락" 리스크와 달리 DepositBundler는 자금 손실 경로가 없다. 이건 ETH/selfdestruct의 구조적 혜택.

### 2.4 `payable`을 명시적으로 둔 이유

PermitBundler는 ETH 수령이 없으므로 payable 아님. DepositBundler는 payable 필수. 단순 결정이지만 번들러의 두 축(ETH vs ERC20)을 `payable` 유무로 한 눈에 구분할 수 있게 됨.

### 2.5 이벤트 발행 안 함 (PermitBundler와 동일 이유)

- ETH 흐름은 trace에서 관찰 가능
- TO가 어댑터라면 어댑터가 이벤트 발행
- 번들러 자체 이벤트는 중복

---

## 3. 구현 함정

### 3.1 EIP-6780 코드 삭제는 tx 외부에서만 관찰 가능

테스트에서 `selfdestruct` 직후 `predicted.code.length == 0`을 assert하면 **실패한다**. 이유: Solidity 0.8.18+ / Cancun의 selfdestruct는 **트랜잭션이 종료되는 시점**에 코드를 지우지, opcode 실행 순간에 지우지 않는다. 테스트 함수는 tx 내부에서 실행되므로 코드가 아직 보인다.

core의 `EphemeralMultisigSpend.t.sol` 주석에도 같은 경고가 있으며, `test/core/Invariants.t.sol`는 이 때문에 "opcode 스캔"으로 우회한다. DepositBundler 테스트는 단순히 **잔액이 0**인지 확인(balance는 즉시 관찰 가능).

### 3.2 create2 assembly 패턴은 PermitBundler와 동일하게 사용

복붙에 가깝지만, 번들러마다 자기 deployer 주소로 `create2`를 실행해야 하므로 공용 라이브러리로 빼기 어색. ~8줄 assembly이므로 각 번들러가 자체 보유.

---

## 4. PermitBundler와의 쌍 맺음이 주는 보너스

두 번들러 완성으로 "pre-hook 카테고리의 기본 2축"이 자리잡음:

| 축 | PermitBundler | DepositBundler |
|----|---------------|----------------|
| 자금 유형 | ERC20 | ETH |
| 사용자 서명 수 | 2 (permit + intent) | 1 (intent) |
| 사용자 tx 수 | 0 (릴레이어 호출) | 1 (본인 호출 또는 4337) |
| 토큰 표준 의존 | EIP-2612 | 없음 |
| 초과 입금 안전성 | 볼트에 락 (위험) | TO에 자동 수거 (안전) |
| 구현 규모 | ~60줄 | ~40줄 |

향후 번들러 확장은 이 두 축의 **변형/조합**으로 분류 가능:
- `DepositFlushBundler`: DepositBundler + 어댑터 flush
- `PermitFlushBundler`: PermitBundler + 어댑터 flush
- `BatchDepositBundler`: DepositBundler N개 intent
- `PaymasterBundler`: DepositBundler 또는 PermitBundler + 4337 paymaster

---

## 5. 다음 단계에 남긴 힌트

### 5.1 FlushBundler (다음 작업)

어댑터 3종의 ERC20 2단계 문제(spend 후 별도 flush 필요)를 해결. 본 DepositBundler는 ETH 전용이라 이 문제를 겪지 않음(ETH 어댑터는 receive로 자동 처리). 그러나 ERC20 쪽은 여전히 `BundlerHelper.deployAndSpend` + 별도 flush tx가 필요한 상태.

### 5.2 Composable bundler (먼 미래)

여기까지 오면 "번들러 조합" 제어가 필요해짐. 지금은 각 번들러가 단일 책임이지만, 4개 이상 조합이 필요해지면 `BundlerOrchestrator` 같은 제네릭 계층 검토. 단, "제네릭 post-call"은 신뢰 경계를 크게 넓히므로 제한적 조합(예: pre-funder × post-flusher 2축 고정)이 더 안전.
