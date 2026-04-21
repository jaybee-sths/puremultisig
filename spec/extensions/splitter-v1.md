# Splitter — Extension Spec v1

> Normative spec. Frozen at v1.0.0 once released. Changes follow SemVer per `CLAUDE.md §7`.

## 1. 개요

PureMultisig core v1과 호환되는 **TO 어댑터**. 볼트로부터 단일 자산을 수령하여 생성 시점에 고정된 `(recipients, shares)` 비율대로 N명에게 분배한다. 수수료·admin·재구성 불가.

## 2. 불변식 (L1–L7)

| # | 불변식 | 구현 근거 |
|---|--------|-----------|
| **L1** | 모든 파라미터가 배포 후 변경 불가 | `TOKEN`/`INTENT_TAG`/`TOTAL_SHARES`는 `immutable`. `_recipients`/`_shares`는 storage이나 setter 없음 |
| **L2** | No admin / owner / upgrade / pause | 상응 코드 없음 |
| **L3** | 입력 == 출력 (잔액 0 보장) | 분배 후 `address(this).balance == 0` 또는 `balanceOf(this) == 0`. dust는 `recipients[0]`이 흡수하여 잔액을 0으로 수렴 |
| **L4** | 수수료 부재 | 어댑터가 수수료를 보관/취하지 않음. 이벤트의 `amount` 합 = 수령 amount |
| **L5** | 결정론적 비율 분배 | `allocation[i] = floor(totalAmount * shares[i] / TOTAL_SHARES)`, `recipients[0] += (totalAmount - sum(allocation[i>0]))` |
| **L6** | All-or-nothing | 수령자 중 1명이라도 전송 실패 시 분배 전체 revert (partial 분배 금지) |
| **L7** | 자기 참조 금지 | `recipients[i] == address(this)` 검출 시 생성자 revert |

## 3. 인터페이스

### 3.1 Constructor

```solidity
constructor(
    address token,              // 0 = ETH, 그 외 = ERC20 주소
    address[] memory recipients, // 길이 >= 1
    uint256[] memory shares,     // recipients와 같은 길이, 합 > 0
    bytes32 intentTag            // 0 허용
)
```

**검증 순서 (생성자 revert 사유)**:
1. `recipients.length == 0` → `EmptyRecipients`
2. `shares.length != recipients.length` → `LengthMismatch`
3. 루프 중 `recipients[i] == address(this)` → `SelfRecipient`
4. 루프 완료 후 `sum(shares) == 0` → `ZeroTotalShares`

### 3.2 External

```solidity
receive() external payable;
// ETH 인스턴스 전용. TOKEN != 0이면 WrongAssetMode revert.

function flush() external;
// ETH/ERC20 공통. 잔액 0이면 NoBalance revert. permissionless.

function recipientsLength() external view returns (uint256);
function recipientAt(uint256 i) external view returns (address recipient, uint256 share);
```

### 3.3 Events

```solidity
event Split(address indexed token, uint256 totalAmount, bytes32 indexed intentTag);
event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);
```

1회 분배 = `Split` 1개 + `Paid` N개. `Paid` 이벤트 발행 순서는 `recipients[1]` → `recipients[2]` → … → `recipients[N-1]` → `recipients[0]` (0번을 마지막에 처리하여 dust 흡수).

### 3.4 Errors

| 오류 | 조건 |
|------|------|
| `EmptyRecipients()` | 생성자에 빈 배열 |
| `LengthMismatch()` | recipients / shares 길이 불일치 |
| `ZeroTotalShares()` | shares 합이 0 |
| `SelfRecipient()` | recipients에 자기 주소 포함 |
| `WrongAssetMode()` | ETH/ERC20 경로 불일치 |
| `TransferFailed()` | 수령자 전달 실패 |
| `NoBalance()` | `flush()` 시 잔액 0 |

## 4. 실행 경로

### 4.1 ETH 경로 (정상)

1. 볼트가 `TO.call{value: AMOUNT}("")` 실행
2. Splitter `receive()` 진입 → `TOKEN == 0` 확인
3. `_distributeETH(msg.value)` 실행:
   - `emit Split(address(0), totalAmount, INTENT_TAG)`
   - i = 1 .. N-1 순회:
     - `portion = totalAmount * shares[i] / TOTAL_SHARES`
     - `recipients[i].call{value: portion}("")` (실패 시 revert)
     - `emit Paid(address(0), recipients[i], portion, INTENT_TAG)`
   - 0번 처리:
     - `firstAmount = totalAmount - sum(portion)` (dust 흡수)
     - `recipients[0].call{value: firstAmount}("")` (실패 시 revert)
     - `emit Paid(address(0), recipients[0], firstAmount, INTENT_TAG)`
4. 볼트는 이어서 selfdestruct 실행

### 4.2 ERC20 경로 (2단계)

**Stage 1 — 볼트 spend**:
- 볼트가 `IERC20(TOKEN).transfer(TO, AMOUNT)` 실행
- Splitter는 훅 없이 잔액만 증가. 이벤트 없음

**Stage 2 — 외부 `flush()` 호출**:
- `IERC20(TOKEN).balanceOf(this)` → `bal`
- `bal == 0`이면 `NoBalance` revert
- `_distributeERC20(bal)` — 4.1의 ETH 로직과 동일 구조로 `IERC20.transfer` 사용
- 각 전송 실패 시 `TransferFailed` revert

### 4.3 ETH 잔여분 수거

ETH 인스턴스에 과잉 funded된 경우 (예: 볼트의 selfdestruct 잔액이 넘어온 경우) `flush()`로 회수하여 재분배. 로직 4.1과 동일.

## 5. 가정

| 가정 | 위반 시 |
|------|---------|
| ERC20 표준 `transfer → bool` 구현 | USDT 등은 ABI decode 실패로 revert |
| fee-on-transfer 아님 | 이벤트 amount는 송신 의도이지 수신 실제치가 아님 |
| rebase 아님 | 볼트 AMOUNT과 flush 시점 잔액이 다를 수 있음 |
| 수령자는 수령 시 revert하지 않음 | 분배 전체 revert |
| 수령자는 업그레이더블 아님 | 서명자가 동의한 분배 대상이 바뀔 수 있음 |

## 6. 보안 경계

### 6.1 방어

- 분배 경로의 admin 오염 (L2)
- 수수료 삽입 (L4)
- partial 분배로 인한 자금 락 (L6)
- 자기 참조 무한루프·잔액 꼬임 (L7)

### 6.2 방어하지 않음 (의도)

- 수령자 주소 선정 오류 (서명자 책임)
- 수령자 중 1명이 악의적으로 revert하여 분배 방해
  - ETH 경로: 볼트 spend 전체 revert → EXPIRES_AT 내 재시도 가능
  - ERC20 경로: 자금이 어댑터에 락 → 수령자가 정상화되기를 기다리는 수밖에 없음
- `recipients[0]`이 dust를 얻는다는 사실 자체(구조적 의도)

## 7. 버전 정책

- `ext/splitter-v1.x.y`: patch (버그), minor (하위 호환 기능)
- `ext/splitter-v2.0.0`: breaking — 별도 스펙 문서
