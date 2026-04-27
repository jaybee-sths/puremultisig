# PermitFlushBundler

PermitBundler + FlushBundler의 직접 합성. `permit → transferFrom → deploy → spend → flush` 5단계를 **한 tx**에 원자적으로.

## 플로우

```
1. IERC20Permit.permit(owner, this, amount, ...)
2. predicted = CREATE2Address(this, salt, keccak(initCode))
3. IERC20.transferFrom(owner, predicted, amount)
4. create2 → vault
5. vault.spend(sigs, proofs)
6. IFlushable(adapter).flush()
```

어느 단계든 실패 → tx 전체 revert → permit nonce까지 롤백 → 같은 서명 재시도 가능.

## 인터페이스

```solidity
struct PermitArgs {
    address token; address owner; uint256 amount;
    uint256 deadline; uint8 v; bytes32 r; bytes32 s;
}

error DeployFailed();
error TransferFromFailed();

function permitDeployAndSpendThenFlush(
    PermitArgs calldata p,
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address adapter
) external returns (address vault);
```

## 핵심 설계 결정

- **상속·래핑 대신 직접 합성**: 상속은 create2 의미 상실, 래핑은 예측 주소 deployer가 내부 번들러가 되어 독립성 상실. 인라인이 가장 깔끔.
- **로컬 인터페이스 재선언**: `IERC20Permit`, `IFlushable`, `PermitArgs`를 파일 내 재정의. 확장 간 직접 import 의존 회피.
- **Event 발행 없음**: ERC20 Transfer + 어댑터 이벤트로 충분.

## 불변식 (B1~B6)

PermitBundler + FlushBundler 합집합 그대로.

## 번들러 커버리지 매트릭스

|                | flush 불필요 | 단일 flush | chain flush |
|----------------|--------------|------------|-------------|
| ERC20 permit   | PermitBundler | **PermitFlushBundler** | PermitChainFlushBundler |
| ETH            | DepositBundler | (미구현) | (미구현) |
| 사전 펀딩      | BundlerHelper(core) | FlushBundler | ChainFlushBundler |

## 대표 유즈케이스 — P2P 거래 Model 2

```solidity
// 판매자 B가 1010 USDC permit 서명 → 릴리스 시 본 번들러 호출 →
// A에게 990, 플랫폼에 20 분배. B의 tx 0회.
bundler.permitDeployAndSpendThenFlush(
    permitArgs,        // B의 permit 서명
    salt, initCode,
    [sig_B, sig_P],    // B + Platform 서명
    [proof_B, proof_P],
    address(fixedSplitter)
)
```

자세한 시나리오: `../../../docs/scenarios/p2p-trading-platform.md`

## 제한

- EIP-2612 permit 지원 토큰 전용
- ERC20 경로 전용
- `p.amount`가 볼트 AMOUNT과 일치 필수 (오프체인 책임)
- 예측 주소 deployer = 본 컨트랙트 — 다른 번들러와 구분 (혼용 금지)

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
- 테스트: `test/extensions/bundlers/PermitFlushBundler.t.sol` — 8개 (3 adapter happy + error 5)

## 관련

- `../permit-bundler/` — permit only
- `../permit-chain-flush-bundler/` — permit + multi-adapter flush chain
- `../flush-bundler/` — flush only
- `docs/scenarios/p2p-trading-platform.md` — 실무 사용 플레이북
