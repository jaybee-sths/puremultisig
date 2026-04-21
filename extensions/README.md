# `extensions/` — PureMultisig 확장 영역

본 디렉토리는 PureMultisig v1 코어(`src/`)를 **건드리지 않고** 조합으로 기능을 확장하는 공간이다.
코어는 frozen이며, 확장은 독립적으로 개발·버전 관리된다.

> 필독 선행 문서:
> - [`../CLAUDE.md`](../CLAUDE.md) — 레포 전체 개발 규칙 (§2 영역 모델, §4.3 확장 추가 체크리스트)
> - [`../docs/extension-insights.md`](../docs/extension-insights.md) — 확장 철학·경계선·판단 트리

---

## 하위 구조

```
extensions/
├── adapters/      🟢 TO 위치 (post-hook). 볼트가 전송한 뒤의 로직.
│                     예: Splitter, Timelock, LoggingForwarder, SwapAdapter
├── bundlers/      🟢 pre-hook. 배포+spend를 한 tx에 묶는 릴레이어 변형.
│                     예: DepositBundler, PermitBundler, BatchBundler
└── periphery/     🟢 레지스트리·오프체인 인터페이스·유틸.
```

확장 1개 = 폴더 1개 원칙. 예:

```
extensions/adapters/splitter/
├── Splitter.sol
├── README.md       # 목적·사용법·파라미터
└── STATUS.md       # 감사 상태, 배포 주소, 호환 core 버전
```

---

## 확장 추가 전 필수 체크

`CLAUDE.md §4.3`의 6단계를 전부 통과해야 한다. 요약:

1. 볼트 내부 수정 필요 없음 (있으면 거절)
2. S1–S6 / I1–I6 건드리지 않음
3. post-hook 또는 pre-hook 또는 오프체인 중 하나로 구현 가능
4. TO 어댑터라면 `extension-insights.md §2.2` 필수조건 통과 (immutable 파라미터, admin 없음)

통과하지 못하면 **별개 프로젝트**로 분리.

---

## 컴파일·테스트

```bash
FOUNDRY_PROFILE=ext forge test       # extensions만
FOUNDRY_PROFILE=all forge test       # core + extensions e2e
```

프로파일 상세는 `../foundry.toml` 참조.

---

## 버전 정책

각 확장은 독립 SemVer. 태그 포맷: `ext/<name>-v<major>.<minor>.<patch>`.

예: `ext/splitter-v0.1.0`, `ext/permit-bundler-v0.2.3`.

core 버전과 커플링하지 않으며, 호환되는 core 버전은 각 확장의 `STATUS.md`에 명시.

---

## 현재 상태

아직 확장이 하나도 없음. 파일럿 후보:

- **`adapters/logging-forwarder/`** — 이벤트 부재 해소, 리스크 최소 (← 다음 작업 권장)
- **`bundlers/permit-bundler/`** — ERC20 UX 개선
- **`adapters/splitter/`** — 분배 이체 패턴
