# PermitBundler

EIP-2612 permit 서명으로 ERC20 allowance를 획득하고 deploy+spend를 **한 tx**에 완결. 사용자의 approve tx 제거.

첫 번들러 — 이후 번들러 확장의 **레퍼런스 템플릿**.

## 플로우

```
1. IERC20Permit.permit(owner, this, amount, deadline, v, r, s)
2. predicted = CREATE2Address(this, salt, keccak(initCode))
3. IERC20.transferFrom(owner, predicted, amount)
4. create2 → vault
5. vault.spend(sigs, proofs)
```

각 단계 실패 → tx 전체 revert → permit nonce도 롤백 → 같은 서명 재시도 가능.

## 파라미터

```solidity
struct PermitArgs {
    address token;
    address owner;
    uint256 amount;   // 볼트 AMOUNT과 일치 필요 (오프체인 책임)
    uint256 deadline;
    uint8 v; bytes32 r; bytes32 s;
}

function permitDeployAndSpend(
    PermitArgs calldata p,
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs
) external returns (address vault);
```

## 에러

- `DeployFailed()` — CREATE2 충돌
- `TransferFromFailed()` — transferFrom false 반환

token 컨트랙트가 던지는 것들: `PermitExpired`, `InvalidPermitSignature`, `InsufficientBalance`.

## 핵심 설계 결정

- **독립 create2 실행**: `BundlerHelper`를 래핑하지 않고 직접 create2 → deployer = PermitBundler. 오프체인이 `predictAddress(permitBundler, salt, initCode)`로 계산해야 함.
- **initCode 파싱 없음**: amount 일치 검증은 오프체인 책임. core 결합 최소화.
- **이벤트 없음**: ERC20 Transfer + 어댑터 이벤트로 관측성 충분.
- **PermitArgs struct**: 인자 7개 평면화 시 stack too deep. struct로 압축.

## 불변식 (B1~B5)

| # | 속성 |
|---|------|
| B1 | 상태 변수 없음 |
| B2 | admin / owner / upgrade 부재 |
| B3 | CREATE2 deployer 고정 (this) |
| B4 | 실패 시 원자 롤백 (permit nonce 포함) |
| B5 | initCode 해석 없음 |

## 제한

- EIP-2612 permit 지원 토큰 전용 (legacy USDT 비호환)
- ERC20 경로 전용 (ETH는 `../deposit-bundler/`)
- TO가 어댑터(flush 필요)면 본 번들러만으론 미완결 → `../permit-flush-bundler/` 사용

## 오프체인 주의

- `p.amount`가 볼트 `AMOUNT`와 정확 일치 필수. 초과 시 볼트에 락, 부족 시 spend revert.
- permit 서명은 유통 금지 (릴레이어 외부 유출 시 다른 intent 조합에 사용될 수 있음).
- `deadline` 짧게 (수 분~수 시간).

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
- 테스트: `test/extensions/bundlers/PermitBundler.t.sol` — 8개
- 보조: `test/helpers/ERC20PermitMock.sol` (EIP-2612 지원 mock)

## 관련

- `../permit-flush-bundler/` — permit + flush 합성
- `../deposit-bundler/` — ETH 입금 자매
