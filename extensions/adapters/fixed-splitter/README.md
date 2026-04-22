# FixedSplitter

단일 이체를 **절대값 기반으로 N명에게 분배** + 잔여분을 별도 `REMAINDER_RECIPIENT`에게 보내는 어댑터. Splitter의 자매 — 비율 대신 절대 금액이 필요한 시나리오 (고정 급여, P2P 에스크로 수수료 등).

## 파라미터

| 파라미터 | 타입 | 의미 |
|----------|------|------|
| `TOKEN` | `address` | `0` = ETH |
| `recipients` | `address[]` | 고정액 수령자 |
| `amounts` | `uint256[]` | 각자의 고정 지급액 (합 > 0) |
| `REMAINDER_RECIPIENT` | `address` | 초과분 귀속. `address(0)` 허용 (burn) |
| `INTENT_TAG` | `bytes32` | 인덱서 태그 |

`TOTAL_FIXED = sum(amounts)`는 immutable로 캐싱.

## 인터페이스

```solidity
event FixedDistribution(address indexed token, uint256 received, uint256 remainder, bytes32 indexed intentTag);
event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);

error EmptyRecipients();
error LengthMismatch();
error ZeroTotalFixed();
error SelfRecipient();
error WrongAssetMode();
error InsufficientAmount();      // received < TOTAL_FIXED
error TransferFailed();
error NoBalance();

receive() external payable;
function flush() external;
```

## 동작 (received vs TOTAL_FIXED)

```
amounts = [500, 300, 100]   TOTAL_FIXED = 900

received = 900   → 정확 지급, remainder = 0 (REMAINDER에 지급 없음)
received = 2000  → 정확 지급, remainder = 1100 → REMAINDER_RECIPIENT
received = 500   → InsufficientAmount revert (자산은 어댑터에 유지)
```

## 핵심 설계 결정

- **Splitter와 분리한 이유**: dust(wei) vs remainder(의도된 잔여)의 성격이 다름. 실패 모드도 다름 (absolute는 `InsufficientAmount` 추가). 한 컨트랙트로 합치면 분기가 복잡.
- **`REMAINDER_RECIPIENT`를 필수 파라미터로**: 서명자가 remainder 정책을 반드시 명시적으로 선택하게 강제. `address(0)` 허용 = 명시적 burn 의도.
- **`received < TOTAL_FIXED` 시 revert**: partial 지급 금지. 자산이 어댑터에 유지되어 재펀딩으로 복구 가능.
- **`recipients`와 `REMAINDER_RECIPIENT` 모두에 자기 참조 차단**.
- **`Paid` 시그니처는 Splitter와 동일**: 인덱서가 어댑터 타입 구분 없이 통합 처리.

## 불변식 (L1~L8)

| # | 속성 |
|---|------|
| L1–L4 | Splitter와 동일 |
| L5 | 결정론적 절대값 분배 |
| L6 | All-or-nothing |
| L7 | 자기 참조 금지 (recipients + REMAINDER) |
| L8 | `received < TOTAL_FIXED` → `InsufficientAmount` revert |

## 제한

- 비표준 ERC20 비지원
- `address(0)`으로 ERC20 transfer를 revert하는 토큰이면 remainder=0 시만 동작 (일부 OpenZeppelin 구현 등)
- 수령자·REMAINDER revert 시 전체 revert

## P2P 거래 시나리오 사용 예

```solidity
// 판매자 B가 1010 USDC 예치 → 구매자 A가 990 받고 플랫폼이 20 수수료
fixedSplitter = new FixedSplitter(
    USDC, [A], [990e6], platformWallet, intentTag
)
```
자세한 플로우: `../../../docs/scenarios/p2p-trading-platform.md`

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
- 테스트: `test/extensions/adapters/FixedSplitter.t.sol` — 21개

## 관련

- `../splitter/` — 비율 분배 자매
- `../../../docs/scenarios/p2p-trading-platform.md`
