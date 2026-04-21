# FlushBundler

어댑터 3종(LoggingForwarder / Splitter / FixedSplitter)의 **ERC20 2단계 문제**를 원자화하는 번들러. `deploy + spend + adapter.flush()`를 한 트랜잭션에 실행.

## 해결하는 문제

ERC20 인텐트에서:
- 볼트는 `IERC20.transfer`로 어댑터에 송금 — 표준 ERC20은 수신자에게 훅이 없음
- 어댑터에 자산이 쌓인 채 정지 → 누군가 `flush()`를 별도 호출해야 분배·이벤트

이 두 단계가 분리되면:
- 중간 상태(어댑터가 자산 보유)가 외부에 관찰됨
- 누가 flush를 호출할지 off-chain 조율 필요
- 악의적 관찰자가 임의 타이밍에 flush 실행 가능

FlushBundler는 같은 tx에서 flush까지 호출하여 **관찰 가능 윈도우 = 0**.

## 플로우

```
caller:
  FlushBundler.deployAndSpendThenFlush(salt, initCode, sigs, proofs, adapter)
    ├─ CREATE2 deploy vault
    ├─ vault.spend(sigs, proofs)      → 어댑터로 ERC20 전송 + selfdestruct
    └─ IFlushable(adapter).flush()    → 분배 + 이벤트
```

## 보편 호환성 (`IFlushable`)

본 번들러는 어댑터 타입을 모른다. `function flush() external` 시그니처만 요구 — 현재 3개 어댑터 모두 동일 시그니처 노출. **향후 어댑터 추가 시 자동 호환**.

## 사전-펀딩 전제 (path c)

본 번들러는 **볼트가 이미 자금을 받은 상태**를 가정:
- ERC20: 사용자가 예측 주소로 직접 `transfer`
- ETH: 사용자가 예측 주소로 `send`

자금 자체를 공급하는 번들러는 별개:
- ETH → `DepositBundler`
- ERC20 permit → `PermitBundler`
- permit + flush 원자화 → 향후 `PermitFlushBundler` 작업

## 엄격 모드 (all-or-nothing)

`flush()`가 revert하면 **전체 tx 롤백** (spend까지 취소). "spend는 성공 + flush는 실패" 중간 상태를 금지 — 자산이 어댑터에 락되는 것을 원천 차단.

관대 모드(flush 실패 swallow)를 원한다면 `BundlerHelper` + 별도 flush tx 조합을 쓴다.

## `adapter` 파라미터

보통 `adapter == intent의 TO`. 다만 체이닝 시나리오에서는 다를 수 있음:
- `FixedSplitter`의 `REMAINDER_RECIPIENT`가 다른 `Splitter` 인스턴스 → 그 `Splitter`를 flush 대상으로
- 이 경우 오프체인에서 명시적 선택

## 관련 파일

```
extensions/bundlers/flush-bundler/
├── FlushBundler.sol                         ← 본 컨트랙트
├── README.md                                ← 본 파일
└── STATUS.md                                ← 감사 상태

test/extensions/bundlers/FlushBundler.t.sol  ← 5 tests (3 adapter × 1 + error × 2)
spec/extensions/flush-bundler-v1.md          ← 정식 스펙
docs/extensions/flush-bundler-rationale.md   ← 설계 근거
```
