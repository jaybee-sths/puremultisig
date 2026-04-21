# FixedSplitter

PureMultisig 인텐트의 `TO` 자리에 앉아 **단일 이체를 절대값 기준으로 N명에게 분배**하는 어댑터. Splitter가 비율 기반(`shares[i]/TOTAL`)이라면 FixedSplitter는 절대값(`amounts[i]` wei/토큰)을 지급하고, 잔여분(remainder)을 별도 지정된 `REMAINDER_RECIPIENT`에게 보낸다.

## 언제 쓰는가

| 케이스 | FixedSplitter 적합 여부 |
|--------|------------------------|
| "Alice 5000 USDC, Bob 3000 USDC, 나머지 treasury" | ✅ |
| "어드바이저 각 100 USDC씩" | ✅ |
| "공제액 N개 차감 후 잔여" | ✅ |
| "수익 40/35/25 분배" | ❌ (Splitter 사용) |
| "N명 균등 분배" | ❌ (Splitter 사용) |

## 파라미터

| 파라미터 | 타입 | 의미 |
|----------|------|------|
| `TOKEN` | `address` | `0` = ETH, 그 외 = ERC20 주소 |
| `recipients` | `address[]` | 고정액 수령자 목록 |
| `amounts` | `uint256[]` | 각자의 고정 지급액. 합 > 0 |
| `REMAINDER_RECIPIENT` | `address` | 초과분 귀속 주소. `address(0)` 허용(=burn) |
| `INTENT_TAG` | `bytes32` | Off-chain 인덱서 태그 |

Splitter와 마찬가지로 `recipients`/`amounts`는 storage(의미적 immutable), `TOTAL_FIXED`는 진짜 `immutable`.

## 동작 규칙 (received 대비 3가지)

```
amounts = [500, 300, 100]    →  TOTAL_FIXED = 900

(a) received = 900           →  각자 정확히 받음, remainder = 0 (REMAINDER에 지급 없음)
(b) received = 2000          →  각자 정확히 받음, REMAINDER_RECIPIENT ← 1100
(c) received = 500           →  revert InsufficientAmount (자산은 어댑터에 유지)
```

## 이벤트

```solidity
event FixedDistribution(address indexed token, uint256 received, uint256 remainder, bytes32 indexed intentTag);
event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);
```

`Paid`는 Splitter와 동일 시그니처 → 인덱서가 어댑터 종류와 상관없이 통합 처리 가능.

- 1회 분배 = `FixedDistribution` 1개 + `Paid` N개 (remainder > 0이면 +1개)
- `remainder == 0`이면 REMAINDER 주소 앞으로의 `Paid` 이벤트는 **발행되지 않는다**

## Splitter와의 비교

|                       | Splitter                | FixedSplitter             |
|-----------------------|-------------------------|---------------------------|
| 분배 규칙             | 비율 (`shares/total`)   | 절대값 (`amounts[i]`)     |
| 잔여분 개념           | dust (wei 단위)         | remainder (의도된 잔여)   |
| 잔여분 귀속           | `recipients[0]`         | `REMAINDER_RECIPIENT`     |
| amount 미달 시        | (발생 불가)             | `InsufficientAmount` revert |
| amount 초과 시        | (발생 불가)             | remainder 로 귀속         |

## 제한 (의도된 것)

- 비표준 ERC20 비지원 (USDT / fee-on-transfer / rebase)
- 1명이라도 revert 시 전체 revert (L6, partial 분배 금지)
- 자기 참조 차단 (`recipients`와 `REMAINDER_RECIPIENT` 모두 본 컨트랙트일 수 없음)
- `amounts[i] == 0` 허용 (명단에 있으나 이번엔 0 지급 — 이벤트는 발행)
- `received < TOTAL_FIXED`면 revert — 자산은 어댑터에 남아 재펀딩 후 재시도 가능

자세한 근거는 [`../../../docs/extensions/fixed-splitter-rationale.md`](../../../docs/extensions/fixed-splitter-rationale.md), 정식 스펙은 [`../../../spec/extensions/fixed-splitter-v1.md`](../../../spec/extensions/fixed-splitter-v1.md).

## 관련 파일

```
extensions/adapters/fixed-splitter/
├── FixedSplitter.sol                       ← 본 컨트랙트
├── README.md                               ← 본 파일
└── STATUS.md                               ← 감사 상태

test/extensions/adapters/FixedSplitter.t.sol ← 21 tests
spec/extensions/fixed-splitter-v1.md         ← L1~L8 불변식
docs/extensions/fixed-splitter-rationale.md  ← 설계 근거
```
