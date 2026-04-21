# PureMultisig — 개발 가이드

> 본 문서는 **이 레포에서 코드를 추가·수정할 때 따라야 할 구조와 규칙**을 정의한다.
> 스펙(`spec/v1.md`) = 코어가 무엇인가, handoff-notes = 왜 그렇게 결정했는가, **CLAUDE.md = 어떻게 개발을 끌고 가는가**.

---

## 1. 프로젝트 한 줄 요약

단일-용도 m-of-n 이체 볼트(`src/`)는 **frozen**이다. 확장은 전부 **외부 조합**(`extensions/`)으로 해결한다. 자세한 철학은 `docs/extension-insights.md` 참조.

---

## 2. 두 영역 모델

이 레포는 성질이 다른 두 영역으로 나뉜다. 모든 작업은 먼저 **어느 영역인지 결정**하고 시작한다.

| 영역 | 디렉토리 | 변경 가능성 | 셀프 게이트 |
|------|----------|-------------|-------------|
| 🔒 **FROZEN** | `src/`, `interfaces/`, `spec/v1.md`, `spec/interfaces.md`, `test/core/Invariants.t.sol`, `test/core/StructuralCompatibility.t.sol`, `foundry.toml`의 core 결정요소 | CVE 또는 EVM 사양 변경 대응 시에만 | §8 FROZEN 변경 체크리스트 전부 통과 + 별도 커밋 |
| 🟢 **MUTABLE** | `extensions/`, `families/`, `test/extensions/`, `test/families/`, `spec/extensions/`, `docs/extensions/`, `script/extensions/` | 일반 개발 | 일반 커밋 |
| 🔧 **SHARED** | `test/helpers/`, `docs/` (루트 문서·scenarios), `script/DeployCore.s.sol` | 변경은 자유지만 영향 범위 확인 | 일반 커밋 |

**판단 기준**: S1–S6 또는 I1–I6 불변식을 건드리면 FROZEN. 안 건드리면 MUTABLE.

**솔로 메인테이너 원칙**: 검토자가 없다는 것은 곧 **FROZEN과 MUTABLE을 섞지 않는 규율**이 유일한 방어선이라는 뜻. "김에 한 줄만" 같은 드리프트가 누적되면 frozen의 의미가 사라진다.

---

## 3. 디렉토리 구조

> 🧭 아래 구조는 **타겟 구조**다. 현재 일부만 실제 존재 — §10 현재 상태 표 참조.

```
puremultisig/
├── src/                          🔒 FROZEN (v1 ephemeral 가족 구현)
│   ├── EphemeralMultisigSpend.sol
│   ├── MultisigFactory.sol
│   ├── BundlerHelper.sol
│   └── lib/
│       ├── IERC20Minimal.sol
│       ├── MerkleProofLib.sol
│       └── SigLib.sol
│
├── interfaces/                   🔒 FROZEN (가족 공통 인터페이스)
│   ├── IMultisigVaultCommon.sol
│   ├── IEphemeralMultisigVault.sol  ← v1 사후 매칭 (구조적 타이핑)
│   └── IFlexMultisigVault.sol        ← v2 flex (구현 예정)
│
├── families/                     🟢 멀티시그 가족 구현 (v2+)
│   └── flex/                     ← 예정
│       └── FlexibleMultisigSpend.sol
│
├── extensions/                   🟢 활발히 개발
│   ├── adapters/                 # TO = 컨트랙트 (post-hook)
│   │   └── <name>/
│   │       ├── <Name>.sol
│   │       ├── README.md
│   │       └── STATUS.md
│   ├── bundlers/                 # deploy+spend 변형 (pre-hook)
│   │   └── <name>/
│   └── periphery/                # 레지스트리, 오프체인 유틸
│
├── test/
│   ├── core/                     🔒 FROZEN 테스트
│   │   ├── EphemeralMultisigSpend.t.sol
│   │   ├── Integration.t.sol
│   │   └── Invariants.t.sol      # I1~I6 바이트코드 스캔
│   ├── extensions/
│   │   ├── adapters/
│   │   └── bundlers/
│   └── helpers/                  # VaultHarness, MerkleHelper, ERC20Mock
│
├── spec/
│   ├── v1.md                     🔒 FROZEN
│   └── extensions/               # 확장별 개별 스펙(독립 버전)
│
├── docs/
│   ├── handoff-notes.md
│   ├── multisig-discussion.md
│   ├── extension-insights.md     # 확장 철학·경계선
│   └── extensions/               # 각 확장의 why 문서
│
├── script/
│   ├── DeployCore.s.sol          # BundlerHelper 배포
│   └── extensions/
│
├── foundry.toml                  # profile로 영역 분리
├── CODEOWNERS
├── CLAUDE.md                     # ← 본 문서
└── .github/workflows/
    ├── ci-core.yml               # 재현빌드 + 바이트코드 스캔
    └── ci-extensions.yml         # 일반 테스트
```

---

## 4. 영역별 규칙

### 4.1 🔒 FROZEN 영역 (`src/`)

- **함부로 수정 금지**. 기능 추가 욕구가 들면 **기본적으로 `extensions/`로 리디렉션**한다.
- 수정이 정당한 경우:
  - Solidity/EVM 결함에 대한 CVE-grade 패치
  - EVM upgrade 대응(예: Cancun 이후 스펙 변화)
  - 검증된 버그 수정(실제 공격 시나리오 동반)
- 수정 시 반드시 (솔로여도 건너뛰지 말 것 — §8 체크리스트 참조):
  1. `spec/v1.md` 해당 섹션 동시 업데이트 (또는 spec 패치 노트)
  2. 버전 bump: `core-v1.0.1` (patch), `core-v2.0.0` (breaking = 별개 v2 family 고려)
  3. 재현빌드 해시 기록 갱신
  4. `test/core/Invariants.t.sol` 모두 통과
  5. 변경 커밋은 다른 변경과 분리 (git blame 추적성 보존)

### 4.2 🟢 MUTABLE 영역 (`extensions/`)

- 일반 개발 플로우. 자유롭게 기여.
- **확장 1개 = 폴더 1개** 원칙:
  ```
  extensions/adapters/splitter/
  ├── Splitter.sol
  ├── README.md       # 목적·사용법·파라미터
  ├── STATUS.md       # 감사 상태, 배포 주소, 제약
  └── ...
  ```
- 확장이 다른 확장에 의존하지 않도록. 의존이 필요하면 `extensions/periphery/`로 추출.
- 확장은 **independent SemVer**: `ext/splitter-v0.1.0`.

### 4.3 확장 추가 전 체크리스트

`docs/extension-insights.md` §9 판단 트리를 반드시 먼저 확인. 요약:

1. **볼트 내부를 수정해야 하는가?** → Yes면 거절 (v2 family 후보)
2. **S1–S6 / I1–I6을 건드리는가?** → Yes면 거절 (§6.1 거절 사례 참조)
3. **post-hook으로 되는가?** → Yes면 `extensions/adapters/`
4. **pre-hook으로 되는가?** → Yes면 `extensions/bundlers/`
5. **온체인 권한 추가 없이 되는가?** → Yes면 오프체인/periphery
6. **위 모두 No면** → 본 레포가 아니라 별개 프로젝트

---

## 5. Foundry 프로파일

`foundry.toml`에 세 프로파일이 있다 (또는 있어야 한다 — §10 참조):

| 프로파일 | 범위 | 용도 |
|----------|------|------|
| `default` | `src/` + `test/core/` | 🔒 core 개발·재현빌드 |
| `ext` | `extensions/` + `test/extensions/` | 🟢 확장 단독 개발 |
| `all` | 전체 | e2e 통합 테스트 |

명령:
```bash
forge test                           # core만 (default 프로파일)
FOUNDRY_PROFILE=ext forge test       # extensions만
FOUNDRY_PROFILE=all forge test       # 전체 e2e
forge build                          # core 재현빌드 검증용
```

> Foundry는 `--profile` CLI 플래그를 지원하지 않는다. 프로파일 전환은 **`FOUNDRY_PROFILE` 환경변수**로만 가능.

**중요**: `default` 프로파일의 `solc`, `optimizer_runs`, `via_ir`, `bytecode_hash`, `evm_version`은 **절대 변경하지 않는다**. I4(재현빌드) 보장.

---

## 6. CI 이원화

| 워크플로 | 트리거 | 검사 |
|----------|--------|------|
| `ci-core.yml` | `src/**`, `spec/v1.md`, `foundry.toml` 변경 | `forge test` / `forge build` 재현빌드 / 바이트코드 해시 대조 / `forge fmt --check src/` |
| `ci-extensions.yml` | `extensions/**`, `test/extensions/**` 변경 | `forge test --profile ext` / `forge test --profile all` (e2e) |

core 재현빌드 job은 **extensions 변경 때 돌지 않는다** → core가 안 바뀌었다면 해시가 영원히 동일하다는 것이 CI 수준에서 증명됨.

---

## 7. 버전 관리

- **core**: `core-v1.x.y` (README의 SemVer 정책 그대로)
  - major 증가 = spec 재작성 = 실질 새 프로젝트. `v2/` 서브폴더 또는 별개 repo 검토
  - minor = 쓸 일 없음 (frozen)
  - patch = CVE-grade 수정만
- **각 확장**: `ext/<name>-v<SemVer>` 독립 관리
  - 예: `ext/splitter-v0.1.0`, `ext/permit-bundler-v0.2.3`
- core 버전과 확장 버전은 **커플링하지 않는다**. 확장은 자신이 호환되는 core 버전을 `STATUS.md`에 명시.

---

## 8. 솔로 메인테이너 규율

검토자가 없기 때문에 **자기 규율이 유일한 방어선**이다. 멀티유저용 CODEOWNERS는 쓰지 않지만, 아래 규칙들을 도구·습관으로 대체한다.

### 8.1 커밋 분리 규칙 (가장 중요)

- 한 커밋에 FROZEN과 MUTABLE을 **절대 섞지 않는다**. 섞였으면 `git reset` 후 커밋 쪼개기.
- FROZEN 변경은 커밋 메시지 접두어 `[core]` 강제. 예: `[core] patch: EIP-2 low-s threshold 수정`.
- MUTABLE 변경은 `[ext/<name>]` 접두어. 예: `[ext/splitter] fix rounding`.
- 두 접두어가 한 커밋에 있을 수 없음 → 한 눈에 구분.

### 8.2 FROZEN 변경 체크리스트 (매번 수작업 통과)

`src/`나 `spec/v1.md`나 `foundry.toml`의 결정 요소를 건드리기 전에 **전부 ✓** 할 것:

- [ ] 정말 core 수정이 필요한가? `extensions/`로 해결 불가한가? (§4.3 체크리스트 재실행)
- [ ] `spec/v1.md` 해당 조항을 같은 커밋에서 동시 업데이트했는가?
- [ ] `test/core/Invariants.t.sol` 전부 통과하는가?
- [ ] `forge test` 전체 통과하는가?
- [ ] 재현빌드 해시가 예상대로 바뀌었는가? (이전 해시는 git log에 남기)
- [ ] 버전 태그를 bump했는가? (`core-v1.0.x`)
- [ ] `CLAUDE.md §10` 현재 상태 표를 갱신했는가?

### 8.3 자동화로 대체

솔로라도 **기계적 방어선**은 둘 수 있다. 도입 우선순위:

1. **Git pre-commit 훅** (✅ 구현됨 — `.githooks/pre-commit`): FROZEN 경로 스테이지 감지 시 §8.2 체크리스트 출력 + y/N 프롬프트. 최초 1회 활성화:
   ```bash
   git config core.hooksPath .githooks
   ```
   자동 스크립트·rebase 등 non-interactive 환경에서 우회:
   ```bash
   PUREMULTISIG_FROZEN_ACK=1 git commit ...
   ```
2. **CI `ci-core.yml`**: 재현빌드 해시 대조가 자동 실패 조건 — 실수로 `src/` 만져도 빌드가 잡아냄.
3. **PR 템플릿 (self-PR)**: 솔로여도 PR을 거쳐 머지하면 위 체크리스트를 템플릿으로 강제 가능.
4. **태그 보호**: `core-v*` 태그는 signed tag로. 실수 리라이트 방지.

### 8.4 미래 확장 가능성 남기기

협업자가 생기면 `CODEOWNERS`를 추가하기만 하면 되도록 경로 규칙은 지금도 CODEOWNERS 포맷에 맞춰 문서화해둔다 — §8.5 참조.

### 8.5 미래 CODEOWNERS 경로 스키마 (참고용)

```
/src/                           # FROZEN
/spec/v1.md                     # FROZEN
/test/core/Invariants.t.sol     # FROZEN
/foundry.toml                   # FROZEN
/.github/workflows/ci-core.yml  # FROZEN

/extensions/                    # MUTABLE
/test/extensions/               # MUTABLE

/test/helpers/                  # SHARED
/docs/                          # SHARED
```

협업자 합류 시 위 경로에 핸들만 붙이면 됨.

---

## 9. 언제 별도 레포로 분리할 것인가

솔로 운영 전제에서는 **분리를 최대한 늦춘다** (레포 수 증가 = 혼자 부담 증가). 그럼에도 아래 중 **2개 이상** 충족 시 분리를 검토:

- 확장이 자체 오프체인 서비스를 동반 (백엔드·인덱서·UI)
- 감사 주기가 core와 현저히 달라 배포 파이프라인이 꼬임
- 협업자가 합류하면서 권한 분리가 필요 (= 이때가 사실상 분리 타이밍)
- 라이선스 차이 (현재 0BSD)
- `extensions/<name>/` 단독 크기가 `src/` 전체의 5배 초과해서 탐색을 방해

그 전까지는 본 레포 안에서 해결한다. 레포 분리는 **되돌리기 어려운 결정**이므로 보수적으로.

---

## 10. 현재 상태 (2026-04-21 기준)

| 항목 | 목표 | 현재 |
|------|------|------|
| `src/` core 3종 | 🔒 frozen | ✅ 존재, 23 tests 통과 |
| `test/core/` | 🔒 frozen 테스트 | ✅ 이전 완료 (`EphemeralMultisigSpend.t.sol` / `Integration.t.sol` / `Invariants.t.sol`) |
| `extensions/` | 🟢 개발 시작 | ✅ 디렉토리 + README 생성 (`adapters/`, `bundlers/`, `periphery/` 서브디렉) |
| `spec/extensions/` | 확장별 spec | ✅ `logging-forwarder-v1.md` 첫 스펙 생성 |
| `docs/extensions/` | 확장 why 문서 | ✅ `logging-forwarder-rationale.md` 첫 rationale 생성 |
| `foundry.toml` profile 분리 | `default` / `ext` / `all` | ✅ 3종 프로파일 + `ci` 존재 |
| CI 이원화 | `ci-core.yml` + `ci-extensions.yml` | ✅ 분리 완료, `ci.yml` 제거 |
| Git pre-commit 훅 | FROZEN 변경 감지 프롬프트 | ✅ `.githooks/pre-commit` 구현, 활성화는 `git config core.hooksPath .githooks` |
| PR 템플릿 (self-PR) | §8.2 체크리스트 자동 첨부 | ❌ 미존재 (향후 PR 워크플로 도입 시) |
| 확장 파일럿 (LoggingForwarder) | 첫 확장 1개 | ✅ v0.1.0 완료 (12 ext tests, 2 e2e tests). `extensions/adapters/logging-forwarder/` |
| 두 번째 어댑터 (Splitter) | 배열·dust 등 복잡도 확장 검증 | ✅ v0.1.0 완료 (17 tests). `extensions/adapters/splitter/` |
| 세 번째 어댑터 (FixedSplitter) | 절대값 분배 (Splitter의 자매) | ✅ v0.1.0 완료 (21 tests). `extensions/adapters/fixed-splitter/` |
| 첫 번들러 (PermitBundler) | ERC20 approve UX 제거, pre-hook 레이아웃 첫 확립 | ✅ v0.1.0 완료 (8 tests). `extensions/bundlers/permit-bundler/` + `test/helpers/ERC20PermitMock.sol` |
| 두 번째 번들러 (DepositBundler) | ETH 선입금 UX 제거, PermitBundler의 ETH 쌍 | ✅ v0.1.0 완료 (6 tests). `extensions/bundlers/deposit-bundler/` |
| 세 번째 번들러 (FlushBundler) | 어댑터 3종 ERC20 2단계 문제 원자화 (IFlushable 범용 호환) | ✅ v0.1.0 완료 (5 tests). `extensions/bundlers/flush-bundler/` |
| 네 번째 번들러 (PermitFlushBundler) | permit + 입금 + 릴리스 + flush 5단계 원자화. P2P 시나리오 Model 2 전용 | ✅ v0.1.0 완료 (8 tests). `extensions/bundlers/permit-flush-bundler/` |
| 가족 인터페이스 추출 (interfaces/) | 공통 getter + 가족별 spend 시그니처. v1 재현빌드 해시 완전 보존 확인 | ✅ `interfaces/` + `spec/interfaces.md` + 4 tests. 해시 `673b4bb2...` 불변 |
| v2 flex 가족 구현 (families/flex/) | Bitcoin P2SH 스타일 flex-destination 볼트 | ❌ 미착수 (인터페이스만 스펙 고정) |
| `DeployCore.s.sol` 리네임 | BundlerHelper 배포 스크립트 명확화 | ✅ 완료 (컨트랙트명도 `DeployCore`로) |

### 다음 실행 순서 (권장)

1. `test/` → `test/core/` 이동 (`helpers`, `extensions/` 분리 준비)
2. `extensions/` 디렉토리 생성 + 빈 `README.md`
3. `foundry.toml`에 `[profile.ext]`, `[profile.all]` 추가
4. `.github/workflows/ci.yml` → `ci-core.yml` + `ci-extensions.yml` 분리
5. Git pre-commit 훅 추가 (FROZEN 변경 감지 프롬프트)
6. `script/Deploy.s.sol` → `script/DeployCore.s.sol` 리네임
7. 첫 확장 파일럿: `extensions/adapters/logging-forwarder/` — 이벤트 부재 해소, 리스크 최소
8. 파일럿 경험으로 구조 조정 후 2번째 확장(PermitBundler 추천)

---

## 11. 작업 모드와의 관계

사용자의 글로벌 CLAUDE.md에 정의된 모드(`/debate`, `/question`, `/execute`, `/report`)와 본 레포 규칙의 조합:

- `/execute`로 `src/` 수정 요청 받으면 → 반드시 "FROZEN 영역 확인. 정말 코어를 건드려야 합니까?"부터 묻기
- `/execute`로 `extensions/` 추가 요청 → §4.3 체크리스트 먼저 돌리고 시작
- `/debate`로 새 기능 제안 → `docs/extension-insights.md` §9 판단 트리로 먼저 분류
- `/report`로 현황 정리 → §10 현재 상태 표를 기준점으로 사용

---

## 12. 빠른 참조

- 무엇을 만드는가 → `spec/v1.md` (v1 ephemeral, frozen)
- 가족 간 공통 계약 → `spec/interfaces.md` (interfaces 가족, frozen)
- 왜 그렇게 결정했는가 → `docs/handoff-notes.md`
- 이 위에 뭘 더 얹을 수 있는가 → `docs/extension-insights.md`
- 구체 사용 사례·플레이북 → `docs/scenarios/`
- 어떻게 개발할 것인가 → **본 문서 (CLAUDE.md)**
- 빌드·테스트 → `README.md`의 "Build and test" 섹션
