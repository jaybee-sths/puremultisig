# FixedSplitter — 설계 근거

> Splitter-rationale와 쌍. 두 어댑터를 나란히 놓고 읽으면 "어댑터 축의 두 기본 형태"가 드러난다.

---

## 1. Splitter와 왜 분리했는가

### 1.1 시나리오 차이

| 문장 | 적합 어댑터 |
|------|-------------|
| "이 금액을 40%/35%/25%로 나눠줘" | Splitter |
| "Alice 5000, Bob 3000, 나머지 treasury" | FixedSplitter |

두 문장은 **서로를 정확히 바꿔 표현할 수 없다**. 비율 표현을 절대값으로 환산하려면 분배 시점의 총액을 미리 알아야 하고(보통 불가능), 절대값을 비율로 환산하려면 총액이 고정되어야 한다(또 불가능).

### 1.2 설계 속성 차이

|                          | Splitter                 | FixedSplitter             |
|--------------------------|--------------------------|---------------------------|
| dust 개념 존재           | O (정수 나눗셈 잔여)     | X (remainder는 다른 의미) |
| remainder 개념 존재       | X                        | O (의도된 잔액)           |
| 실패 모드                | 수령자 revert만          | + InsufficientAmount      |
| 잔여분 귀속 슬롯         | recipients[0] (묵시적)   | REMAINDER_RECIPIENT (명시) |

속성이 4축에서 다르다. 합치면 둘 중 하나를 어색하게 타협해야 한다.

### 1.3 "하나로 합치는 UnifiedSplitter"를 만들지 않은 이유

`mode` 플래그 추가 옵션도 있었으나:
- 어댑터 필수조건 중 "단일 규칙 기반 pass-through"(§C — 확정적)가 깨짐 — 모드에 따라 다른 규칙
- 서명자가 "TO 주소에 동의"할 때 어떤 모드인지를 함께 검증해야 함 → 신뢰 경계 확장
- 테스트·감사 surface 증가. 두 규칙의 교차 케이스까지 검증해야 함
- 결과적으로 "두 어댑터가 섞인 한 파일"이 되어 코드 길이가 거의 두 배

두 개 분리가 **각각은 단순**, **유지보수 비용은 선형 증가**. 합치면 단일 파일이지만 복잡도는 곱셈으로 늘어난다.

---

## 2. 주요 설계 결정

### 2.1 REMAINDER_RECIPIENT를 필수 파라미터로

**대안**: 옵셔널로 두고 `address(0)`이면 remainder를 `recipients[0]`에 더하기(Splitter와 동일 관례).

**채택**: 항상 명시적 파라미터. `address(0)`도 허용하지만 **의도적 burn**으로 해석.

**이유**:
- Splitter의 dust(wei 단위)와 FixedSplitter의 remainder(의도된 수수~수만 단위)는 규모가 다름 — dust는 관례로 묵시 처리가 합당하지만 remainder는 명시 처리가 안전
- "초과분이 어디로 가는가"가 FixedSplitter의 **핵심 의도**이므로 서명자가 반드시 선택해야 할 대상. 옵셔널이면 무의식적으로 default에 의존하게 됨
- `address(0)` 허용이 "burn"이라는 극단 옵션까지 포용해 UX를 좁히지 않음

### 2.2 `received < TOTAL_FIXED`는 revert (partial 금지)

**대안들**:
- pro-rata 축소: 모두에게 비율 축소해서 지급
- 순서대로 채우기: 자금 소진까지 순서대로 지급
- partial revert: 일부만 지급 후 나머지 revert(불가능 — atomicity)

**채택**: 무조건 revert.

**이유**:
- pro-rata는 의도 왜곡 ("Alice 5000" 서명했는데 3000 받으면 그건 다른 인텐트)
- 순서대로는 "Alice는 풀 지급, Bob은 반만" 같은 비대칭 발생 — 불공정
- revert 시 자산은 어댑터 잔액으로 유지됨 → 서명자는 재펀딩으로 복구 가능 (ERC20 경로). ETH 경로는 볼트 spend가 revert되어 자산이 볼트에 남아 있고, 추가 펀딩 후 재시도 가능
- "예상과 다르면 중단한다"가 서명 의도와 가장 정합적

### 2.3 REMAINDER 이벤트 발행 조건 (`remainder > 0`)

`remainder == 0`이면 REMAINDER 주소로의 `Paid` 이벤트를 발행하지 않는다.

**대안이었던 것**: "Splitter의 0-amount Paid 정책처럼 항상 발행".

**거절 이유**:
- Splitter에서 0-amount 이벤트는 "shares[i]==0으로 명시적으로 구성한 수령자"에 대응 — 의미 있음
- FixedSplitter의 `remainder == 0`은 "received가 정확히 TOTAL_FIXED였다"는 우연한 상황 — 별도 이벤트 발행의 의미가 희박
- 인덱서가 "remainder 여부"를 판정하려면 `FixedDistribution.remainder` 필드 하나면 충분

### 2.4 SelfRecipient 범위 확장

Splitter는 recipients만 검사했지만 FixedSplitter는 `REMAINDER_RECIPIENT`까지 검사. 자산 락 공격 표면이 하나 더 있기 때문.

### 2.5 `amounts[i] == 0` 허용 (Splitter와 일관)

"이번 분배에서 이 사람은 0 받는다"는 정보가 의미 있을 수 있음 — 인덱서 측에서 "명단에는 있었음"을 기록.

---

## 3. 구현 함정

### 3.1 Insufficient 체크를 먼저

수령자 루프 중간에 자금이 모자라 revert하면 partial state가 되기 쉽다(EVM은 자동 롤백하지만 코드 리뷰어 관점에서 미스 유발). 루프 진입 전에 `received < TOTAL_FIXED`를 먼저 검사해 **구조적**으로 차단했다.

### 3.2 REMAINDER 이벤트 조건부 발행

단순히 "remainder > 0"으로 가드. 향후 코드 수정 시 이 조건을 풀면 REMAINDER 주소에 0 transfer이 발생하는데, 일부 ERC20은 0 transfer을 revert한다 → 치명적 버그가 됨. 가드 유지 필수.

### 3.3 Overflow 검사를 생성자의 checked arithmetic에 맡김

`sum += amounts[i]`는 Solidity 0.8+ 기본 checked. 총합이 `uint256` 범위를 넘으면 생성자에서 revert → 공격적 amounts 입력 자동 차단. 따로 overflow 검사를 추가할 필요 없음.

### 3.4 `address(0)` REMAINDER의 ERC20 케이스

대부분의 ERC20은 `transfer(address(0), x)`을 허용하지만 일부(OpenZeppelin 기본 구현 등)는 revert한다. 서명자가 `REMAINDER_RECIPIENT = address(0)`을 선택하면서 해당 토큰이 이를 불허하면 remainder 발생 시 전체 revert. 이 경우 재펀딩으로 풀 수 없고 새 인스턴스 배포가 필요. 문서 §5에 "허용되는 토큰에서만" 경고.

---

## 4. Splitter와의 조합

"비율 + 절대값" 혼합 케이스는 어떻게 처리하는가?

답: **두 어댑터를 체이닝**한다.
- Splitter의 `recipients[0]`을 FixedSplitter 인스턴스로 지정
- 또는 FixedSplitter의 `REMAINDER_RECIPIENT`을 Splitter 인스턴스로 지정

예시: "총액을 [treasury 1000 USDC, 나머지를 기여자들에게 비율대로 50/30/20]"
- Intent TO = FixedSplitter
- FixedSplitter: recipients = [treasury], amounts = [1000], REMAINDER = Splitter_address
- Splitter: recipients = [기여자들], shares = [50, 30, 20]

이러면 두 어댑터 각각은 단일 규칙을 유지하면서 조합으로 혼합 의도를 표현할 수 있다. 이것이 "어댑터는 하나의 일만 잘한다"는 원칙이 주는 작은 보너스.

---

## 5. 다음 단계에 남긴 힌트

- **세 번째 어댑터 등장으로 공통 조상 추출 타이밍**. LoggingForwarder / Splitter / FixedSplitter 세 파일에서 반복되는 패턴:
  - `TOKEN` / `INTENT_TAG` immutable
  - `receive()` → `WrongAssetMode` / `_distributeETH`
  - `flush()` → `NoBalance` 체크 + ETH/ERC20 분기
  - `_sendETH` / `_sendERC20` helpers + `Paid` 이벤트
  - 이를 `PassthroughAdapterBase` abstract contract로 추출 가능
- **추출 시기 판단**: 지금은 아직 각 어댑터가 짧고 읽기 쉬워서 유지. 네 번째 어댑터(Timelock 등) 추가 시 한꺼번에 리팩터링이 낫다.
- **FlushBundler**: LoggingForwarder·Splitter·FixedSplitter 공통의 "flush"가 2단계로 분리돼 있는 문제를 해결하는 pre-hook. 각 어댑터별 전용 번들러 대신 generic FlushBundler 하나로 통합 가능.
