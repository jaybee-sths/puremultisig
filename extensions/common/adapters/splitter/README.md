# Splitter

단일 이체를 **비율 기반으로 N명에게 분배**하는 어댑터. 수익 분배·정기 분할 정산 등 비율이 의미 있는 시나리오용.

절대값 분배가 필요하면 `../fixed-splitter/`.

## 파라미터

| 파라미터 | 타입 | 의미 |
|----------|------|------|
| `TOKEN` | `address` | `0` = ETH |
| `recipients` | `address[]` | 수령자 (길이 ≥ 1) |
| `shares` | `uint256[]` | 비율 (같은 길이, 합 > 0) |
| `INTENT_TAG` | `bytes32` | 인덱서 태그 |

`recipients`/`shares`는 Solidity `immutable` 제약으로 storage에 두되 setter 없음 → 의미적 immutable. 합산값 `TOTAL_SHARES`는 진짜 immutable.

## 인터페이스

```solidity
event Split(address indexed token, uint256 totalAmount, bytes32 indexed intentTag);
event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);

error EmptyRecipients();
error LengthMismatch();
error ZeroTotalShares();
error SelfRecipient();
error WrongAssetMode();
error TransferFailed();
error NoBalance();

function recipientsLength() external view returns (uint256);
function recipientAt(uint256 i) external view returns (address, uint256);
receive() external payable;
function flush() external;
```

1회 분배 = `Split` 1개 + `Paid` N개.

## 동작

`totalAmount`를 shares 비율대로 분배. 정수 나눗셈의 dust는 `recipients[0]`이 흡수:

```
totalAmount * shares[i] / TOTAL_SHARES  (각 i ≥ 1)
recipients[0] = totalAmount - sum(allocated[i ≥ 1])   // dust 자동 흡수
```

## 핵심 설계 결정

- **Dust는 `recipients[0]`에 흡수**: 예측 가능·단순. 0번을 treasury 같은 dust-holder로 배치 관례.
- **All-or-nothing**: 수령자 1명이라도 revert → 전체 revert. partial 분배 금지(L3·L6 유지).
- **자기 참조 차단**: `recipients[i] == address(this)` 검출 시 생성자 revert. 자산 꼬임 방지.
- **`shares[i] == 0` 허용**: "명단에 있되 이번은 0%" 시나리오. 0-amount `Paid` 이벤트 발행.

## 불변식 (L1~L7)

| # | 속성 |
|---|------|
| L1 | 파라미터 배포 후 immutable (의미적) |
| L2 | No admin / owner / upgrade |
| L3 | 입력 == 출력 (잔액 0 보장) |
| L4 | 수수료 부재 |
| L5 | 결정론적 비율 분배 + dust → [0] |
| L6 | All-or-nothing |
| L7 | 자기 참조 금지 |

## 제한

- 비표준 ERC20 비지원 (USDT / fee-on-transfer / rebase)
- 수령자 중 revert하는 계정 있으면 분배 불가 → 재구성용 새 인스턴스 배포 필요
- ERC20 경로는 `flush()` 호출 필요 — `FlushBundler` 또는 `PermitFlushBundler`로 원자화 권장

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
- 테스트: `test/extensions/adapters/Splitter.t.sol` — 17개

## 관련

- `../fixed-splitter/` — 절대값 분배 자매 어댑터
- `../../../docs/extension-insights.md` §2.2 — 어댑터 필수조건
