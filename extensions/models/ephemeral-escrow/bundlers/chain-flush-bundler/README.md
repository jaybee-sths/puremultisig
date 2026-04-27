# ChainFlushBundler

`FlushBundler`의 multi-adapter 버전. 사전 펀딩된 ephemeral vault를 배포·spend한 뒤
여러 `flush()` target을 한 트랜잭션 안에서 순서대로 호출한다.

## 플로우

```text
1. create2 -> vault
2. vault.spend(sigs, proofs)
3. flushTargets[0].flush()
4. flushTargets[1].flush()
5. ...
```

Strict mode: 어느 flush라도 revert하면 전체 tx가 revert된다.

## 사용 예

```text
vault -> FixedSplitter
             ├─ buyer
             └─ remainder -> Splitter
                                ├─ platform
                                └─ affiliate
```

이 경우:

```solidity
address[] memory targets = new address[](2);
targets[0] = address(fixedSplitter);
targets[1] = address(splitter);

bundler.deployAndSpendThenFlushChain(salt, initCode, sigs, proofs, targets);
```

순서는 upstream -> downstream이어야 한다. `Splitter`를 먼저 flush하면 아직 잔액이
없으므로 `NoBalance`로 revert한다.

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
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address[] calldata flushTargets
) external returns (address vault);
```

## 핵심 설계 결정

- vault `TO`나 initCode를 파싱하지 않는다. 체인 구성과 순서는 off-chain toolchain 책임.
- `flushTargets.length == 0`은 revert. flush가 필요 없으면 `BundlerHelper`를 쓴다.
- `flushTargets` 중복 검사는 하지 않는다. 중복 호출은 대개 두 번째 flush에서
  `NoBalance`로 revert하며, 이는 호출자 입력 오류로 취급한다.
- 자금 공급 기능 없음. path c 사전 펀딩 전제.

## 테스트

```bash
forge test --match-path "test/extensions/bundlers/ChainFlushBundler.t.sol" -vv
```

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
