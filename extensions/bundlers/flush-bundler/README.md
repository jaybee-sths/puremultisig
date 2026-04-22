# FlushBundler

어댑터 ERC20 2단계 문제(spend → flush 분리)를 한 tx로 원자화. 사전 펀딩된 볼트가 전제.

## 플로우

```
1. create2 → vault   (initCode가 만든 CREATE2 주소로)
2. vault.spend(sigs, proofs)   # 어댑터로 ERC20 전송 (훅 없음)
3. IFlushable(adapter).flush()  # 실제 분배 + 이벤트
```

Strict: flush 실패 시 전체 tx revert. 부분 성공 상태 금지.

## 인터페이스

```solidity
interface IFlushable { function flush() external; }

error DeployFailed();

function deployAndSpendThenFlush(
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address adapter
) external returns (address vault);
```

## 사용 시나리오

- **Path c + ERC20 어댑터** (주요 타깃): 사용자가 예측 주소로 ERC20 직접 transfer → 본 번들러 호출.
- **ETH 어댑터 + 잔여 ETH**: 초과 입금·selfdestruct 잔여분 수거.
- **체이닝**: FixedSplitter의 REMAINDER가 Splitter인 경우, `adapter` 파라미터로 체인 말단 지정.

permit 기반 입금과 flush를 한 tx에 묶으려면 `../permit-flush-bundler/` 사용.

## 핵심 설계 결정

- **범용 `IFlushable`**: 어댑터 타입에 결합하지 않음. 어댑터 3종 모두 `flush()` 시그니처 공통 → 자동 호환. 미래 어댑터 추가 시에도 별도 번들러 불필요.
- **엄격 모드 (all-or-nothing)**: flush revert → 전체 revert. partial 분배로 자산 락 리스크 차단.
- **사전 펀딩 전제**: 자금 공급은 별개 번들러(`DepositBundler` / `PermitBundler`) 책임 — 단일 책임 원칙.
- **`adapter` 파라미터 명시**: 볼트의 TO를 파싱하지 않음 (B5 유지). 체이닝 케이스 유연성.

## 불변식

B1~B5 + B6 strict flush.

## 제한

- `adapter`가 `flush() external` 노출 필수.
- 자금 공급 기능 없음 — path c 또는 다른 번들러와 조합.
- ETH 어댑터에서 잔여 0 시 flush가 NoBalance revert — 잔여 유무 확실할 때만 사용.

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
- 테스트: `test/extensions/bundlers/FlushBundler.t.sol` — 5개 (3 adapter × happy + error 2)

## 관련

- `../permit-flush-bundler/` — permit + flush 통합 (P2P Model 2)
- 모든 어댑터 (`../adapters/*`) 호환
