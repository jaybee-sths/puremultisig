# LoggingForwarder — 설계 근거

> 본 문서는 `spec/extensions/logging-forwarder-v1.md`가 담은 **결정들**이 왜 그렇게 내려졌는지를 기록한다. handoff-notes.md가 core에 대해 하는 역할을 이 확장에 대해 수행.

---

## 1. 왜 "첫 확장"을 LoggingForwarder로 골랐는가

### 1.1 선택지 후보

파일럿 후보는 세 가지였다 (CLAUDE.md §10):

| 후보 | 가치 | 리스크 | 복잡도 |
|------|------|--------|--------|
| **LoggingForwarder** (어댑터) | 이벤트 부재 해소 — 운영 필수 | 낮음 (stateless) | 낮음 |
| **PermitBundler** (번들러) | ERC20 approve UX 제거 | 중간 (permit 검증 surface) | 중간 |
| **Splitter** (어댑터) | 분배 이체 패턴 | 낮음 | 중간 (비율 수학) |

### 1.2 선택 이유

- **인프라 검증이 주 목적**: 첫 확장은 `extensions/` 레이아웃·foundry profile·CI split이 실제로 동작하는지를 보는 것이 더 중요함. 기능 자체는 최대한 단순해야 했다.
- **순수성 필수조건의 4개 항목을 **모두** 명확히 충족**하는 가장 작은 예제: immutable 파라미터, no admin, no fee, pass-through. 이후 어댑터 리뷰 시 "LoggingForwarder에 비춰 보면 어떤가"라는 기준점이 생김.
- **운영 관측성**은 실자금 투입의 전제조건. core 수정 없이 확보할 수 있음을 코드로 증명하는 것이 §2 영역 모델의 정당성 자체가 된다.

---

## 2. 주요 설계 결정

### 2.1 왜 ETH/ERC20을 한 컨트랙트에서 처리하는가 (두 개 컨트랙트로 분리하지 않고)

**대안**: `LoggingForwarderETH` / `LoggingForwarderERC20` 두 개로 분리.

**채택**: 단일 컨트랙트 + `TOKEN` immutable로 경로 분기.

**이유**:
- 배포되는 **인스턴스**는 어차피 분리됨 (각 인텐트마다 별도 어댑터 배포). 클래스만 공유해도 의도 고정성은 동일.
- 코드 중복 제거(이벤트 정의, `_forwardETH` 헬퍼 재사용).
- 경로 비대칭(ETH는 receive로 자동, ERC20은 flush 필요)을 **한 파일 주석**에 모아둘 수 있어 문서화에 유리.

**대가**:
- `WrongAssetMode` 에러 경로가 추가됨 (ERC20 인스턴스가 ETH를 받으면 revert).
- 컴파일된 바이트코드는 양쪽 경로를 다 포함 (약간 더 큼).

가스는 수 바이트 수준이므로 문서화 이득이 우위.

### 2.2 왜 `INTENT_TAG`가 immutable인가 (함수 파라미터가 아니라)

**대안**: `flush()` 호출 시 tag를 인자로 받기.

**채택**: 생성자에서 바인딩.

**이유**:
- flush가 permissionless이므로 호출자가 임의의 tag를 넘길 수 있으면 이벤트 위·변조가 가능.
- 서명자가 TO 주소에 동의한다는 것이 "이 tag로 인덱싱된다"까지 commit하는 모델이 더 깔끔.
- immutable은 CREATE2 주소에 영향 → 같은 token/recipient라도 tag가 다르면 다른 주소. 인스턴스 식별자 역할도 겸한다.

### 2.3 왜 `receive()`에서만 `WrongAssetMode`를 체크하고 ERC20 flush에서는 체크 안 하는가

**비대칭 의도**:
- `receive()`는 "ETH 경로 전용 입구"라는 명확한 의미가 있음. ERC20 인스턴스가 ETH를 받으면 명백한 오사용 → 즉시 revert가 자금 보존에 기여 (tx 전체 revert → 자금 원위치).
- ERC20 `flush()`는 **이미 잔액이 있을 때만** 호출되므로 "잘못된 자산" 개념이 모호함. 잔액이 있다 = 누군가 이 주소로 보냈다. 의도된 토큰이면 forward, 다른 토큰이면 그냥 잔액이 누적될 뿐(본 컨트랙트는 관심 없음).

결과: `WrongAssetMode`는 **입구 가드**, `NoBalance`는 **출구 가드** 역할.

### 2.4 왜 ERC20 복구 함수(rescue/sweep)를 두지 않았는가

"ERC20 인스턴스에 ETH가 들어오면 락"이라는 한계가 있는데도 복구 함수를 두지 않은 이유:

- **복구 함수 == admin**. 누군가(서명자든 배포자든 public이든)가 호출할 권한이 생기면, 그 권한의 정의 자체가 `L2: no admin` 위반.
- 복구 함수를 public으로 두면 — 누구나 자금을 빼갈 수 있다는 뜻이므로 말이 안 됨.
- 서명자만 호출 가능하게 하려면 — 또 다른 서명 검증 로직이 필요. 볼트의 역할을 재구현하는 꼴.

결국 복구 포기가 "어댑터는 상태 없음" 원칙의 비용. 서명자가 ERC20 인스턴스 주소로 ETH를 보내는 상황 자체가 드물기 때문에 받아들일 만한 트레이드오프.

### 2.5 왜 `flush()`가 permissionless인가

**대안**: `FINAL_RECIPIENT`만 호출 가능하게.

**채택**: 누구나 호출 가능.

**이유**:
- 볼트 core의 spend가 permissionless인 것과 대칭. S6(equal peers) 철학과 일관.
- 릴레이어·인덱서·자동화 봇이 자발적으로 flush를 트리거할 수 있어 UX 개선.
- 악용 시나리오 없음: flush는 FINAL_RECIPIENT에만 전달. 제3자가 호출해도 자산이 엉뚱한 데로 가지 않음.

---

## 3. 구현상 함정들 (향후 확장 작성자를 위한 학습)

### 3.1 Import 경로의 길이

`test/extensions/adapters/LoggingForwarder.t.sol`에서 core를 import할 때 `../../../src/...`가 된다. 세 단계 상위로 거슬러 올라가는 것이 어색해 보일 수 있으나, 이것이 §2 영역 경계의 물리적 표현이다 — 테스트 코드조차 "core는 멀리 있다"는 사실을 명시적으로 쓰는 편이 좋다.

### 3.2 Stack too deep (E2E 테스트)

볼트 + 번들러 + 어댑터를 한 함수에서 조립하면 로컬 변수 수가 빠르게 15개를 넘어 `via_ir=false`에서 컴파일 불가.

**해결 1** (채택): `[profile.ext]`와 `[profile.all]`에 `via_ir = true` 지정. Core의 `[profile.default]`는 그대로 `via_ir=false` — I4(재현빌드)가 via_ir 설정에 민감하기 때문.

**해결 2** (예비): 서명·proof 생성을 내부 헬퍼 `_prepareE2E`로 추출하여 로컬 변수 수 감소. 이 파일은 두 가지를 다 적용.

### 3.3 `vm.expectEmit`과 내부 호출

볼트 → 어댑터 순서로 내부 호출이 일어날 때 이벤트는 어댑터 주소에서 발행됨. `vm.expectEmit(..., address(f))`의 5번째 인자로 발행자 주소를 명시하면 외부 tx(`bundler.deployAndSpend`) 안에서 발생한 내부 이벤트도 매칭된다.

### 3.4 `forge fmt`의 이벤트 줄바꿈 선호

긴 이벤트 선언을 여러 줄로 쓰면 fmt가 한 줄로 합쳐버린다 (line_length=120 이내이면). 처음부터 한 줄로 작성하는 편이 diff가 깔끔.

---

## 4. 다음 단계 제안

이 파일럿을 기반으로 다음 확장 후보:

1. **LoggingBundler**: `vault.spend()` + `forwarder.flush()`를 한 tx로 묶는 번들러 변형. ERC20 경로의 원자성 확보.
2. **Splitter**: 비율 기반 분배 어댑터. LoggingForwarder의 패턴을 따르되 N명의 recipient를 immutable array로 바인딩.
3. **PermitBundler**: ERC20 approve UX 제거. 가장 UX 효과 큰 번들러.

세 개 다 본 파일럿에서 검증된 `extensions/<name>/` + `test/extensions/<name>/` + `spec/extensions/<name>-v1.md` + `docs/extensions/<name>-rationale.md` 네 파일 세트로 시작한다.
