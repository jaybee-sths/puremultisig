# PermitChainFlushBundler

`PermitFlushBundler`의 multi-adapter 버전. EIP-2612 permit으로 ERC20을 예측 vault
주소로 pull funding한 뒤, ephemeral vault spend와 여러 `flush()` 호출을 한 tx에
원자화한다.

## 플로우

```text
1. permit(owner -> this)
2. transferFrom(owner -> predictedVault)
3. create2 -> vault
4. vault.spend(sigs, proofs)
5. flushTargets[0].flush()
6. flushTargets[1].flush()
7. ...
```

Strict mode: 어느 단계든 실패하면 전체 tx가 revert된다. permit nonce도 함께 롤백된다.

## 사용 예

```text
vault -> FixedSplitter
             ├─ buyer
             └─ remainder -> Splitter
                                ├─ platform
                                └─ affiliate
```

```solidity
address[] memory targets = new address[](2);
targets[0] = address(fixedSplitter);
targets[1] = address(splitter);

bundler.permitDeployAndSpendThenFlushChain(
    permitArgs,
    salt,
    initCode,
    sigs,
    proofs,
    targets
);
```

## 인터페이스

```solidity
struct PermitArgs {
    address token;
    address owner;
    uint256 amount;
    uint256 deadline;
    uint8 v;
    bytes32 r;
    bytes32 s;
}

error DeployFailed();
error TransferFromFailed();
error EmptyFlushTargets();

function permitDeployAndSpendThenFlushChain(
    PermitArgs calldata p,
    bytes32 salt,
    bytes calldata initCode,
    bytes[] calldata sigs,
    bytes32[][] calldata proofs,
    address[] calldata flushTargets
) external returns (address vault);
```

## 핵심 설계 결정

- 상속·래핑 대신 직접 합성. CREATE2 deployer가 본 번들러 주소여야 하기 때문.
- `flushTargets.length == 0`은 revert. flush가 필요 없으면 `PermitBundler`를 쓴다.
- 순서는 upstream -> downstream. 잘못된 순서는 보통 downstream `NoBalance`로 전체 revert.
- permit front-run griefing 완화 포함: `permit()` 실패 시 이미 충분한 allowance가 있으면 계속 진행.

## 테스트

```bash
forge test --match-path "test/extensions/bundlers/PermitChainFlushBundler.t.sol" -vv
```

## Status

- Version: `v0.1.0` (pre-release), Audit: UNAUDITED
