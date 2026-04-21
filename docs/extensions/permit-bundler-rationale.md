# PermitBundler — 설계 근거

> 첫 번들러 확장의 설계 기록. 어댑터 3종과 비교해 구조적으로 무엇이 다른지가 핵심.

---

## 1. 왜 "첫 번들러"에 PermitBundler를 골랐는가

extension-insights.md §3.1에 후보 번들러 6종이 나열된다:

| 번들러 | UX 효과 | 구현 난이도 |
|--------|---------|-------------|
| **DepositBundler** (ETH) | ETH 선입금 제거 | 낮음 |
| **PermitBundler** (ERC20) | ERC20 approve tx 제거 | 중간 |
| **BatchBundler** | 여러 intent 배치 | 중간 |
| **PaymasterBundler (4337)** | 완전 가스리스 | 높음 |
| **MEV-protected bundler** | mempool 노출 차단 | 높음 |

**PermitBundler를 첫 번들러로 고른 이유**:

1. **실사용 가치가 가장 큼**: ERC20 인텐트가 실무 대부분이므로 approve UX 제거의 가치가 크다. ETH 경로는 이미 BundlerHelper로 충분.
2. **EIP-2612 표준과의 상호작용**이 구조적 학습거리: 외부 표준(EIP-2612) + 내부 core(EphemeralMultisigSpend) + 새로운 카테고리(bundler)가 동시에 얽힘 → 확장 생태계의 "교차 지점"을 한 번에 체험
3. **permit 관련 함정들**이 많다: nonce 관리, deadline, signature domain separator, amount 일치 등. 이걸 한번 정리해 두면 다른 번들러 작업 시 재사용 가능한 지식

### 거절된 대안

- **DepositBundler 먼저**: 너무 단순(`msg.value` forward + CREATE2). 학습 가치 낮음. Permit 먼저 정리한 뒤 만들면 30분 작업
- **PaymasterBundler 먼저**: 4337 인프라 의존이 커서 학습 곡선 급경사. 기본 번들러 패턴 잡히기 전에 도전하면 미끄러짐 위험

---

## 2. 번들러 vs 어댑터 — 첫 번들러로서 짚어둘 구조적 차이

이 문서는 **첫 번들러**의 rationale이므로, 앞으로 번들러 확장 전체에 걸쳐 통용될 구조 차이를 여기서 한 번 명확히 기록.

### 2.1 배치 위치

|                       | 어댑터                          | 번들러                        |
|-----------------------|--------------------------------|------------------------------|
| 위치                  | TO 자리(post-hook)              | pre-hook 호출자               |
| 볼트가 뭘 본다       | 어댑터 주소를 TO로 기억         | 번들러를 전혀 모름           |
| 서명자 commit 대상   | 어댑터 주소(= intent의 TO)      | 볼트 예측 주소만              |
| CREATE2 deployer 영향 | 없음                            | 번들러 주소가 예측 주소에 들어감 |

### 2.2 신뢰 경계

**어댑터**는 서명 의도의 일부이므로:
- immutable 파라미터 필수
- admin 금지 엄격
- "이 TO 주소가 무엇을 하는가"를 서명자가 사전 검증

**번들러**는 서명 의도 바깥의 편의 레이어이므로:
- immutable 파라미터 요구치는 덜 엄격(공격 시 최악 시나리오가 "예측 주소가 바뀌어서 spend가 실패"까지)
- admin 도입은 여전히 경계해야 함(배포 주소 변경 = 새 예측 주소 = 기존 서명 무효화)
- 오히려 수수료, 조건부 분기 등 추가 로직을 붙이기 더 유연

본 PermitBundler는 신뢰 요구치의 차이에도 불구하고 **어댑터 수준의 엄격함**을 유지한다: 상태 없음, admin 없음. 이유는 "번들러여도 엄격하면 손해 없다 + 첫 레퍼런스는 보수적으로".

### 2.3 테스트 구조

어댑터는 ETH receive / ERC20 flush 두 경로로 나뉘어 테스트. 번들러는 **단일 진입점**(`permitDeployAndSpend`)이므로 오케스트레이션 전체를 한 함수에서 검증한다. 결과적으로:
- 어댑터 테스트 = Unit(각 경로 개별) + Error(각 경로 오류) + E2E
- 번들러 테스트 = Unit(헬퍼) + Happy + Error(각 실패 지점) + Sanity(주소 공식)

PermitBundler 테스트는 이 레이아웃을 따름 — `test/extensions/bundlers/PermitBundler.t.sol`.

---

## 3. 주요 설계 결정

### 3.1 BundlerHelper를 래핑하지 않고 자체 CREATE2 실행

**대안**: PermitBundler가 permit + transferFrom만 하고 `bundlerHelper.deployAndSpend`를 호출.

**채택**: PermitBundler가 직접 `create2` 실행.

**이유**:
- CREATE2 deployer = PermitBundler. 오프체인은 "이 번들러 주소"만 기억하면 됨
- bundlerHelper를 래핑하면 deployer가 bundlerHelper가 되어 두 주소를 모두 알아야 함 → 혼란 가중
- 코드 중복 ~10줄이지만 독립성의 가치가 더 큼
- 향후 각 번들러가 자체 create2 실행하는 것이 일관된 패턴이 됨

### 3.2 initCode를 파싱하지 않음

**대안**: `initCode` 내의 `AMOUNT` 필드를 디코드해서 `permitArgs.amount`와 비교 → 자동 일치 검증.

**거절**:
- core의 initCode 포맷에 결합됨 → core 수정 시 본 번들러도 수정 필요
- B5 불변식(initCode 해석 없음) 파괴
- 오프체인 도구가 이미 이 검증을 해야 하는 자리임(번들러 안에서 중복)

대신 파일 상단 주석에 "오프체인 책임"을 명시하고 amount 불일치 시 실패 경로를 테스트로 커버.

### 3.3 PermitArgs를 struct로 래핑

**이유**: permit은 인자 7개(token, owner, amount, deadline, v, r, s) + 번들러 자체 인자 4개(salt, initCode, sigs, proofs). 함수 시그니처에 11개 인자는:
- stack too deep 유발
- 호출측 가독성 나쁨
- ABI 변경 시 모두가 영향

struct로 묶으니 인자 5개(struct + 4)로 감소. 테스트에서도 `_signPermit`이 struct를 그대로 반환해 전달 체인이 깔끔.

### 3.4 Event 발행하지 않음

**대안**: `PermitDeployAndSpend(owner, token, amount, vault)` 같은 번들러 레벨 이벤트.

**거절**:
- ERC20 Transfer 이벤트(permit의 transferFrom)가 이미 owner→vault 이동을 기록
- LoggingForwarder 같은 TO 어댑터가 vault→최종수령자 기록
- 번들러 레벨 이벤트는 상단 두 이벤트의 함수이며 중복
- B1(상태 없음) 정신에 맞게 발행 최소화

### 3.5 실패 시 permit nonce 롤백에 의존

EVM 원자성 덕분에 `permit` 호출이 성공한 뒤 이후 단계에서 revert하면 permit이 증가시킨 nonce까지 롤백됨. 이 특성 덕분에:
- 사용자는 같은 permit 서명으로 재시도 가능 (단, deadline이 지나지 않은 상태에서)
- "permit은 성공했는데 transferFrom은 실패"하는 어색한 중간 상태가 존재하지 않음

이건 설계라기보다 EVM 특성 활용이지만, 테스트에서 nonce 롤백을 명시적으로 검증한다(`test_reverts_whenPermitAmountLessThanVaultAmount`의 마지막 assert).

---

## 4. 구현 함정

### 4.1 EIP-712 Domain Separator 정확 재현

테스트의 `_signPermit` 헬퍼가 `ERC20PermitMock`의 DOMAIN_SEPARATOR와 정확히 일치해야 서명 검증 통과. mock의 `name`, `version`, `chainId`, `address(this)` 네 필드가 모두 맞아야 함. 초기 작성 시 한 번 엇나가면 모든 happy path 테스트가 InvalidPermitSignature로 실패하므로 `test_permit_helper_roundtrip`을 먼저 두어 **헬퍼 단독 검증**을 수행한다.

### 4.2 nonce는 `permit` 내부에서 post-increment

서명에는 "증가 전" nonce 값이 들어가야 함. mock 구현:
```solidity
uint256 currentNonce = nonces[owner];
// ... digest 계산에 currentNonce 사용
nonces[owner] = currentNonce + 1; // 성공 시에만 증가
```

실패 경로(expired/invalid sig)에서는 nonce 증가시키지 않음 — 성공 시점에만 증가하는 것이 표준.

### 4.3 `makeAddrAndKey`는 foundry 치트코드

`vm.addr`로 주소만 얻는 것보다 `(address, uint256 pk)` 튜플로 받아 바로 서명에 쓸 수 있어 편리. 이후 번들러 테스트들이 재사용.

### 4.4 `deadline`의 경계값

spec은 `require(block.timestamp <= deadline)`의 경계를 어떻게 두는지 명시하지 않음(OpenZeppelin 구현은 `>`로 체크 = deadline 시각 포함 허용). 본 mock도 `if (block.timestamp > deadline) revert` — 즉 `==`일 때는 허용. 테스트는 `vm.warp(+1)`로 명확히 초과 상황을 만든다.

### 4.5 `DeployFailed` 트리거에 `vm.etch` 사용

CREATE2 충돌을 만들려면 예측 주소에 이미 코드가 있어야 함. `vm.etch(predicted, hex"6001")`로 임의 바이트코드 심기 → create2가 address(0) 반환 → revert. 이 기법은 다른 번들러 테스트에서도 재사용.

---

## 5. 다음 단계

### 5.1 DepositBundler

가장 가벼운 후속 번들러. `msg.value` → 예측 주소 forward → CREATE2 → spend. ~30줄. PermitBundler 패턴을 ETH 경로로 단순 변환.

### 5.2 PassthroughBundlerBase?

어댑터와 달리 번들러는 공통 base 추출이 **덜 유용**해 보인다. PermitBundler와 (가상의) DepositBundler의 유일한 공통점은 "CREATE2 + vault.spend" 부분인데, 그건 겨우 10줄이고 각자 다른 pre-hook이 90%를 차지. 어댑터 3종의 공통성보다 유사도가 낮음.

판단: 번들러 공통 추출은 **하지 않고** 각자 독립적으로 두는 것이 향후 오랜 기간 유효해 보임. 네 번째 번들러가 나오면 재검토.

### 5.3 FlushBundler (어댑터와의 조합)

어댑터 3종(LoggingForwarder/Splitter/FixedSplitter)의 ERC20 경로는 모두 `flush()` 2단계 문제를 공유한다. 번들러에서 `vault.spend()` + `adapter.flush()`를 한 tx에 묶으면 원자성 확보. PermitBundler를 확장한 `PermitFlushBundler`(permit + vault + flush)도 가능. 조합 폭발을 피하려면 범용 `FlushBundler`(post-spend callback을 인자로 받는 패턴)가 더 깔끔할 수 있음 — 설계 숙제로 남김.
