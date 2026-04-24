# PureMultisig — 개발 가이드

> 한 줄 요약: 단일-용도 m-of-n 이체 볼트(가족 여러 개) + 조합으로 기능을 확장하는 어댑터·번들러 모음.
>
> 설계 철학·배경은 `docs/extension-insights.md`, `docs/handoff-notes.md`, `docs/scenarios/` 참조.
> 본 문서는 **개발 실행 가이드**.

---

## 1. 현재 상태

**Stage 0 — 탐색기 (2026-04-22 기준)**
- 감사 0건, 배포 0건 (testnet·mainnet 모두)
- 모든 버전 `v0.1.0 pre-release`
- API·구조·네이밍 모두 유동적
- 감사 또는 배포 준비 시점 도래 전까지 과잉 규율을 의도적으로 적용하지 않음

이 단계에서 실용적 결정 공간을 좁히는 것은 조기 최적화.

---

## 2. 용어

| 용어 | 정의 |
|------|------|
| **vault** | m-of-n 서명 인증 기반 단일-용도 이체 컨트랙트. 자금을 custody + 서명 수집 후 이체 수행. |
| **multisig** | m-of-n 보안 스킴. 이 레포에서는 모든 vault가 multisig, 모든 multisig는 vault로 구현됨 — **동일 객체의 두 레이어 표현**. |
| **family** | 같은 `IMultisigVaultCommon` 인터페이스를 공유하나 설계 디테일이 다른 vault들의 묶음. 현재: `ephemeral`, `flex`. |
| **adapter** | vault의 `TO` 자리에 앉아 수령 자산을 가공(log, split, route)하는 post-hook 컨트랙트. |
| **bundler** | vault deploy + spend (+선택적 flush)를 한 tx에 묶는 pre-hook 컨트랙트. |

## 3. 디렉토리 구조

```
puremultisig/
├── src/                      기반 primitives
│   ├── vaults/               멀티시그 vault 구현들
│   │   ├── ephemeral/        v1 (destination immutable at construction)
│   │   │   ├── EphemeralMultisigSpend.sol
│   │   │   ├── MultisigFactory.sol
│   │   │   └── BundlerHelper.sol
│   │   └── flex/             v2 (destination runtime, signed into digest)
│   │       ├── FlexibleMultisigSpend.sol
│   │       ├── FlexFactory.sol
│   │       └── FlexBundlerHelper.sol
│   ├── utils/                가족 무관 유틸
│   │   ├── SigLib.sol
│   │   ├── MerkleProofLib.sol
│   │   └── IERC20Minimal.sol
│   └── interfaces/           가족 공통 ABI
│       ├── IMultisigVaultCommon.sol
│       ├── IEphemeralMultisigVault.sol
│       └── IFlexMultisigVault.sol
│
├── extensions/               조합 계층 (primitives 위)
│   ├── common/               vault-agnostic 재사용 자산
│   │   └── adapters/         TO 어댑터 (어느 가족 볼트도 호환)
│   │       ├── logging-forwarder/
│   │       ├── splitter/
│   │       └── fixed-splitter/
│   └── models/               사용 패턴 조합 (각자 README 보유)
│       ├── ephemeral-escrow/     v1 + 사전 펀딩
│       │   └── bundlers/
│       │       ├── flush-bundler/
│       │       └── deposit-bundler/
│       ├── ephemeral-permit/     v1 + EIP-2612 permit
│       │   └── bundlers/
│       │       ├── permit-bundler/
│       │       └── permit-flush-bundler/
│       └── flex-custody/         v2 flex + runtime destination
│           └── bundlers/
│               └── flex-flush-bundler/
│
├── test/
├── script/DeployCore.s.sol
├── spec/v1.md                v1 ephemeral 스펙
├── spec/v2.md                v2 flex 스펙
├── spec/interfaces.md        가족 공통 계약
├── docs/
│   ├── extension-insights.md         확장 설계 철학
│   ├── handoff-notes.md              v1 설계 결정 근거
│   ├── multisig-discussion.md        초기 설계 논의
│   └── scenarios/                    비즈니스 시나리오 플레이북
└── foundry.toml              단일 default 프로파일 (src = "src")
```

두 가족 공존: `ephemeral`(v1)은 배포 시점에 `to` 확정, `flex`(v2)는 spend 시점에 `to` 확정 — 어느 쪽이든 서명 digest가 `to`를 바인딩해 S4를 준수.

---

## 4. 확장 추가 규칙

각 확장은 **폴더 1개 + 컨트랙트 + README.md** 최소 구성.

```
extensions/common/adapters/<name>/            # vault-agnostic 어댑터
extensions/models/<model>/bundlers/<name>/    # model 단위 번들러
```

각 확장 폴더 안:

```
<Name>.sol
README.md        목적, 사용법, 파라미터, 제한, 예시, 테스트 실행 방법 포함
```

과거에 사용했던 5파일 세트(README + STATUS + spec + rationale + contract)는 Stage 0에서 과잉. README 하나에 필요한 내용을 응축.

테스트는 `test/extensions/<category>/<Name>.t.sol` 한 파일. 확장이 커지면 분할.

### 확장 추가 체크리스트 (가볍게)

1. 볼트 내부를 수정하는가? → 가족(family) 개발 트랙 (`src/` or `families/`)
2. Post-hook(TO)인가? → `extensions/common/adapters/` (vault-agnostic)
3. Pre-hook(번들러)인가? → `extensions/models/<model>/bundlers/` (vault 가족·패턴별 분화)
4. 오프체인 서비스인가? → 본 레포 밖

세부 판단 트리는 `docs/extension-insights.md` §9.

---

## 5. 빌드·테스트

최초 clone 직후 1회:

```bash
forge soldeer install   # dependencies/ 재생성 (git 제외됨, soldeer.lock 기반)
```

이후 일반 사이클:

```bash
forge test           # 모든 테스트 실행
forge build          # 빌드만
forge fmt            # 포맷 적용
forge fmt --check    # 포맷 검증 (CI와 동일)
```

단일 프로파일이므로 `FOUNDRY_PROFILE` 환경변수 지정 불필요.
의존성은 soldeer로 관리 (`foundry.toml [dependencies]` + `soldeer.lock`). `dependencies/` 는 git 제외.

---

## 6. 커밋

접두어 강제 규약 제거. 자연스러운 메시지만 쓰면 됨. 과거 커밋 히스토리에는 `[core]` / `[ext/name]` / `[repo]` / `[docs]` 접두어가 있지만 지금부터는 선택.

- `git commit -m "..."` — 일반 커밋
- 여러 파일 변경이면 논리 단위로 분리 권장 (혼잡한 히스토리 방지)

---

## 7. 다음 예정 작업

- L2 배포 준비 조사 (Base / Arbitrum / Optimism) — p2p 시나리오 가스 경제성 확보
- 4337 Paymaster 통합 — B/A가 ETH 없이 거래 성사 가능하도록
- `docs/scenarios/` 에 flex 전용 추가 시나리오 (DAO 재무, heir vault 등)
- 번들러 interface-based 리팩터링 재검토 — flex-permit 조합은 의도적으로 제외 (p2p scenario §10.6)

---

## 8. 언제 다시 규율을 조이는가

다음 중 하나 발생 시 엄격 거버넌스 재도입 검토:

- 외부 감사 착수 결정
- 테스트넷·메인넷 배포 계획 확정
- 외부 기여자 영입
- 레포 사용자·통합자 생김

그 전에는 본 문서의 "Stage 0" 모드를 유지.

---

## 9. 작업 모드 (글로벌 CLAUDE.md와의 관계)

유저의 글로벌 CLAUDE.md에 정의된 `/debate`, `/question`, `/execute`, `/report` 모드는 본 레포에서도 그대로 유효. 본 레포 전용 오버라이드 없음.

---

## 10. 빠른 참조

- 무엇을 만드는가 → `spec/v1.md` (ephemeral), `spec/v2.md` (flex), `spec/interfaces.md` (가족 공통)
- 왜 그렇게 결정했는가 → `docs/handoff-notes.md`
- 이 위에 뭘 얹을 수 있는가 → `docs/extension-insights.md`
- 실제 사용 사례 플레이북 → `docs/scenarios/`
- 빌드·테스트 → §4
