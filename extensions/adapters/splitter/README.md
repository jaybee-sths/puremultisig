# Splitter

PureMultisig 인텐트의 `TO` 자리에 앉아 **단일 자산 이체를 N명에게 비율 분배**하는 어댑터. LoggingForwarder 패턴을 따르되 수령자 수만 1→N으로 확장.

## 파라미터 (전부 생성자에서 확정, 이후 변경 불가)

| 파라미터 | 타입 | 의미 |
|----------|------|------|
| `TOKEN` | `address` | `0` = ETH. 그 외 = ERC20 주소 |
| `recipients` | `address[]` | 수령자 목록 (길이 ≥ 1) |
| `shares` | `uint256[]` | 각 수령자의 비율 (recipients와 같은 길이, 합 > 0) |
| `INTENT_TAG` | `bytes32` | Off-chain 인덱서 태그 (옵션) |

`recipients`/`shares`는 Solidity의 `immutable` 키워드를 쓸 수 없어 storage에 두었지만 setter가 전혀 없으므로 의미적 immutable. 합산값 `TOTAL_SHARES`는 진짜 `immutable`로 캐싱.

## 이벤트

```solidity
event Split(address indexed token, uint256 totalAmount, bytes32 indexed intentTag);
event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);
```

1회 분배 = `Split` 1개 + `Paid` N개. 인덱서는 `Split`을 경계선으로 그룹핑.

## Dust (반올림 잔여분)

정수 나눗셈 특성상 `X * s[i] / totalShares`의 합이 `X`에 약간 못 미칠 수 있음 (최대 `N-1 wei`). **남은 dust는 항상 `recipients[0]`**에게 가산. 따라서 `recipients[0]`의 실수령 amount는 명목 할당 + dust.

운영 관례: `recipients[0]`은 dust에 관대한 당사자(예: 내부 treasury)로 배치.

## 사용 패턴

### ETH
```
볼트 --call{value}--> Splitter.receive()
                       ├─ emit Split
                       ├─ emit Paid (i=1)
                       ├─ emit Paid (i=2)
                       ├─ ...
                       └─ emit Paid (i=0, + dust)
```
볼트 spend 트랜잭션 안에서 원자적 완결.

### ERC20 (2단계)
```
Stage 1: 볼트 --transfer--> Splitter (잔액 ↑, 이벤트 없음)
Stage 2: 누군가 Splitter.flush() 호출 → 분배 + 이벤트
```
원자화는 future `SplitterBundler`가 `vault.spend()` + `splitter.flush()`를 한 tx에 묶어서 해결.

## 제한 (의도된 것)

1. 비표준 ERC20 비지원 (LoggingForwarder와 동일)
2. 수령자 중 1명이라도 revert하면 전체 revert — partial 분배 금지
3. 자기 참조(`address(this)` in recipients) 차단
4. `shares[i] == 0` 허용 (이번 분배에서는 0% 받고 이벤트는 발행)

자세한 근거는 [`../../../docs/extensions/splitter-rationale.md`](../../../docs/extensions/splitter-rationale.md), 정식 스펙은 [`../../../spec/extensions/splitter-v1.md`](../../../spec/extensions/splitter-v1.md).

## 관련 파일

```
extensions/adapters/splitter/
├── Splitter.sol                        ← 본 컨트랙트
├── README.md                           ← 본 파일
└── STATUS.md                           ← 감사 상태

test/extensions/adapters/Splitter.t.sol ← Unit / Error / E2E (17 tests)
spec/extensions/splitter-v1.md          ← 정식 스펙 (L1~L7)
docs/extensions/splitter-rationale.md   ← 설계 근거
```
