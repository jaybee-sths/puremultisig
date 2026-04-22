# LoggingForwarder

PureMultisig 인텐트의 `TO` 자리에 앉아 **자산을 받아 이벤트 발행 + 최종 수령자에게 100% 포워딩**하는 pass-through 어댑터. 코어가 이벤트를 발행하지 않는다는 구조적 한계를 external emit으로 해소.

첫 확장 어댑터 — 이후 어댑터 확장의 **레퍼런스 템플릿**.

## 파라미터 (전부 immutable)

| 파라미터 | 타입 | 의미 |
|----------|------|------|
| `TOKEN` | `address` | `0` = ETH 인스턴스. 그 외 = ERC20 주소 |
| `FINAL_RECIPIENT` | `address` | 실제 자산 도달 주소 |
| `INTENT_TAG` | `bytes32` | 인덱서 그룹핑 태그 (옵션, `0` 허용) |

## 인터페이스

```solidity
event Forwarded(address indexed token, address indexed finalRecipient, uint256 amount, bytes32 indexed intentTag);

error WrongAssetMode();     // ETH 인스턴스에 ERC20 경로 호출 등
error TransferFailed();     // 최종 수령자 전달 실패
error NoBalance();          // flush() 시 잔액 0

receive() external payable; // ETH 자동 포워딩
function flush() external;  // ERC20/ETH 잔여 수동 포워딩 (permissionless)
```

## 동작

### ETH 경로
```
볼트 --call{value}--> receive() --자동 forward + emit--> FINAL_RECIPIENT
```
볼트 spend 한 트랜잭션 안에서 완결.

### ERC20 경로 (2단계 — `FlushBundler`로 원자화 권장)
```
볼트 --transfer--> 어댑터 잔액↑ (이벤트 없음)
           누군가 flush() 호출 → emit Forwarded + 최종 전송
```

## 핵심 설계 결정

- **ERC20 hook 부재를 flush()로 우회**: core의 `IERC20Minimal`가 `transfer`만 노출해 어댑터 훅이 없음. flush permissionless로 해결. 원자화는 `FlushBundler`/`PermitFlushBundler`가 담당.
- **ETH 인스턴스와 ERC20 인스턴스 분리**: 한 컨트랙트가 두 경로 가지되, `TOKEN` immutable 분기로 런타임 서로 배척. `WrongAssetMode` revert가 입구 가드.
- **초과 ETH 잔여 회수**: 볼트가 selfdestruct로 잔여 ETH 보낼 경우 receive() 우회. `flush()` ETH 경로가 그 잔여분 회수.

## 불변식 (L1~L5)

| # | 속성 |
|---|------|
| L1 | 모든 파라미터 배포 후 immutable |
| L2 | No admin / owner / upgrade / pause |
| L3 | 수령 금액 == 포워딩 금액 (수수료 0) |
| L4 | 이벤트 외 관찰 가능한 상태 누수 없음 |
| L5 | Permissionless flush |

## 제한 (의도된 것)

1. **비표준 ERC20 비지원**: USDT(legacy) / fee-on-transfer / rebase 토큰은 `transfer → bool` 어긋나 revert.
2. **ERC20 인스턴스가 받은 ETH는 영구 락**: 복구 함수를 두면 L2 위반. 서명자 선정 주의 사항.
3. **`FINAL_RECIPIENT` revert 시 tx 전체 revert**: ETH 경로에서 볼트 spend까지 함께 revert → 서명 재사용 윈도우 열림. `EXPIRES_AT`을 짧게 운영 권장.

## Status

- Version: `v0.1.0` (pre-release)
- Compatible core: `v1.0.0`+
- Audit: UNAUDITED
- 테스트: `test/extensions/adapters/LoggingForwarder.t.sol` — 12개 (Unit / Error / E2E-with-core)

## 관련 파일

- 본 컨트랙트: `LoggingForwarder.sol`
- 테스트: `../../../test/extensions/adapters/LoggingForwarder.t.sol`
- 확장 철학: `../../../docs/extension-insights.md` §2
