# FixedSplitter — Extension Spec v1

> Normative spec. Frozen at v1.0.0 once released.

## 1. 개요

PureMultisig core v1 호환 **TO 어댑터**. 볼트에서 수령한 자산을 각 수령자에게 **절대값**으로 지급하고, 지정된 초과분을 `REMAINDER_RECIPIENT`에 전달. 수령액이 총 지급액보다 작으면 revert.

## 2. 불변식 (L1–L8)

| # | 불변식 | 구현 근거 |
|---|--------|-----------|
| **L1** | 배포 후 파라미터 변경 불가 | `TOKEN`/`REMAINDER_RECIPIENT`/`INTENT_TAG`/`TOTAL_FIXED` = `immutable`. 배열은 setter 없음 |
| **L2** | No admin / owner / upgrade / pause | 상응 코드 없음 |
| **L3** | 분배 종료 시 어댑터 잔액 0 | 성공 경로 종료 시 `balanceOf(this) == 0` 또는 `address(this).balance == 0` |
| **L4** | 수수료 부재 | 어댑터가 수수료를 취하지 않음. `Paid`.amount 합 + `FixedDistribution`.remainder == received |
| **L5** | 결정론적 절대값 분배 | `recipients[i]`에게 정확히 `amounts[i]` 지급. remainder = `received - TOTAL_FIXED` |
| **L6** | All-or-nothing | 수령자 중 1명 전송 실패 시 분배 전체 revert |
| **L7** | 자기 참조 금지 | `recipients[i]` 및 `REMAINDER_RECIPIENT`가 `address(this)`일 수 없음 |
| **L8** | 부족 시 revert | `received < TOTAL_FIXED`면 `InsufficientAmount` revert, partial 분배 절대 수행하지 않음 |

## 3. 인터페이스

### 3.1 Constructor

```solidity
constructor(
    address token,
    address[] memory recipients,    // 길이 >= 1
    uint256[] memory amounts,       // 같은 길이, 합 > 0
    address remainderRecipient,     // address(0) 허용 (= burn)
    bytes32 intentTag
)
```

**검증 순서**:
1. `recipients.length == 0` → `EmptyRecipients`
2. `amounts.length != recipients.length` → `LengthMismatch`
3. `remainderRecipient == address(this)` → `SelfRecipient`
4. 루프 중 `recipients[i] == address(this)` → `SelfRecipient`
5. 루프 완료 후 `sum(amounts) == 0` → `ZeroTotalFixed`

### 3.2 External

```solidity
receive() external payable;
function flush() external;
function recipientsLength() external view returns (uint256);
function recipientAt(uint256 i) external view returns (address, uint256);
```

`flush()` permissionless. ERC20 경로에서 `received < TOTAL_FIXED`면 `InsufficientAmount` revert — 자산은 어댑터에 유지되어 재펀딩 후 재시도 가능.

### 3.3 Events

```solidity
event FixedDistribution(
    address indexed token,
    uint256 received,
    uint256 remainder,
    bytes32 indexed intentTag
);
event Paid(
    address indexed token,
    address indexed recipient,
    uint256 amount,
    bytes32 indexed intentTag
);
```

- 1회 분배 = `FixedDistribution` 1개 + 수령자별 `Paid` N개
- `remainder > 0` 시 추가로 `REMAINDER_RECIPIENT` 앞 `Paid` 1개
- `remainder == 0` 시 REMAINDER `Paid` 발행하지 않음 — "지급되지 않은 이벤트를 발행하지 않는다"는 단순 규칙
- `Paid` 시그니처는 Splitter와 동일

### 3.4 Errors

| 오류 | 조건 |
|------|------|
| `EmptyRecipients()` | 빈 배열 |
| `LengthMismatch()` | recipients / amounts 길이 불일치 |
| `ZeroTotalFixed()` | amounts 합이 0 |
| `SelfRecipient()` | recipients 또는 REMAINDER_RECIPIENT가 자기 자신 |
| `WrongAssetMode()` | ETH/ERC20 경로 불일치 |
| `InsufficientAmount()` | `received < TOTAL_FIXED` |
| `TransferFailed()` | 수령자 또는 REMAINDER 전달 실패 |
| `NoBalance()` | `flush()` 시 잔액 0 |

## 4. 실행 경로

### 4.1 ETH (정상)

1. 볼트가 `TO.call{value: AMOUNT}("")` 실행
2. `receive()` 진입 → `TOKEN == 0` 확인
3. `_distributeETH(msg.value)`:
   - `received < TOTAL_FIXED`면 `InsufficientAmount` revert
   - `remainder = received - TOTAL_FIXED`
   - `emit FixedDistribution(address(0), received, remainder, INTENT_TAG)`
   - i = 0..N-1 순회: `recipients[i]`에 `amounts[i]` 전송 + `emit Paid`
   - `remainder > 0`이면 `REMAINDER_RECIPIENT`에 `remainder` 전송 + `emit Paid`

### 4.2 ERC20 (2단계)

Stage 1 (볼트 spend): `IERC20(TOKEN).transfer(TO, AMOUNT)` — 어댑터 잔액만 증가.

Stage 2 (외부 `flush()`):
- `IERC20(TOKEN).balanceOf(this)` == 0이면 `NoBalance` revert
- 나머지 로직은 4.1과 동일 (ERC20.transfer 사용)

### 4.3 부족분 복구 (L8)

`received < TOTAL_FIXED`면 revert하고 자산이 어댑터 잔액으로 유지된다. 서명자는 추가 인텐트로 재펀딩 후 `flush()`를 재호출할 수 있다(ERC20). ETH의 경우 볼트 spend 자체가 revert되므로 자산은 볼트에 남아 있고, 서명자는 추가 펀딩 후 재spend 가능.

## 5. 가정

| 가정 | 위반 시 |
|------|---------|
| ERC20 표준 `transfer → bool` | USDT 등 비표준 토큰은 revert |
| fee-on-transfer 아님 | 이벤트 amount가 실제 수신과 괴리 |
| rebase 아님 | 잔액이 TOTAL_FIXED 기준으로 변동 가능 |
| 수령자는 revert하지 않음 | 전체 revert |
| `address(0)`으로의 ERC20 전송이 허용되는 토큰 | REMAINDER_RECIPIENT = address(0) 사용 시 일부 토큰은 revert |

## 6. 보안 경계

### 6.1 방어

- 정의된 규칙 외 자금 유출 (L4)
- partial 분배로 인한 자금 락 (L6, L8)
- 어댑터 자신으로의 자산 꼬임 (L7)

### 6.2 방어하지 않음

- 수령자·REMAINDER 주소 선정 오류 (서명자 책임)
- 수령자가 악의적으로 revert (재시도 전략 필요)
- 재펀딩 중 EXPIRES_AT 경과

## 7. 버전 정책

- `ext/fixed-splitter-v1.x.y`: patch (버그), minor (하위 호환)
- `ext/fixed-splitter-v2.0.0`: breaking — 별도 스펙
