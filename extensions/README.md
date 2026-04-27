# `extensions/` — PureMultisig 확장 영역

`src/`의 코어 primitives를 **수정하지 않고** 조합으로 기능을 확장하는 공간.
어댑터·번들러는 코어와 독립적으로 개발되며, 각 확장은 폴더 1개 단위로 자기완결적.

> 선행 문서:
> - [`../CLAUDE.md`](../CLAUDE.md) — 레포 개발 규칙 (§4 확장 추가 규칙)
> - [`../docs/extension-insights.md`](../docs/extension-insights.md) — 확장 철학·판단 트리

---

## 하위 구조

```
extensions/
├── common/                       vault-agnostic 재사용 자산
│   └── adapters/                 TO 위치 post-hook. 어느 가족 볼트도 수령자로 지정 가능.
│       ├── logging-forwarder/    이벤트 발행 + pass-through
│       ├── splitter/             비율 분배
│       └── fixed-splitter/       고정 금액 분배
│
└── models/                       사용 패턴별 조합 단위. 각 model은 자체 README로 목적을 기록.
    ├── ephemeral-escrow/         v1 + 사전 펀딩(transfer 또는 msg.value) → 릴리스 번들링
    │   └── bundlers/
    │       ├── flush-bundler/          ERC20/ETH pre-funded + adapter flush
    │       ├── chain-flush-bundler/    위 + multi-adapter flush chain
    │       └── deposit-bundler/        ETH msg.value 기반 원자 배포+spend
    ├── ephemeral-permit/         v1 + ERC20 permit 기반 pull 펀딩
    │   └── bundlers/
    │       ├── permit-bundler/         permit → transferFrom → deploy → spend
    │       ├── permit-flush-bundler/   위 + adapter flush 원자화
    │       └── permit-chain-flush-bundler/ permit + multi-adapter flush chain
    └── flex-custody/             v2 flex + runtime destination
        └── bundlers/
            ├── flex-flush-bundler/       ERC20 adapter flush까지 원자화
            └── flex-chain-flush-bundler/ multi-adapter flush chain
```

### 왜 이 구조인가

- **`common/`** = 볼트 타입 무관. 같은 어댑터가 ephemeral·flex 양쪽에서 쓰이므로 단일 위치.
- **`models/<name>/`** = **조합 의도**가 디렉토리 이름에 드러남. `ephemeral-escrow` 폴더를 열면 "이 조합은 왜 묶여 있는가"를 자체 README가 답함.
- 번들러가 특정 vault 가족 spend 시그니처에 바인딩되므로 model 단위 분화가 자연스러움.

## 확장 1개 = 폴더 1개 (변경 없음)

```
<adapter-or-bundler-dir>/
├── <Name>.sol
└── README.md   목적 · 사용법 · 파라미터 · 제한 · 테스트 실행 방법
```

## 비즈니스 시나리오와의 매핑

디렉토리는 기술 결합도를 드러내고, 비즈니스 시나리오(예: P2P 트레이딩의 Model 1/2/3)는
`docs/scenarios/`의 문서가 조합을 설명. 같은 `models/` 폴더가 여러 시나리오에 매핑될 수
있고, 반대로 한 시나리오가 여러 `models/`를 쓰기도 함.

## 컴파일·테스트

```bash
forge test           # 코어 + 모든 확장 테스트
forge build          # 빌드
```

단일 default 프로파일이므로 `FOUNDRY_PROFILE` 지정 불필요.

## 버전 정책

Stage 0 — 모든 확장 `v0.1.0 pre-release`. 외부 감사·배포 시점에 SemVer 규율 재도입
(`ext/<name>-v<major>.<minor>.<patch>` 태그 포맷).
