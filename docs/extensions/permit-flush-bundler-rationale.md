# PermitFlushBundler — 설계 근거

> PermitBundler + FlushBundler의 합성 번들러. **네 번째 번들러**. 비즈니스 주도 gap-filling의 첫 사례 — 문서 작성(`docs/scenarios/p2p-trading-platform.md`)이 먼저 이 번들러의 필요성을 명시적으로 제기한 뒤 구현됨.

---

## 1. 존재 이유

### 1.1 실무 시나리오가 구조적으로 요구

`docs/scenarios/p2p-trading-platform.md` §8에서 명시된 gap:

| 번들러 | Model 2(permit) + FixedSplitter 조합 지원? |
|--------|---------------------------------------------|
| PermitBundler | ❌ flush 안 함 → FixedSplitter 자산 보유 정지 |
| FlushBundler | ❌ 사전 펀딩 전제, permit 미사용 |
| **PermitFlushBundler** | ✅ |

이 번들러 없이는 **실무 P2P 플랫폼의 Model 2 상호운용이 불가능**. 문서가 먼저 제기 → 구현이 그 뒤를 따르는 패턴 — 본 번들러의 rationale이 기존 다른 확장과 가장 다른 지점.

### 1.2 "차기 확장"으로 기록된 기존 rationale들

- `docs/extensions/flush-bundler-rationale.md §5.1`: "PermitBundler의 전 과정 + 본 번들러의 flush를 한 tx에 처리. 실제 운영에서 가장 흔한 'permit + 어댑터 분배' 시나리오를 1 tx로 완결."
- `docs/extensions/deposit-bundler-rationale.md §4`: 향후 번들러 조합 후보로 `PermitFlushBundler` 언급
- `docs/extensions/permit-bundler-rationale.md §5`: "PermitFlushBundler가 ERC20 경로 원자성 확보의 자연스러운 귀결"

세 rationale에서 동일한 방향이 누적 지목되었으므로, 이 번들러는 **기존 설계 원칙의 논리적 귀결**. 새로운 철학 도입이 아님.

---

## 2. 주요 설계 결정

### 2.1 상속·래핑 대신 직접 합성 (가장 핵심)

**대안 A**: PermitBundler 상속 후 flush 단계 추가
**대안 B**: 내부에서 `permitBundler.permitDeployAndSpend()` 호출 후 `flushBundler.deployAndSpendThenFlush()` 호출
**대안 C**: (채택) 모든 로직을 PermitFlushBundler 한 파일에 직접 구현

### 거절 사유

**대안 A (상속)**:
- Solidity multi-inheritance 복잡성
- 더 큰 문제: `create2` 실행 시 `address(this) = 자식 컨트랙트` 주소가 되므로 예측 주소 계산에서 부모의 역할이 의미 없음 → 상속이 본 번들러의 독립성에 기여하지 않음

**대안 B (래핑)**:
- `permitBundler.permitDeployAndSpend(...)` 호출 시 **내부 `create2` deployer = PermitBundler**
- 본 번들러 호출로 트리거된 vault의 예측 주소가 PermitBundler 기준 → 본 번들러의 고유 예측 주소 안 생김 → 본 번들러가 **실질적으로 PermitBundler의 릴레이어**로 전락

**대안 C (직접 합성, 채택)**:
- 각 번들러 self-contained (CLAUDE.md 원칙 유지)
- 감사 시 한 파일로 완결, diff·reverts 추적 용이
- 예측 주소 deployer = 본 컨트랙트 → 고유성 확보
- 코드 중복은 ~60줄 정도 (permit+create2+spend 템플릿). 중복 비용 < 래핑 비용

### 2.2 interface를 로컬 선언 (확장 간 import 의존 회피)

`IERC20Permit`과 `IFlushable`을 본 파일에서 재선언. PermitBundler.sol / FlushBundler.sol과 동일 시그니처. 재선언이 "구조적 타이핑"을 활용 → 타 확장 수정이 본 번들러에 전파되지 않음 (확장 독립성).

대가: 인터페이스 정의의 3번 중복. 수용 가능한 수준 (~10줄).

### 2.3 Struct 재정의 (`PermitArgs`)

PermitBundler에도 동일 이름 구조체가 있으나 본 컨트랙트가 직접 선언. 이유: 인터페이스 선언과 같은 원리. 구조체는 ABI 호환성 관점에서 동일 필드·순서면 상호 호환됨.

### 2.4 Event 발행 안 함

PermitBundler·FlushBundler와 동일. 번들러 레벨 이벤트는:
- ERC20 Transfer (permit + transferFrom 경로)
- 어댑터의 `Paid` / `Forwarded` / `Split` / `FixedDistribution`

위 조합으로 충분. 번들러 자체 이벤트는 중복.

---

## 3. 실행 순서 6단계 정당화

```
1. permit        ← 가장 먼저. 실패 시 다른 단계로 가기 전 cheap revert.
2. predicted 계산 ← pure computation. 실패 경로 없음.
3. transferFrom  ← permit 성공 후에만 의미 있음. 여기서 실패하면 nonce 롤백 보호 발동.
4. create2       ← transferFrom 성공 후. 자금이 이미 예측 주소에 있어야 vault 잔액이 맞음.
5. spend         ← vault 존재 후. core의 서명 검증 경로.
6. flush         ← spend 성공 → 어댑터 잔액 생김 → 분배 가능.
```

이 순서는 각 단계의 **선행 조건**을 엄격히 준수. 순서를 바꾸면:
- 2↔3 스왑: 자금 보낸 뒤 계산 → 의미 없음 (transferFrom의 to가 predicted)
- 3↔4 스왑: vault 만든 뒤 자금 넣음 → vault.spend 시점에 잔액 없어 실패

6단계 직선 플로우가 가장 자연스러움.

---

## 4. 테스트 전략

### 4.1 Happy path 3종 — IFlushable 보편 호환성 검증

- `test_p2p_scenario_with_FixedSplitter`: docs/scenarios 수치 그대로 재현
- `test_happy_with_Splitter`: 비율 분배 호환 확인
- `test_happy_with_LoggingForwarder`: 단일 수령자 호환 확인

3개 어댑터 모두 동작 → IFlushable 인터페이스 프로토콜이 실제로 보편적임을 증명.

### 4.2 Error path 5종

- permit 실패 (expired / invalid sig) → 토큰 컨트랙트가 revert
- transferFrom 실패 (false 반환) → 본 번들러의 TransferFromFailed
- CREATE2 실패 (salt 충돌) → 본 번들러의 DeployFailed
- flush 실패 (빈 어댑터) → 어댑터의 NoBalance 전파 + 전체 롤백

### 4.3 nonce 롤백 검증 (B4 원자성의 꽃)

`test_reverts_when_flush_target_empty_and_nonce_rolls_back`:
- permit은 성공적으로 호출됨 (nonce가 1로 올라갈 것)
- 이후 단계(transferFrom → spend → flush) 중 하나가 실패
- 전체 revert 후 `token.nonces(owner)`가 0으로 복원되는지 확인

EVM의 atomic revert가 permit state에도 적용됨을 코드로 보증. 이 성질 덕분에 사용자는 같은 서명으로 재시도 가능 — UX 중요 포인트.

---

## 5. 현재 번들러 4종 완성 시점의 재평가

```
볼트 생애주기:
  [입금]     ────→    [deploy + spend]    ────→    [flush]

ERC20 입금:  PermitBundler / PermitFlushBundler
ETH 입금:    DepositBundler
사전 펀딩:   FlushBundler / BundlerHelper (core)
```

### 5.1 번들러 커버리지 매트릭스

| 입금 \ 후처리 | adapter flush 불필요 | adapter flush 필요 |
|---------------|----------------------|---------------------|
| ERC20 permit  | PermitBundler        | **PermitFlushBundler** ✓ |
| ETH msg.value | DepositBundler       | (미구현) DepositFlushBundler |
| 사전 펀딩     | BundlerHelper        | FlushBundler        |

### 5.2 남은 gap: `DepositFlushBundler`

ETH + 어댑터 flush 조합. 우선순위는 낮음 — ETH 어댑터는 대부분 `receive()`에서 자동 분배되어 flush가 NoBalance로 실패하는 케이스가 흔함. **잔여 ETH 수거 시나리오**에서만 의미 있음.

구현 난이도는 PermitFlushBundler와 유사 (~80줄). 필요 시점에 빠르게 추가 가능.

### 5.3 PaymasterBundler (4337)

번들러 아키텍처가 안정된 상태에서 4337 통합을 검토할 타이밍. B/A가 ETH 없이도 거래 가능 → 모바일 사용자 UX 완성.

구현 난이도 높음 (EntryPoint 통합, validateUserOp, UserOperation 인코딩 등). 별도 세션에서 전용 탐구.

### 5.4 `BundlerOrchestrator` 같은 제네릭 패턴은?

여기까지 오면 번들러 4개가 선형 조합(입금 방식 × 후처리 방식 2×2)의 점진적 채움임이 드러남. 매번 새 번들러를 하드코딩하는 것이 아쉬워 보일 수 있음.

하지만:
- 제네릭 post-hook / pre-hook 호출기는 신뢰 경계 확장 (악의적 hook이 자산 탈취 가능)
- 디버깅 악화, 가스 오버헤드
- 번들러 수가 (입금 축 N) × (후처리 축 M)으로 bounded되어 있어 폭발적이지 않음

판단: 현재 수준의 조합 폭발(4×4 = 16이 이론적 최대지만 실무는 4~5개 조합만 사용)은 **명시 번들러로 감당 가능**. BundlerOrchestrator는 먼 미래 시점의 검토 대상으로만 남김.

---

## 6. 구현 함정

### 6.1 permit 서명을 테스트에서 재생산할 때

ERC20PermitMock의 `DOMAIN_SEPARATOR`와 테스트의 `_signPermit` 헬퍼가 정확히 일치해야 서명 검증 통과. 본 번들러 테스트는 PermitBundler 테스트와 동일한 `_signPermit` 헬퍼를 복붙 재사용 — 실수 위험 제거. 공유 헬퍼로 빼는 것도 대안이지만 확장 독립성 원칙상 복붙 유지.

### 6.2 예측 주소가 **다른 번들러들과 다르다**는 점

같은 intent(token, to, amount 등)도:
- BundlerHelper 예측 주소
- PermitBundler 예측 주소
- FlushBundler 예측 주소
- DepositBundler 예측 주소
- **PermitFlushBundler 예측 주소**

가 모두 다름. 오프체인 도구는 릴리스에 사용할 번들러를 **사전에 확정**한 뒤 그 번들러 주소로 예측해야 함. 릴리스 시점에 번들러를 바꾸면 서명된 intent가 무효가 됨.

### 6.3 `adapter` 파라미터 = intent TO와 일반적으로 같음

실무 대부분의 케이스에서 `adapter == intent의 TO`. 그러나 파라미터로 분리해둔 것은 향후 체이닝 시나리오(FixedSplitter의 REMAINDER_RECIPIENT가 다른 Splitter 인스턴스인 경우 등) 대비 — FlushBundler와 동일 설계 원칙.

---

## 7. 요약

- **문서 주도 개발**: scenarios 문서가 먼저 gap을 명시 → 구현이 그것을 채움. 다른 확장과 가장 큰 차이.
- **직접 합성 원칙**: 상속·래핑이 아니라 로직 직접 인라인. CLAUDE.md의 self-contained 원칙 유지.
- **B6 strict flush 전수 준수**: 기존 FlushBundler와 동일한 엄격 모드. Partial state 금지.
- **번들러 4종 완성**: ERC20·ETH × permit·deposit·pre-fund의 2×2 매트릭스에서 가장 실무 수요 높은 4개 완성. ETH+flush 조합은 보류.
