# DepositBundler

`msg.value`로 ETH를 받아 예측 볼트 주소로 forward + deploy + spend를 **한 tx**에 완결. PermitBundler의 ETH 대응 자매.

## 플로우

```
1. predicted = CREATE2Address(this, salt, keccak(initCode))
2. predicted.call{value: msg.value}("")  # 빈 계정 입금
3. create2 → vault
4. vault.spend(sigs, proofs)
```

## 인터페이스

```solidity
error DeployFailed();
error DepositFailed();    // 방어적 — 빈 계정 call은 거의 실패 없음

function depositDeployAndSpend(
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs
) external payable returns (address vault);
```

## 동작 시나리오

- `msg.value == 볼트 AMOUNT`: 정상. TO가 AMOUNT 수령.
- `msg.value > AMOUNT`: 초과분이 **selfdestruct로 TO에 자동 전달** → TO는 `msg.value` 전액 수령. ERC20과 다른 ETH 고유 속성.
- `msg.value < AMOUNT`: 볼트 내부 `call{value: AMOUNT}` 실패 → core의 `TransferFailed` revert.

## 핵심 설계 결정

- **초과 입금 자동 수거**: ETH selfdestruct가 잔여 ETH를 TO로 보내므로 "초과분 락" 리스크가 PermitBundler보다 낮음 (PermitBundler는 ERC20 초과분 락 위험).
- **amount 검증 없음**: B5(initCode 파싱 없음) 유지. 오프체인 책임.
- **`DepositFailed` 방어적**: 빈 계정 call은 거의 실패 안 하지만, 이미 code 있는 주소 선점 시 receive revert 가능 → 에러 경로 명시.

## 불변식

PermitBundler와 동일 B1~B5.

## 제한

- ETH 전용. ERC20 인텐트에 쓰면 볼트 내부 transfer 실패.
- `msg.value < AMOUNT` 시 전체 tx 롤백 → 예측 주소 잔액도 원위치.
- 사용자가 본인 tx로 호출하거나 4337 paymaster 대행.

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
- 테스트: `test/extensions/bundlers/DepositBundler.t.sol` — 6개

## 관련

- `../permit-bundler/` — ERC20 자매
- `../flush-bundler/` — 사전펀딩된 볼트 릴리스
- 향후 `DepositFlushBundler` 가능 (우선순위 낮음 — ETH 어댑터는 receive 자동 분배)
