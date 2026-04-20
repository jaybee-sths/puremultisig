# PureMultisig Specification v1

> ERC20 환경에서 비트코인 P2SH m-of-n 멀티시그의 본질적 성질을 가장 순수하게 구현하는 스마트컨트랙트 명세.
>
> 공동 저술: host (sections 1–4), collaborator (sections 5–8, appendices).
> 버전: v1 (final merge).

## 목차
1. Purity Properties (S1–S6)
2. Invariants (I1–I6)
3. Alternative A Definitive Design — EphemeralMultisigSpend
4. Factory Design (View-Only Library)
5. Threat Model
6. L2 Compatibility Matrix
7. Suitability Matrix
8. Future Research
- Appendix A. Glossary
- Appendix B. Versioning Policy

---

## 1. Purity Properties (S1–S6)

본 명세는 비트코인 멀티시그의 본질을 아래 6가지 성질로 정의한다. 모든 설계 결정은 이 성질들에 비추어 평가된다.

### S1. Statelessness
**정의**: 컨트랙트는 필요 최소한의 mutable state만 보유한다. 검증에 필요한 모든 정보는 트랜잭션 입력과 immutable 값에서 유도된다.

**비트코인 대응**: UTXO 검증은 scriptSig + scriptPubKey로 자기완결. 스크립트는 전역 상태를 참조하지 않음.

**EVM 양보점**: ERC20 계정 모델에서 replay 방지는 필연적이므로 **일회용 컨트랙트의 주소 유일성**(CREATE2 + EIP-6780 selfdestruct)으로 mutable state를 0으로 수렴시킨다.

### S2. No Admin / Immutable
**정의**: 오너·업그레이드·일시정지·관리자 역할이 존재하지 않는다. 배포 후 규칙은 불변.

**비트코인 대응**: redeemScript는 수정 불가. 결정된 멀티시그 조건은 영구.

**EVM 구현**: `constructor` 외 모든 상태 변경 진입점 제거. `delegatecall` 금지. Proxy pattern 없음.

### S3. Threshold on Signatures Only
**정의**: 자산 이동 권한은 오직 **m개의 유효한 서명**으로 결정된다. 역할·권한 계층·우선순위 없음.

**비트코인 대응**: OP_CHECKMULTISIG는 m개의 서명 존재만 검증.

**EVM 구현**: `execute`/`spend` 함수는 서명 검증 이외의 권한 경로를 갖지 않는다. emergency withdraw, admin override 등 없음.

### S4. Signatures Bind the Message
**정의**: 서명은 실행될 의도(intent) 전체에 구조적으로 결합된다. 특정 컨트랙트·체인·만료시간·수취인·금액에 모두 바인딩.

**비트코인 대응**: sighash가 트랜잭션의 모든 필수 필드를 포함하여 서명됨.

**EVM 구현**: EIP-712 Typed Structured Data + `DOMAIN_SEPARATOR`(chainId + verifyingContract 포함). replay와 cross-chain attack 동시 방지. **Intent typehash는 금고 설정(`signersRoot`, `threshold`)도 포함하여 signer set 변경 = 다른 intent임을 암묵 보장** — 서명자 리스트 조작 공격 벡터 자체를 서명 범위 밖으로 밀어냄.

### S5. No On-Chain Coordination
**정의**: 서명 수집·중간 상태·승인 플로우는 off-chain에서 완결된다. 체인은 최종 검증·실행만 수행.

**비트코인 대응**: PSBT(BIP-174) 등 off-chain 워크플로. 온체인에는 최종 완성된 트랜잭션만 제출.

**EVM 구현**: 본 명세는 on-chain proposal·approval·execution 3단계를 **의도적으로 거부**한다(Gnosis Safe 계열 스마트월렛의 핵심 차별점). 단일 `spend` 호출이 서명 수집 완료를 전제로 실행.

### S6. Equal Peers
**정의**: 모든 서명자는 대칭적 역할을 가진다. proposer, executor, admin 구분 없음.

**비트코인 대응**: P2SH redeemScript의 공개키 목록은 평등하게 나열된다.

**EVM 구현**: `SIGNERS_ROOT`에 대한 Merkle proof 검증은 모든 서명자에게 균일하게 적용. 누구든 `spend`를 호출할 수 있다(relayer는 별도 신뢰 주체가 아님).

---

## 2. Invariants (I1–I6)

설계를 S1–S6에 정합적으로 유지하기 위한 강제 조건.

### 코드 수준 불변식 (opcode 단위 검증 가능)

**I1 — No delegatecall**: 컨트랙트 바이트코드에 `DELEGATECALL` opcode가 등장하지 않는다. 프록시 기반 코드 주입 벡터 차단.

**I2 — No arbitrary call target**: 외부 call의 목적지는 생성자에서 확정된 `TO` 주소로만 한정된다. arbitrary contract call 경로 0.

**I3 — No external dependency in decision path**: 판정 로직에서 Chainlink 등 외부 오라클, 다른 컨트랙트의 view 함수 등 외부 상태를 참조하지 않는다. 실행 판정의 모든 입력은 트랜잭션 calldata와 immutable 상수에서만 유도.

### 프로세스 수준 불변식 (문서·배포 검증)

**I4 — Reproducible bytecode**: 배포 바이트코드는 공개된 소스코드로부터 결정론적으로 재현 가능해야 한다. S2 불변성을 사용자가 **독립 검증 가능**하게 만드는 전제. CREATE2 주소 예측의 신뢰성도 이에 의존. 실천 수준 요건: Foundry 기준 `forge build --sizes` 출력, compiler version, optimizer settings, metadata hash를 release notes에 명시. 사용자는 배포 주소의 extcodehash를 동일 빌드 산출물과 대조 가능해야 함.

**I5 — No reentrancy surface**: `spend` 함수는 선형 실행 모델을 따른다: 서명 검증 → 단일 transfer → selfdestruct. transfer 이후 storage 쓰기 없음, 외부 call 이후 조건 분기 없음. 비트코인 script의 선형 실행과 의미적 등가.

**I6 — Fixed cryptographic suite**: 본 컨트랙트는 **secp256k1 ECDSA + Keccak-256**에 hard-bind 되어 있다. post-quantum 전환 등 암호 스킴 교체는 **본 컨트랙트를 대체하는 새 시리즈 배포**로만 수행되며, 본 시리즈는 불변. 문서와 소스 주석에 명시.

---

## 3. Alternative A Definitive Design — EphemeralMultisigSpend

본 명세가 채택하는 설계. 비트코인 UTXO의 'spend once' 성질을 CREATE2 주소 유일성으로 직접 이식.

### 3.1 Contract

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title EphemeralMultisigSpend
/// @notice 일회성 m-of-n 서명 금고. 배포 → 실행 → 자기 소멸.
/// @dev CRYPTOGRAPHIC COMMITMENT: secp256k1 ECDSA + Keccak-256. Non-upgradeable.
contract EphemeralMultisigSpend {
    // Immutables — 배포 시점 확정
    address public immutable TOKEN;          // address(0) = ETH
    address public immutable TO;
    uint256 public immutable AMOUNT;
    uint256 public immutable EXPIRES_AT;
    bytes32 public immutable SIGNERS_ROOT;   // Merkle root of signer addresses
    uint256 public immutable THRESHOLD;      // m
    bytes32 public immutable DOMAIN_SEPARATOR;

    bytes32 constant INTENT_TYPEHASH = keccak256(
        "Intent(address token,address to,uint256 amount,uint256 expiresAt,bytes32 signersRoot,uint256 threshold)"
    );

    error Expired();
    error BadThresholdArgs();
    error NotSorted();
    error BadProof();
    error TransferFailed();

    constructor(
        address token, address to, uint256 amount,
        uint256 expiresAt, bytes32 signersRoot, uint256 threshold
    ) {
        if (threshold == 0) revert BadThresholdArgs();
        TOKEN = token;
        TO = to;
        AMOUNT = amount;
        EXPIRES_AT = expiresAt;
        SIGNERS_ROOT = signersRoot;
        THRESHOLD = threshold;
        DOMAIN_SEPARATOR = keccak256(abi.encode(
            keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
            keccak256("PureMultisig"),
            keccak256("1"),
            block.chainid,
            address(this)
        ));
    }

    /// @notice 단 한 번 실행. 성공 시 동일 tx 내 자기 소멸 (EIP-6780).
    function spend(bytes[] calldata sigs, bytes32[][] calldata proofs) external {
        if (block.timestamp > EXPIRES_AT) revert Expired();
        if (sigs.length != THRESHOLD) revert BadThresholdArgs();

        bytes32 digest = _digest();

        address prev = address(0);
        for (uint256 i = 0; i < sigs.length; i++) {
            address signer = _recover(digest, sigs[i]);
            if (signer <= prev) revert NotSorted();
            // Double-hash leaf (OZ 2022+ 권장): 내부 node와 leaf 충돌 방어
            bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(signer))));
            if (!_verifyMerkle(proofs[i], SIGNERS_ROOT, leaf)) {
                revert BadProof();
            }
            prev = signer;
        }

        // I5: transfer는 항상 마지막, 이후 state 변경 없음
        if (TOKEN == address(0)) {
            (bool ok, ) = TO.call{value: AMOUNT}("");
            if (!ok) revert TransferFailed();
        } else {
            if (!IERC20(TOKEN).transfer(TO, AMOUNT)) revert TransferFailed();
        }

        // EIP-6780: 동일 tx 내 생성된 컨트랙트만 코드 소멸.
        // Note: selfdestruct는 컨트랙트의 '잔여 ETH'만 TO로 sweep한다.
        //       ERC20 잔액은 이동하지 않으므로 AMOUNT 이외의 ERC20 초과 입금은 영구 손실(N4 참조).
        //       ETH의 경우 AMOUNT 초과 입금분은 이 sweep으로 회수되는 부분 완화 경로.
        selfdestruct(payable(TO));
    }

    function _digest() internal view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(
            INTENT_TYPEHASH, TOKEN, TO, AMOUNT, EXPIRES_AT, SIGNERS_ROOT, THRESHOLD
        ));
        return keccak256(abi.encodePacked(bytes2(0x1901), DOMAIN_SEPARATOR, structHash));
    }

    // _recover, _verifyMerkle: 표준 구현. 구현 상세는 참조 구현 리포지터리 참조.
}
```

### 3.2 UTXO 모델과의 동형성

| 단계 | 비트코인 (UTXO) | PureMultisig (EVM) |
|------|-----------------|---------------------|
| 자산 락 | P2SH 주소로 송금 | CREATE2 예측 주소로 송금 |
| 조건 정의 | redeemScript (off-chain) | initCode (off-chain, salt로 결정) |
| 서명 수집 | 각 서명자가 PSBT에 서명 추가 | 각 서명자가 intent digest에 EIP-712 서명 |
| 실행 | 완성된 트랜잭션 브로드캐스트 | 단일 tx 내 [deploy + spend] 번들 |
| 자산 이동 | UTXO 소각 + output 생성 | selfdestruct + transfer |
| 재사용 방지 | UTXO 소각으로 물리 차단 | CREATE2 주소 유일성 + EIP-6780 |

### 3.3 핵심 설계 선택

- **n-of-m 서명자 집합을 Merkle root로 축약**: 스토리지 1슬롯, off-chain Merkle proof 제출.
- **서명자 strictly ascending 정렬 강제**: O(n) 중복 방지, 보조 자료구조 불필요.
- **nonce counter 부재 (별도 단조 증가 상태 없음)**: Intent의 `salt` 필드가 사용자 지정 non-monotonic nonce로 기능하며, CREATE2 주소 유일성이 replay 방지의 물리적 근거. 별도 시퀀셜 카운터 스토리지 슬롯을 두지 않음.
- **모든 변경점 제거**: upgrade·pause·owner·emergency 0개. S2 엄수.

---

## 4. Factory Design (View-Only Library)

Factory는 stateless library로 제공되며, CREATE2를 **직접 호출하지 않는다**.

### 4.1 Library Interface

```solidity
library PureMultisigFactory {
    function computeInitCode(
        address token, address to, uint256 amount,
        uint256 expiresAt, bytes32 signersRoot, uint256 threshold
    ) internal pure returns (bytes memory) {
        return abi.encodePacked(
            type(EphemeralMultisigSpend).creationCode,
            abi.encode(token, to, amount, expiresAt, signersRoot, threshold)
        );
    }

    function predictAddress(
        address deployer, bytes32 salt, bytes memory initCode
    ) internal pure returns (address) {
        return address(uint160(uint256(keccak256(
            abi.encodePacked(bytes1(0xff), deployer, salt, keccak256(initCode))
        ))));
    }

    function computeSignersRoot(address[] memory sortedSigners)
        internal pure returns (bytes32)
    {
        for (uint256 i = 1; i < sortedSigners.length; i++) {
            require(sortedSigners[i] > sortedSigners[i-1], "NotSorted");
        }
        bytes32[] memory leaves = new bytes32[](sortedSigners.length);
        for (uint256 i = 0; i < sortedSigners.length; i++) {
            // Double-hash leaf (OZ 2022+ 권장, second-preimage 방어)
            leaves[i] = keccak256(bytes.concat(keccak256(abi.encode(sortedSigners[i]))));
        }
        return _merkleRoot(leaves);
    }
}
```

### 4.2 필수 성질

- 오직 `pure` 함수만 제공. storage·state 0.
- CREATE2 opcode 직접 호출 없음. 실제 배포는 사용자/릴레이어 tx bytecode에서 수행.
- immutable library 배포 + Etherscan 검증 + 해시 공개 필수 (I4).
- 공식 배포 주소를 release notes 등에 고정 공개.

### 4.3 deploy-and-spend 실행 패턴 (참조 릴레이어 헬퍼)

EOA는 Solidity 코드를 실행하지 못하므로 배포+spend 원자화는 별도 경로로 달성한다. **핵심 설계와 분리된 stateless 헬퍼**로 제공되며, vault 구현과 결합되지 않는다(S5 준수).

```solidity
/// @notice Stateless bundler helper. vault 로직과 무관한 참조 릴레이어.
contract BundlerHelper {
    function deployAndSpend(
        bytes32 salt,
        bytes calldata initCode,
        bytes[] calldata sigs,
        bytes32[][] calldata proofs
    ) external {
        address vault;
        assembly {
            vault := create2(0, add(initCode, 0x20), mload(initCode), salt)
        }
        require(vault != address(0), "deploy failed");
        EphemeralMultisigSpend(vault).spend(sigs, proofs);
    }
}
```

대안적 실행 경로:
- **(a) BundlerHelper (권장)**: stateless·upgradeable 아님. 참조 구현에 포함되나 core 설계와 분리.
- **(b) ERC-4337 UserOperation**: initCode + callData 분리 필드로 자연 지원. 단, EntryPoint 의존은 S1·S5와 충돌 위험이 있어 PureMultisig 기본 경로 아님.
- **(c) 순차 전송**: deploy tx 1 → spend tx 2. 실패 시 salt 교체로 주소 재사용 가능. 가장 순수하지만 UX 열위.

실패 시 전체 revert(경로 a, b), 주소 재사용 가능(경로 c). 비트코인 "트랜잭션 원자성"과 동형.

---

## 5. Threat Model

### 5.1 PROTECTED AGAINST

| # | Threat | Mechanism |
|---|--------|-----------|
| T1 | Single signer key loss or theft | m-of-n threshold tolerates up to `m-1` compromised keys |
| T2 | Transaction replay (same intent executed twice) | CREATE2 single-use address (vault self-destructs after first `spend`); EVM invariant "no two contracts at same address at same time" guarantees physical non-replayability |
| T3 | Reentrancy on asset transfer | I5: transfer is the final state-changing operation; `selfdestruct` immediately follows; no external call before full validation |
| T4 | Arbitrary call injection / callback hijack, signer list manipulation | I2 (call destination is `immutable TO` fixed at deploy; no user-controlled target) + S4 (intent typehash binds `signersRoot` and `threshold`, so tampering with signer set yields a different digest that cannot pass verification) |
| T5 | Upgrade-based asset theft / logic swap | I1: no `delegatecall`, no proxy pattern, no admin role |
| T6 | Signer list manipulation post-deploy | S2: `SIGNERS_ROOT` is immutable; rotation requires new contract |
| T7 | Intent expiry manipulation | `block.timestamp` is the sole time source; bounded by consensus rules |
| T8 | Duplicate signature (same signer signing twice to pass threshold) | Strictly-ascending signer sort requirement; O(n) duplicate detection without auxiliary set storage |

### 5.2 NOT PROTECTED AGAINST (explicit)

| # | Threat | Rationale for non-protection |
|---|--------|------------------------------|
| N1 | `m` or more signer keys simultaneously compromised | By definition of m-of-n threshold — full asset loss accepted as design parameter |
| N2 | Need to rotate / add / remove signers | S2 forbids mutability; recovery path is "deploy new contract, transfer assets via old contract's `spend`" |
| N3 | Post-quantum cryptographic attack (Shor's) | I6 intentionally commits to secp256k1; post-quantum response = new contract family |
| N4 | User sends funds to wrong CREATE2 address | Mirrors Bitcoin P2SH misaddress loss; mitigation is UX-layer (wallet simulation + factory wrapper), not contract-layer |
| N5 | Collusion among `m` signers | Out of scope for cryptographic protocol; addressable only via signer selection governance |
| N6 | Keccak-256 collision resistance breakdown | Assumption; concurrent Ethereum-wide failure |
| N7 | ecrecover precompile bug / consensus-layer attack | Chain-level assumption; out of scope |
| N8 | Denial-of-service via large Merkle proof (gas grief) | Partial: `THRESHOLD` and `n ≤ 32` bound the worst case; caller pays gas |
| N9 | Off-chain signature collection channel failure | Explicitly out of scope (S5: off-chain coordination is pre-condition, not protocol) |

### 5.3 ASSUMPTIONS

- **EVM execution model**: Cancun+ (EIP-6780 `selfdestruct` semantics required).
- **Cryptographic primitives**: secp256k1 ECDSA hardness; Keccak-256 collision resistance.
- **Off-chain layer**: Signature collection channel and signer identity distribution exist, out-of-scope.
- **Deployment**: Bytecode reproducible from published source (I4); users verify via hash comparison before sending funds.
- **Runtime**: `block.timestamp` monotonic within consensus error window; `expiresAt` allows meaningful margin.

---

## 6. L2 Compatibility Matrix

| Layer | EIP-6780 | CREATE2 | ecrecover | Verdict |
|-------|----------|---------|-----------|---------|
| Ethereum Mainnet (Cancun+) | Native | Native | Native | **Reference** |
| Arbitrum Nitro | Compliant | Native | Native | **Compatible** |
| Optimism Bedrock | Compliant | Native | Native | **Compatible** |
| Base | Compliant | Native | Native | **Compatible** |
| Polygon zkEVM | Compliant | Native | Native | **Compatible**, gas model differs |
| Scroll | Compliant | Native | Native | **Compatible** |
| Linea | Compliant | Native | Native | **Compatible** |
| zkSync Era | **Not supported** (no `selfdestruct`) | Native (EraVM) | Via system contract | **Requires design variant** |
| StarkNet | N/A | N/A | N/A | **Inapplicable** (non-EVM) |

### 6.1 zkSync Era variant

Without `selfdestruct`, single-use enforcement must fall back to an in-contract single-bit guard:

```solidity
bool private _spent; // set true on first spend, prevents replay
```

This variant loses the "physical single-use = UTXO analog" property; purity drops to ~75% of reference. CREATE2 salt uniqueness remains necessary. Documented as known limitation, not preferred path.

### 6.2 Gas model note

On calldata-priced L2s (most optimistic rollups), bundling deploy+spend in a single transaction increases calldata cost because init code must be included. For small transfers this may exceed the economic benefit of purity; for high-value vaults (personal cold-storage-class) overhead is negligible in relative terms.

---

## 7. Suitability Matrix

### 7.1 FIT (recommended use cases)

- Personal 2-of-3 vault (owner + partner + lawyer)
- Small partnership short-lived treasury (3-cofounder startup, pre-Series A)
- Inheritance contract (timelock + 2-of-3 heirs)
- Bitcoin-analog cold-storage for ERC20 / ETH (high-value long-term hold)
- One-shot escrow (real-estate transaction, P2P OTC deal)
- NFT custody (with ERC721 intent type extension — see section 8)

### 7.2 NOT FIT (explicitly out of scope)

| # | Use case | Conflicting invariant |
|---|----------|-----------------------|
| U1 | Large DAO treasury with signer rotation | S2 forbids rotation; n ≤ 32 bound |
| U2 | Active treasury management (staking, LP, yield farming) | I2 forbids arbitrary call target |
| U3 | Social recovery wallet (time-varying signer set) | S2 forbids mutability |
| U4 | Gas-abstraction paymaster integration (ERC-4337) | S1 + S5: nonce delegation breaks statelessness |
| U5 | Multisig as authorized caller for other DeFi protocol | I2: target fixed at deploy |
| U6 | Key rotation upon compromise | S2: "move funds to new vault" is the only recovery path |
| U7 | Scheduled / recurring payments | Per-intent deploy cost dominates for small recurring transfers |

**Design principle**: non-fits above are **not deficiencies**, they define the product boundary. Each would require violating S1–S6 or I1–I6. Use `Gnosis Safe` or equivalent smart-wallet protocols for those scenarios.

---

## 8. Future Research (deferred to v2 or later)

| Area | Question | Open research direction |
|------|----------|--------------------------|
| 8.1 | ERC721 / ERC1155 extension | Define intent type variants per standard; keep single-asset single-intent discipline |
| 8.2 | MuSig2 aggregation for m-of-n | Practical ceremony UX tooling; sub-ceremony failure recovery |
| 8.3 | ZK-compressed m-of-n (Halo2/PLONK) | Fixed-gas verifier (~200–400k gas) vs. prover cost trade-off for m ≥ 10 |
| 8.4 | Post-quantum signer scheme (Dilithium, Falcon) | New contract family; migration path from secp256k1 vault |
| 8.5 | Cross-chain intent proofs | Same Merkle signer root across chains; chain-id binding in domain separator |
| 8.6 | Factory as deterministic CREATE3 variant | CREATE3는 initCode 변경에 강건하지만 salt·deployer 관리 복잡도가 늘어 PureMultisig의 단순성과 상충. 초기 결론: 채택 유보, v2 연구 주제로 기록 |
| 8.7 | Automatic refund upon expiry (purity-violating) | Separate product line; not merged into PureMultisig |
| 8.8 | Formal verification | Certora / Halmos specification of I1–I6; model-checked proof of replay prevention via CREATE2 uniqueness |

### 8.1-Excl. Non-research items (intentional omissions, never to be added)

- Upgradeable storage layout
- Emergency pause / circuit breaker
- Admin role / owner / governance
- Fee mechanism / protocol revenue capture
- Oracle integration
- Cross-contract composability (as caller)

These omissions are **a feature of the PureMultisig product identity**, not a limitation. A contract that adds any of these ceases to be PureMultisig.

---

## Appendix A. Glossary

- **S1–S6**: Purity properties (section 1)
- **I1–I6**: Design invariants (I1–I5 codified in code/spec, I6 documented in source comments + spec)
- **Intent**: Immutable transaction description signed off-chain by ≥ m signers
- **Ephemeral vault**: Single-use CREATE2-deployed contract holding one intent's scope
- **SIGNERS_ROOT**: Merkle root of strictly-ascending signer addresses committed in constructor

## Appendix B. Versioning Policy

- This spec is v1.
- Changes to S1–S6, I1–I6, or section 7.2 require bumping to v2 (breaking change).
- Additions to section 8.x or L2 matrix (section 6) are minor revisions (v1.x).
- Deployed contracts are spec-version pinned; changing spec does not retroactively modify deployed behavior (S2).
