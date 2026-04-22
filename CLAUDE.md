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

## 2. 디렉토리 구조 (현재)

```
puremultisig/
├── src/                      멀티시그 가족 구현 (당분간 여기)
│   ├── EphemeralMultisigSpend.sol   v1 ephemeral
│   ├── MultisigFactory.sol
│   ├── BundlerHelper.sol
│   └── lib/                  가족 무관 유틸 (SigLib, MerkleProofLib, IERC20Minimal)
│
├── interfaces/               가족 공통 인터페이스
│   ├── IMultisigVaultCommon.sol
│   ├── IEphemeralMultisigVault.sol
│   └── IFlexMultisigVault.sol        (flex 구현 예정)
│
├── extensions/               조합 확장
│   ├── adapters/             TO 어댑터 (post-hook)
│   │   ├── logging-forwarder/
│   │   ├── splitter/
│   │   └── fixed-splitter/
│   └── bundlers/             pre-hook 오케스트레이터
│       ├── permit-bundler/
│       ├── deposit-bundler/
│       ├── flush-bundler/
│       └── permit-flush-bundler/
│
├── test/                     forge test (통합된 단일 트리)
├── script/DeployCore.s.sol   BundlerHelper 배포 스크립트
├── spec/v1.md                v1 ephemeral 스펙 (설명 문서)
├── spec/interfaces.md        가족 인터페이스 스펙
├── docs/
│   ├── extension-insights.md         확장 설계 철학
│   ├── handoff-notes.md              v1 설계 결정 근거
│   ├── multisig-discussion.md        초기 설계 논의
│   └── scenarios/                    비즈니스 시나리오 플레이북
└── foundry.toml              단일 default 프로파일
```

구조 재편이 필요하면 곧 진행 예정:
- `src/` → `families/ephemeral/`
- `src/lib/` → `utils/` (top-level)

---

## 3. 확장 추가 규칙

각 확장은 **폴더 1개 + 컨트랙트 + README.md** 최소 구성.

```
extensions/<category>/<name>/
├── <Name>.sol
└── README.md        목적, 사용법, 파라미터, 제한, 예시, 테스트 실행 방법 포함
```

과거에 사용했던 5파일 세트(README + STATUS + spec + rationale + contract)는 Stage 0에서 과잉. README 하나에 필요한 내용을 응축.

테스트는 `test/extensions/<category>/<Name>.t.sol` 한 파일. 확장이 커지면 분할.

### 확장 추가 체크리스트 (가볍게)

1. 볼트 내부를 수정하는가? → 가족(family) 개발 트랙 (`src/` or `families/`)
2. Post-hook(TO)인가? → `extensions/adapters/`
3. Pre-hook(번들러)인가? → `extensions/bundlers/`
4. 오프체인 서비스인가? → 본 레포 밖

세부 판단 트리는 `docs/extension-insights.md` §9.

---

## 4. 빌드·테스트

```bash
forge test           # 모든 테스트 실행
forge build          # 빌드만
forge fmt            # 포맷 적용
forge fmt --check    # 포맷 검증 (CI와 동일)
```

단일 프로파일이므로 `FOUNDRY_PROFILE` 환경변수 지정 불필요.

---

## 5. 커밋

접두어 강제 규약 제거. 자연스러운 메시지만 쓰면 됨. 과거 커밋 히스토리에는 `[core]` / `[ext/name]` / `[repo]` / `[docs]` 접두어가 있지만 지금부터는 선택.

- `git commit -m "..."` — 일반 커밋
- 여러 파일 변경이면 논리 단위로 분리 권장 (혼잡한 히스토리 방지)

---

## 6. 다음 예정 작업

- `src/` 구조 재편: `families/ephemeral/`로 이동 + `utils/` top-level 분리
- v2 flex 가족 구현 (`IFlexMultisigVault` 인터페이스는 이미 정의됨)
- `spec/v2.md` 드래프트

---

## 7. 언제 다시 규율을 조이는가

다음 중 하나 발생 시 엄격 거버넌스 재도입 검토:

- 외부 감사 착수 결정
- 테스트넷·메인넷 배포 계획 확정
- 외부 기여자 영입
- 레포 사용자·통합자 생김

그 전에는 본 문서의 "Stage 0" 모드를 유지.

---

## 8. 작업 모드 (글로벌 CLAUDE.md와의 관계)

유저의 글로벌 CLAUDE.md에 정의된 `/debate`, `/question`, `/execute`, `/report` 모드는 본 레포에서도 그대로 유효. 본 레포 전용 오버라이드 없음.

---

## 9. 빠른 참조

- 무엇을 만드는가 → `spec/v1.md`, `spec/interfaces.md`
- 왜 그렇게 결정했는가 → `docs/handoff-notes.md`
- 이 위에 뭘 얹을 수 있는가 → `docs/extension-insights.md`
- 실제 사용 사례 플레이북 → `docs/scenarios/`
- 빌드·테스트 → §4
