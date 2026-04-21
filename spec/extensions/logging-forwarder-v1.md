# LoggingForwarder — Extension Spec v1

> Normative spec for the `LoggingForwarder` TO adapter.
> Frozen at v1.0.0 once released. Changes follow SemVer per `CLAUDE.md §7`.

## 1. 개요

PureMultisig core v1과 호환되는 **TO 어댑터**. 볼트로부터 단일 자산 이체를 수령하여 이벤트를 발행한 뒤 최종 수령자에게 100% 포워딩한다. 수수료 없음, 상태 없음, admin 없음.

## 2. 불변식 (L1–L5)

| # | 불변식 | 구현 근거 |
|---|--------|-----------|
| **L1** | 모든 파라미터가 immutable | `TOKEN`, `FINAL_RECIPIENT`, `INTENT_TAG` 세 변수 모두 `immutable` |
| **L2** | No admin / owner / upgrade / pause | 상응 코드 없음. `test_*` 인터페이스도 없음 |
| **L3** | 포워딩 금액 == 수령 금액 | ETH: `msg.value` 또는 `address(this).balance` 그대로 전달. ERC20: `balanceOf(this)` 그대로 전달 |
| **L4** | 수수료 부재 | 수수료 관련 상태/함수 없음. 이벤트의 `amount` = 실제 포워딩 값 |
| **L5** | Permissionless `flush()` | 호출자 검증 없음. 누구나 호출 가능 |

## 3. 인터페이스

### 3.1 Constructor

```solidity
constructor(
    address token,           // 0 = ETH 인스턴스, 그 외 = ERC20 주소
    address finalRecipient,  // 최종 수령자 (EOA/contract 무관)
    bytes32 intentTag        // off-chain 그룹핑 태그, 0 허용
)
```

### 3.2 External functions

```solidity
receive() external payable;
// ETH 인스턴스 전용. TOKEN != 0이면 WrongAssetMode revert.

function flush() external;
// ETH/ERC20 공통. 잔액이 0이면 NoBalance revert.
```

### 3.3 Events

```solidity
event Forwarded(
    address indexed token,
    address indexed finalRecipient,
    uint256 amount,
    bytes32 indexed intentTag
);
```

- `token == address(0)` → ETH 경로
- `token == <address>` → ERC20 경로, 값은 `TOKEN`과 동일
- `finalRecipient == FINAL_RECIPIENT` 항상 성립
- `intentTag == INTENT_TAG` 항상 성립

### 3.4 Errors

| 오류 | 조건 |
|------|------|
| `WrongAssetMode()` | `receive()`가 호출됐으나 `TOKEN != 0` |
| `TransferFailed()` | ETH `call` 실패 또는 ERC20 `transfer`가 false 반환 |
| `NoBalance()` | `flush()` 호출 시 어댑터 잔액 0 |

## 4. 실행 경로

### 4.1 ETH 경로 (정상)

1. 볼트가 `TO.call{value: AMOUNT}("")` 실행
2. 본 컨트랙트 `receive()` 진입
3. `TOKEN == 0` 확인 (아니면 revert)
4. `FINAL_RECIPIENT.call{value: AMOUNT}("")` 실행
5. `emit Forwarded(address(0), FINAL_RECIPIENT, AMOUNT, INTENT_TAG)`
6. 볼트의 spend 트랜잭션 계속 → selfdestruct

볼트의 `selfdestruct(payable(TO))`로 전달되는 잔여 ETH가 있을 경우, 본 컨트랙트 잔액으로 남음 → 이후 `flush()`로 회수 가능.

### 4.2 ERC20 경로 (2단계)

**Stage 1 — 볼트 spend**:
1. 볼트가 `IERC20(TOKEN).transfer(TO, AMOUNT)` 실행
2. 본 컨트랙트 훅 없음. 잔액만 증가. 이벤트 없음.
3. 볼트 selfdestruct.

**Stage 2 — flush**:
4. 외부 호출자가 `flush()` 실행 (시점 무관, 호출자 무관)
5. `balanceOf(this)` 조회 → `bal`
6. `bal == 0`이면 revert `NoBalance`
7. `IERC20(TOKEN).transfer(FINAL_RECIPIENT, bal)` 실행 (실패 시 revert `TransferFailed`)
8. `emit Forwarded(TOKEN, FINAL_RECIPIENT, bal, INTENT_TAG)`

Stage 1과 Stage 2가 같은 tx 안에서 원자화되려면 외부 번들러에서 두 호출을 묶어야 한다(본 스펙 범위 밖).

### 4.3 ETH 잔여분 수거 경로

`flush()`가 ETH 인스턴스에서 호출되면:
1. `address(this).balance` 조회
2. 0이면 revert `NoBalance`
3. 아니면 전액을 `FINAL_RECIPIENT`에 전송 + emit

## 5. 가정 (핵심 — 위반 시 스펙 밖)

| 가정 | 위반 시 |
|------|---------|
| ERC20은 표준 `transfer(address, uint256) → bool` 구현 | USDT 등 비표준 토큰은 ABI decode 실패로 revert |
| ERC20은 fee-on-transfer 없음 | 실제 포워딩 금액이 기대와 달라짐, 이벤트 `amount`는 정확 |
| ERC20은 rebase 없음 | 볼트 AMOUNT과 flush 시점 잔액이 다를 수 있음 |
| `FINAL_RECIPIENT`는 수령 시 revert하지 않음 | 볼트 spend 전체 revert |
| `FINAL_RECIPIENT`는 업그레이더블 아님 | 서명자가 동의한 최종 목적지가 바뀔 수 있음 |
| ERC20 인스턴스는 ETH를 받지 않음 | 받은 ETH는 영구 락 (복구 불가) |

## 6. 보안 경계

### 6.1 본 어댑터가 방어하는 것

- 서명자 의도와 다른 금액 전달 (L3 불변식)
- 수수료 삽입 (L4 불변식)
- admin에 의한 경로 변경 (L2 불변식)

### 6.2 본 어댑터가 방어하지 않는 것 (의도)

- `FINAL_RECIPIENT` 주소 선택 실수 (서명자 책임)
- 잘못된 token 주소 선택 (서명자 책임)
- ERC20 블랙리스트 (토큰 발행자 권한)
- 재펀딩 공격 (볼트 core의 책임 — EXPIRES_AT 단축으로 대응)

## 7. 버전 정책

- `ext/logging-forwarder-v1.x.y`: patch (버그 수정), minor (하위 호환 추가 기능)
- `ext/logging-forwarder-v2.0.0`: breaking change — 별개 스펙 문서
