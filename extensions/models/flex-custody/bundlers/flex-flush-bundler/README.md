# FlexFlushBundler

> flex 가족의 `deploy + spend(to, …) + adapter.flush`를 한 트랜잭션에 묶는 번들러.
> v1 `FlushBundler`의 flex 대응물.

## 목적

flex vault를 통해 m-of-n 서명이 확정되면 자금이 `to`로 이동하지만, `to`가
FixedSplitter / Splitter / LoggingForwarder 같은 ERC20 pass-through 어댑터이면
vault의 transfer만으로는 어댑터 내부 잔액이 증가할 뿐 실제 분배·이벤트가 일어나지
않는다. `flush()`를 별도 tx로 호출하면 관찰 가능한 중간 상태가 생긴다. 본
번들러는 `deploy + spend + flush`를 한 tx에 원자화해서 그 상태를 없앤다.

## 사용법

```solidity
FlexFlushBundler bundler = new FlexFlushBundler();

// 1. initCode — flex는 to를 포함하지 않음
bytes memory initCode = PureMultisigFlexFactory.computeInitCode(
    token, amount, expiresAt, signersRoot, threshold
);

// 2. 예측 주소로 자금을 먼저 보내둔다 (path c 사전 펀딩)
address predicted = PureMultisigFlexFactory.predictAddress(address(bundler), salt, initCode);
IERC20(token).transfer(predicted, amount);

// 3. to가 결정되면 서명자들이 digest(to 포함)에 EIP-712 서명
//    (to가 변경되면 digest도 바뀌므로 서명 재수집 필요)

// 4. 한 tx로 release + flush
bundler.deployAndSpendThenFlush(salt, initCode, to, sigs, proofs, adapter);
```

## 파라미터

| 이름 | 타입 | 설명 |
|---|---|---|
| `salt` | `bytes32` | CREATE2 salt. 동일 번들러 · 동일 initCode 조합에서 유일해야 함. |
| `initCode` | `bytes` | flex 볼트 배포 바이트코드. `to`를 포함하지 않음. |
| `to` | `address` | 이번 spend의 수령자. vault의 digest에 바인딩되어 있어야 함. |
| `sigs` | `bytes[]` | 서명자 오름차순 정렬된 EIP-712 서명 배열 (`THRESHOLD` 개). |
| `proofs` | `bytes32[][]` | 각 서명자의 Merkle proof. |
| `adapter` | `address` | `flush()`를 호출할 대상. 보통 `to`와 동일. 체이닝 시나리오에서는 다를 수 있음. |

## 제한

- 어댑터가 `flush()` 시그니처를 제공하지 않으면 사용 불가. 비-플러시 수령자
  (예: EOA, 단순 forwarder)면 `FlexBundlerHelper`(`src/vaults/flex/`)만으로 충분.
- 자금은 예측 주소에 **사전 펀딩**되어야 한다. permit 기반 pull 펀딩은 flex
  모델에서 의미 없음(축 1 참조).
- 릴레이어가 `to` 파라미터를 변조해도 vault 내부 서명 검증에서 revert하므로 자금
  탈취 불가.

## 테스트 실행

```bash
forge test --match-path "test/extensions/bundlers/FlexFlushBundler.t.sol" -vv
```

## 관련

- flex 모델 개요: [`../../README.md`](../../README.md)
- flex 볼트: [`../../../../../src/vaults/flex/FlexibleMultisigSpend.sol`](../../../../../src/vaults/flex/FlexibleMultisigSpend.sol)
- 자매 (ephemeral): [`../../../ephemeral-escrow/bundlers/flush-bundler/`](../../../ephemeral-escrow/bundlers/flush-bundler/)
