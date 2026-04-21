# LoggingForwarder

PureMultisig 인텐트의 `TO` 자리에 앉아 **자산을 받아 이벤트를 발행한 뒤 최종 수령자에게 전량 포워딩**하는 pass-through 어댑터. 코어가 이벤트를 발행하지 않는(§minimalism) 현실에서 운영 관측성을 확보하는 가장 단순한 방법.

> 첫 확장이자 이후 모든 어댑터의 **레퍼런스 템플릿**. 새 어댑터를 만들 때 이 폴더의 구조·주석·테스트 형태를 참조한다.

## 파라미터 (전부 immutable)

| 파라미터 | 타입 | 의미 |
|----------|------|------|
| `TOKEN` | `address` | `0` = ETH 인스턴스. 그 외 = ERC20 주소 |
| `FINAL_RECIPIENT` | `address` | 실제 자산이 도달할 최종 주소 |
| `INTENT_TAG` | `bytes32` | Off-chain 인덱서 그룹핑 태그(옵션, `0` 허용) |

## 이벤트

```solidity
event Forwarded(
    address indexed token,
    address indexed finalRecipient,
    uint256 amount,
    bytes32 indexed intentTag
);
```

## 사용 패턴

### ETH 경로
```
[서명자들] → [볼트] --call{value}--> [LoggingForwarder]
                                      ├─ receive() 실행
                                      ├─ emit Forwarded(...)
                                      └─ finalRecipient 로 전송
```
한 트랜잭션 안에서 완결.

### ERC20 경로
```
[서명자들] → [볼트] --transfer--> [LoggingForwarder (잔액 증가, 이벤트 없음)]
                                        ↓
                    누군가 flush() 호출 (permissionless)
                                        ↓
                            emit Forwarded(...) + 최종 전송
```
두 번의 호출이 필요. 원자화하려면 `BundlerHelper`를 상속한 변형 번들러에서 두 호출을 묶어야 한다(§로드맵: LoggingBundler).

## 왜 이 모양인가

- **어댑터 필수조건**(extension-insights.md §2.2) 전부 충족: immutable 파라미터, admin 없음, 수수료 없음, 확정적 pass-through
- **core 건드리지 않음**: ERC20 훅 부재는 core의 `IERC20Minimal` 최소 서피스 결과. 해결을 periphery에서 수행 — §2 영역 모델의 의도 그대로

## 제한 (의도된 것)

1. ERC20 인스턴스가 받은 ETH는 **영구 락**. 복구 함수 없음 — "no admin" 원칙 유지용
2. fee-on-transfer · rebase · USDT 류는 미지원 (표준 ERC20 `transfer → bool` 가정). 별개 어댑터로 분리
3. `FINAL_RECIPIENT`가 revert 시 tx 전체 revert, 서명 재사용 윈도우가 열림 → EXPIRES_AT 짧게 운영

자세한 설계 근거는 [`../../../docs/extensions/logging-forwarder-rationale.md`](../../../docs/extensions/logging-forwarder-rationale.md), 정식 스펙은 [`../../../spec/extensions/logging-forwarder-v1.md`](../../../spec/extensions/logging-forwarder-v1.md).

## 관련 파일

```
extensions/adapters/logging-forwarder/
├── LoggingForwarder.sol       ← 본 컨트랙트
├── README.md                  ← 본 파일
└── STATUS.md                  ← 감사 상태, 배포 주소

test/extensions/adapters/LoggingForwarder.t.sol
                              ← Unit / Error paths / E2E-with-core
spec/extensions/logging-forwarder-v1.md
                              ← 정식 스펙 (상태·이벤트·불변식)
docs/extensions/logging-forwarder-rationale.md
                              ← 설계 근거 (why 문서)
```
