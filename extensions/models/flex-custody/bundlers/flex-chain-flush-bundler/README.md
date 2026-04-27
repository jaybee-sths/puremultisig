# FlexChainFlushBundler

`FlexFlushBundler`의 multi-adapter 버전. flex vault를 배포하고 `spend(to, ...)`를
실행한 뒤 여러 `flush()` target을 한 트랜잭션 안에서 순서대로 호출한다.

## 플로우

```text
1. create2 -> flex vault
2. vault.spend(to, sigs, proofs)
3. flushTargets[0].flush()
4. flushTargets[1].flush()
5. ...
```

`to`는 flex intent digest에 바인딩된다. `flushTargets`는 digest에 포함되지 않으므로,
adapter graph와 flush 순서는 호출자와 off-chain toolchain이 검증해야 한다.

## 사용 예

```solidity
address[] memory targets = new address[](2);
targets[0] = address(fixedSplitter); // to와 일치하는 upstream adapter
targets[1] = address(splitter);      // downstream adapter

bundler.deployAndSpendThenFlushChain(salt, initCode, address(fixedSplitter), sigs, proofs, targets);
```

## 인터페이스

```solidity
interface IFlushable {
    function flush() external;
}

error DeployFailed();
error EmptyFlushTargets();

function deployAndSpendThenFlushChain(
    bytes32 salt,
    bytes calldata initCode,
    address to,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address[] calldata flushTargets
) external returns (address vault);
```

## 제한

- 자금은 예측 주소에 사전 펀딩되어야 한다.
- 순서는 upstream -> downstream이어야 한다.
- flush 실패 시 전체 tx revert.
- 비-어댑터 수령자라면 `FlexBundlerHelper` 또는 `FlexFlushBundler`로 충분하다.

## 테스트

```bash
forge test --match-path "test/extensions/bundlers/FlexChainFlushBundler.t.sol" -vv
```

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
