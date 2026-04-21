# PermitFlushBundler

PermitBundler와 FlushBundler를 **하나의 호출**로 합성한 번들러. `permit → transferFrom → deploy → spend → flush` 5단계를 한 트랜잭션에 원자적으로 실행.

> 네 번째 번들러. docs/scenarios/p2p-trading-platform.md의 Model 2 경로를 완성하는 컨트랙트.

## 해결하는 문제

- 기존 `PermitBundler`: permit + deploy + spend까지만. 어댑터 ERC20 경로에서 flush 단계 부재 → 어댑터에 자산이 쌓인 채 정지.
- 기존 `FlushBundler`: deploy + spend + flush. 사전 펀딩 전제, permit 미사용.

둘의 조합이 필요한 실무 케이스(예: P2P 거래 플랫폼에서 판매자 permit 입금 + 수수료 자동 분배)가 기존 번들러로는 구현 불가. 본 번들러가 그 gap을 채움.

## 플로우

```
[릴레이어 호출]
  permitDeployAndSpendThenFlush(permitArgs, salt, initCode, sigs, proofs, adapter)
    ├─ IERC20Permit.permit(owner, this, amount, deadline, v, r, s)
    ├─ predicted = CREATE2Address(this, salt, initCode)
    ├─ IERC20.transferFrom(owner, predicted, amount)
    ├─ create2(0, initCode, salt) → vault
    ├─ vault.spend(sigs, proofs)                — TO(=adapter)로 전송 + selfdestruct
    └─ IFlushable(adapter).flush()              — 분배 + 이벤트
```

전체 원자적. 어느 단계든 실패 → tx 전체 revert → permit nonce도 롤백 → 사용자 같은 서명 재시도 가능.

## 파라미터

```solidity
struct PermitArgs {
    address token;      // EIP-2612 permit 지원 ERC20
    address owner;      // 자금 소유자 = permit 서명자
    uint256 amount;     // 볼트 AMOUNT과 정확히 일치해야 함
    uint256 deadline;   // permit 만료 시각
    uint8 v; bytes32 r; bytes32 s;
}

function permitDeployAndSpendThenFlush(
    PermitArgs calldata p,
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address adapter
) external returns (address vault);
```

## 번들러 3종과의 비교

|                  | PermitBundler | FlushBundler | DepositBundler | **PermitFlushBundler** |
|------------------|---------------|--------------|----------------|-------------------------|
| 자금 유형        | ERC20         | 무관         | ETH            | ERC20                  |
| 입금 경로        | permit+tFrom  | 사전 펀딩    | msg.value      | permit+tFrom           |
| Adapter flush    | ❌            | ✅           | ❌             | **✅**                 |
| 사용자 tx        | 0회           | 0~1회        | 1회            | **0회**                |
| 대표 유즈케이스  | 단순 ERC20 전송 | path-c 에스크로 | ETH 이체     | **P2P 거래 (Model 2)** |

## 주의사항

- `p.amount`는 볼트의 `AMOUNT`와 정확히 일치해야 함 (오프체인 책임). 본 번들러는 initCode 파싱 안 함(B5 유지).
- `adapter`는 `function flush() external` 시그니처 필수 (IFlushable). 어댑터 3종(LoggingForwarder/Splitter/FixedSplitter) 모두 호환.
- CREATE2 deployer = PermitFlushBundler 주소. 다른 번들러와 **다른 예측 주소**를 갖는다. 오프체인 계산 시 `predictAddress(permitFlushBundler, salt, initCode)`.
- ETH 인텐트 비호환. ETH 쪽 조합은 향후 `DepositFlushBundler`(미래) 필요.

## P2P 거래 시나리오에서의 전형적 사용

docs/scenarios/p2p-trading-platform.md의 예시 수치:
- 판매자 B가 1010 USDC permit 서명
- 볼트 AMOUNT = 1010, TO = FixedSplitter(recipients=[A], amounts=[990], REMAINDER=Platform)
- 릴리스 시 본 번들러 호출 → A가 990 수령, Platform이 20 수령
- B의 tx 0회로 완결

## 관련 파일

```
extensions/bundlers/permit-flush-bundler/
├── PermitFlushBundler.sol                         ← 본 컨트랙트
├── README.md                                      ← 본 파일
└── STATUS.md                                      ← 감사 상태

test/extensions/bundlers/PermitFlushBundler.t.sol  ← 8 tests (3 adapter happy + 5 error)
spec/extensions/permit-flush-bundler-v1.md         ← 정식 스펙
docs/extensions/permit-flush-bundler-rationale.md  ← 설계 근거
docs/scenarios/p2p-trading-platform.md §8          ← 이 번들러가 존재해야 하는 이유 (business)
```
