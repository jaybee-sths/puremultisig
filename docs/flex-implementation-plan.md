# Flex Vault (v2) 구현 핸드오프

> 별도 세션에서 `src/vaults/flex/`를 구현하기 위한 cold-start 가이드. 이 문서 하나로 세션이 자기완결적으로 착수 가능해야 함.

---

## 0. 세션 시작 즉시 할 일

```bash
cd /Users/betweenbits/Documents/puremultisig-v1/puremultisig

# 현재 커밋·상태 확인
git log --oneline -5
git status
forge test 2>&1 | tail -3   # 104/104 passing 전제
```

**기대 상태**
- HEAD는 `6c20b16 [refactor] restore src/ umbrella, rename families → vaults` 또는 그 이후
- 워킹 트리 clean
- 104 tests passing

이 중 하나라도 어긋나면 **중단하고 원인 파악 먼저**.

---

## 1. 사전 조건 — 반드시 읽어야 할 문서 (순서)

| 순서 | 파일 | 이유 |
|------|------|------|
| 1 | `CLAUDE.md` | Stage 0 거버넌스·디렉토리·용어 |
| 2 | `spec/v1.md` | v1 ephemeral 불변식 (S1-S6, I1-I6) |
| 3 | `spec/interfaces.md` | 가족 공통 계약 |
| 4 | `src/interfaces/IFlexMultisigVault.sol` | **flex의 ABI는 이미 고정됨** — 구현이 이를 따라야 함 |
| 5 | `src/vaults/ephemeral/EphemeralMultisigSpend.sol` | 설계 참조 모델 |
| 6 | `docs/scenarios/p2p-trading-platform.md` §4 (Model 2), §8 | 실제 flex 사용 시나리오 |

---

## 2. 이미 결정된 설계 (세션에서 재논의 금지)

v1 세션에서 수십 차례 교차 검증된 결정들. 바꾸려면 별도 세션에서 철학 논의부터.

### 2.1 불변식 (v1과 공유)

- S1 Statelessness / S2 No admin / S3 Threshold-only / S4 Signature-bound / S5 No on-chain coord / S6 Equal peers
- I1 No DELEGATECALL / I2 Single-use + selfdestruct / I3 No external decision path / I4 Reproducible build (stage 0은 완화) / I5 No reentrancy surface / I6 Fixed crypto suite

### 2.2 flex 고유 차별점

| 축 | ephemeral (v1) | **flex (v2)** |
|----|----------------|---------------|
| `TO` | immutable (생성자 인자) | **spend 시점 runtime 인자** |
| 서명 대상 | 배포 전 intent digest | spend 시점에 intent digest 계산 |
| digest에 to 포함 여부 | O (immutable이므로 배포 때 확정) | O (spend 인자로 전달 + 서명) |
| single-use | selfdestruct | selfdestruct 유지 |
| 재펀딩 시 재spend | 불가 (같은 tx 재생성 필요) | 같은 설계 |

### 2.3 인터페이스 (확정됨)

`src/interfaces/IFlexMultisigVault.sol`:

```solidity
function spend(address to, bytes[] calldata sigs, bytes32[][] calldata proofs) external;
```

- `TO()` getter **없음** (immutable이 아니므로)
- 나머지 5 getter(`TOKEN`, `AMOUNT`, `EXPIRES_AT`, `SIGNERS_ROOT`, `THRESHOLD`, `DOMAIN_SEPARATOR`)는 `IMultisigVaultCommon`에서 상속

---

## 3. 구현 범위

### 3.1 신규 컨트랙트 3개

```
src/vaults/flex/
├── FlexibleMultisigSpend.sol     (vault 본체)
├── FlexFactory.sol                (computeInitCode는 to 없이)
└── FlexBundlerHelper.sol          (deploy + spend — spend 시그니처가 다름)
```

**핵심 차이점**:
- `FlexFactory.computeInitCode(...)`는 v1 대비 `to` 인자 제거
- `FlexBundlerHelper.deployAndSpend(salt, initCode, to, sigs, proofs)` — `to` 인자 추가

### 3.2 인터페이스 적합성 선언 (선택)

flex는 신규 코드라 `is IFlexMultisigVault`를 붙여 컴파일 타임 검증을 받는 것이 깔끔 (v1의 "사후 구조적 매칭" 접근과 달리).

### 3.3 테스트

```
test/core/flex/
├── FlexibleMultisigSpend.t.sol       (v1의 EphemeralMultisigSpend.t.sol 미러)
├── Integration.t.sol                  (FlexBundlerHelper 경로)
└── StructuralCompatibility.t.sol      (IFlexMultisigVault 매칭 확인)
```

목표: v1 수준 커버리지 (happy + 모든 revert 경로).

### 3.4 문서

```
spec/v2.md                             flex family 공식 스펙 (spec/v1.md 미러)
docs/flex-handoff.md (본 문서)         세션 완료 시 삭제 또는 archive
```

`docs/handoff-notes.md`는 v1의 why만 담고 있으므로 건드리지 않음 (또는 선택적으로 flex why 섹션 추가).

---

## 4. 기존 확장·번들러 호환성

### 4.1 어댑터 — 전부 자동 호환 ✅

LoggingForwarder / Splitter / FixedSplitter는 `TO` 역할로 호출받을 뿐 vault 타입 모름. flex vault의 spend가 호출한 `to.call{value}` 또는 `transfer(to, ...)`를 그대로 받음.

### 4.2 번들러 — 기존 4개는 v1 전용 ❌

PermitBundler / DepositBundler / FlushBundler / PermitFlushBundler는 모두 `EphemeralMultisigSpend(vault).spend(sigs, proofs)`를 호출. flex의 `spend(to, sigs, proofs)` 와 시그니처 불일치.

**대응 옵션**:
- (A) Flex 전용 번들러 세트 신규 (FlexPermitBundler, FlexDepositBundler, ...)
- (B) 기존 번들러를 인터페이스 기반으로 일반화 — 호환성 유지하며 분기
- (C) flex 번들러는 본 세션에서 제외, 차기 세션으로 — **권장** (스코프 분리)

권장: 이번 세션은 **vault·factory·BundlerHelper 3개만** 구현. 번들러 나머지는 별도 세션.

---

## 5. 실행 순서

### Step 1 — spec 드래프트

```bash
# 새 파일 생성
touch spec/v2.md
```

내용 구조:
- §1 개요 (flex 정의)
- §2 불변식 (v1과의 공유/차이점 표)
- §3 인터페이스 (IFlexMultisigVault 그대로)
- §4 실행 경로 (spend 플로우)
- §5 가정
- §6 보안 경계
- §7 버전 정책

### Step 2 — vault 구현

```bash
# src/vaults/ephemeral/EphemeralMultisigSpend.sol 을 참조 복사
# → src/vaults/flex/FlexibleMultisigSpend.sol

# 차이점만 적용:
# - constructor에서 to 인자 제거
# - TO immutable 필드 제거
# - spend(address to, bytes[] sigs, bytes32[][] proofs) 시그니처
# - _digest는 to를 인자로 받아 structHash 계산
# - is IFlexMultisigVault 선언 (신규 코드이므로 OK)
```

### Step 3 — factory 구현

```bash
# src/vaults/ephemeral/MultisigFactory.sol 참조
# → src/vaults/flex/FlexFactory.sol

# 차이점:
# - computeInitCode(token, amount, expiresAt, signersRoot, threshold) — to 인자 없음
# - predictAddress는 그대로 재사용 가능 (가족 무관)
# - computeSignersRoot도 그대로 재사용 가능
# → 사실상 computeInitCode만 새로 작성. 다른 함수는 v1의 PureMultisigFactory를 import해서 써도 됨
```

### Step 4 — BundlerHelper 구현

```bash
# src/vaults/ephemeral/BundlerHelper.sol 참조
# → src/vaults/flex/FlexBundlerHelper.sol

# 차이점:
# - deployAndSpend(salt, initCode, to, sigs, proofs) — to 인자 추가
# - FlexibleMultisigSpend(vault).spend(to, sigs, proofs) 호출
```

### Step 5 — 테스트

```bash
mkdir test/core/flex/
# 파일 3개:
#   FlexibleMultisigSpend.t.sol
#   Integration.t.sol
#   StructuralCompatibility.t.sol

# v1의 test/core/*.t.sol을 참고해 미러 작성.
# 핵심 차이:
# - intent 생성 시 TO는 고정 값이 아니라 spend 시점에 넘김
# - _digest 계산 helper도 to를 인자로 받게 변경 (VaultHarness 확장 필요할 수 있음)
```

**주의**: `test/helpers/VaultHarness.sol`은 v1 전용 digest 헬퍼를 가지고 있음. flex용 헬퍼를 별도로 추가하거나 `VaultHarnessFlex.sol`로 분리.

### Step 6 — 검증

```bash
forge fmt
forge fmt --check
forge build --sizes
forge test 2>&1 | tail -10   # 기존 104 + 신규 flex tests 모두 passing
```

### Step 7 — 문서 마무리

- `CLAUDE.md §3` 디렉토리 구조에 `src/vaults/flex/` 실체 반영
- `CLAUDE.md §7` "다음 예정 작업"에서 flex 항목 제거 (= 완료)
- `README.md` 디렉토리 트리·family 목록 갱신
- `docs/scenarios/p2p-trading-platform.md` 업데이트 (Model 1·Model 2가 ephemeral·flex 중 어느 쪽을 쓰는지 명시)

### Step 8 — 커밋

```bash
git add -A
git commit -m "[flex] v0.1.0 — destination-runtime multisig vault family

주요 내용 기재..."
```

스타일: 현재 Stage 0 — 접두어 `[flex]` 또는 없어도 무방. 커밋 메시지에 본 문서 참조 + 주요 설계 결정 + 테스트 결과 기록.

---

## 6. 완료 기준 (Definition of Done)

- [ ] `src/vaults/flex/` 3 컨트랙트 존재 + `is IFlexMultisigVault` 선언
- [ ] `spec/v2.md` 작성
- [ ] `test/core/flex/` 최소 3 파일 + v1 수준 커버리지
- [ ] `forge test`가 기존 104 + 신규 flex tests 모두 passing
- [ ] `forge fmt --check` 통과
- [ ] CLAUDE.md / README.md 갱신
- [ ] P2P 시나리오 문서에서 Model 2 경로가 ephemeral인지 flex인지 명시 (flex가 더 자연스러움)

### 커밋 전 자가 점검 질문

- v1 파일 한 줄이라도 수정했는가? → **건드리면 안 됨**
- flex spend가 single-use인가? (selfdestruct 유지)
- digest에 `to`가 포함되는가?
- `TO()` getter가 없는가? (있으면 인터페이스 불일치)
- 기존 어댑터 3개와 E2E 테스트 하나라도 돌렸는가? (flex vault → Splitter 같은 경로)

---

## 7. 하지 말아야 할 것

- v1 (`src/vaults/ephemeral/`) 파일 **수정 금지**
- v1의 인터페이스(`IEphemeralMultisigVault`) 변경 금지
- `spec/v1.md` 수정 금지
- flex를 위해 core 불변식(S1-S6, I1-I6) 완화하려 시도 금지
- 거버넌스 장치(pre-commit 훅, FROZEN zone 등) 부활 금지
- 기존 7개 확장 수정 금지 (번들러는 호환 안 되지만 **수정 아닌 별도 flex 번들러 신규 작성**이 맞음)

---

## 8. 열린 질문 (세션 중 결정)

- `test/core/flex/` vs `test/flex/`? → 권장: `test/core/flex/` (flex도 "core multisig family"이므로)
- `FlexFactory.sol` 파일명 vs `MultisigFactory.sol` 중복 허용? → 각 가족 폴더 아래라 충돌 없음. 파일명 `FlexFactory.sol` 또는 `MultisigFactory.sol` 모두 가능 — 후자가 v1 미러로 깔끔
- VaultHarness 공유 vs 분기? → 공유 struct 확장 vs `VaultHarnessFlex` 별도. 초반엔 별도로 두고 공통부 추출은 나중 리팩터링

---

## 9. 예상 작업량

| 단계 | 예상 시간 |
|------|-----------|
| 사전 독해·브리핑 | 20분 |
| spec/v2.md | 30분 |
| 3 컨트랙트 구현 | 60분 |
| 테스트 3 파일 + harness 조정 | 90분 |
| 검증·문서 갱신 | 30분 |
| 커밋·정리 | 10분 |
| **총** | **~4시간** |

일일 세션 1회 분량.

---

## 10. 완료 후 다음 후보

- `src/vaults/flex/` 완성 → **flex 전용 번들러 세트** (FlexDeployBundler, FlexPermitBundler, FlexFlushBundler …)
- 또는 기존 번들러를 interface-based로 리팩터링해 ephemeral·flex 공용화
- P2P 시나리오 문서의 분쟁 환불 섹션 재작성 (flex는 같은 볼트로 환불 가능)
- `docs/scenarios/` 에 flex 전용 시나리오 추가 (예: DAO 재무, custody with arbiter)

---

## 11. 메모리 엔트리 (세션이 load할 것)

```
/Users/betweenbits/.claude/projects/-Users-betweenbits-Documents-puremultisig-v1-puremultisig/memory/
```

관련 엔트리:
- `user_profile.md` — 솔로 메인테이너, 한국어, 관찰 중심
- `feedback_design_brief_first.md` — 착수 전 설계 표 먼저
- `project_extension_inventory_snapshot.md` — (데이트 경과 시 재확인)

Stage 0로 전환 후 무효화된 엔트리(수동 정리 권장):
- `feedback_commit_split_zones.md` — `[core]/[repo]/[ext/]` 강제 규약 제거됨
- `feedback_extension_four_file_set.md` — 5파일 세트 → README 하나로 통합
- `project_viair_profile_split.md` — 단일 profile로 통합

이들은 **세션 시작 시 본 plan 문서를 우선**하고 memory와 충돌 시 본 문서를 신뢰.
