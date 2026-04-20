# PureMultisig Specification v1 — Sections 1~4 (Draft)

> ERC20 환경에서 비트코인 P2SH m-of-n 멀티시그의 본질적 성질을 가장 순수하게 구현하는 스마트컨트랙트 명세.
>
> 본 문서는 공동 저술되며, 섹션 5~8은 별도 초안으로 병합 예정.

---

## 1. 순수성 성질 (Purity Properties S1~S6)

본 명세는 비트코인 멀티시그의 본질을 아래 6가지 성질로 정의한다. 모든 설계 결정은 이 성질들에 비추어 평가된다.

### S1. Statelessness (상태 최소화)
**정의**: 컨트랙트는 필요 최소한의 mutable state만 보유한다. 검증에 필요한 모든 정보는 트랜잭션 입력과 immutable 값에서 유도된다.

**비트코인 대응**: UTXO 검증은 scriptSig + scriptPubKey로 자기완결. 스크립트는 전역 상태를 참조하지 않음.

**EVM 양보점**: ERC20 계정 모델에서 replay 방지는 필연적이므로 **일회용 컨트랙트의 주소 유일성**(CREATE2 + EIP-6780 selfdestruct)으로 mutable state를 0으로 수렴시킨다.

### S2. No Admin / Immutable
**정의**: 오너·업그레이드·일시정지·관리자 역할이 존재하지 않는다. 배포 후 규칙은 불변.

**비트코인 대응**: redeemScript는 수정 불가. 한번 결정된 멀티시그 조건은 영구.

**EVM 구현**: `constructor` 외 모든 상태 변경 진입점 제거. `delegatecall` 금지. Proxy pattern 없음.

### S3. Threshold on Signatures Only
**정의**: 자산 이동 권한은 오직 **m개의 유효한 서명**으로 결정된다. 역할·권한 계층·우선순위 없음.

**비트코인 대응**: OP_CHECKMULTISIG는 m개의 서명 존재만 검증.

**EVM 구현**: `execute` 함수는 서명 검증 이외의 권한 경로를 갖지 않는다. emergency withdraw, admin override 등 없음.

### S4. Signatures Bind the Message
**정의**: 서명은 실행될 의도(intent) 전체에 구조적으로 결합된다. 특정 컨트랙트·체인·만료시간·수취인·금액에 모두 바인딩.

**비트코인 대응**: sighash가 트랜잭션의 모든 필수 필드를 포함하여 서명됨.

**EVM 구현**: EIP-712 Typed Structured Data + `DOMAIN_SEPARATOR`(chainId + verifyingContract 포함). replay와 cross-chain attack 동시 방지.

### S5. No On-Chain Coordination
**정의**: 서명 수집·중간 상태·승인 플로우는 off-chain에서 완결된다. 체인은 최종 검증·실행만 수행.

**비트코인 대응**: PSBT(BIP-174) 등 off-chain 워크플로. 온체인에는 최종 완성된 트랜잭션만 제출.

**EVM 구현**: 본 명세는 on-chain proposal·approval·execution 3단계를 거부한다. 단일 `spend` 호출이 서명 수집 완료를 전제로 실행.

### S6. Equal Peers
**정의**: 모든 서명자는 대칭적 역할을 가진다. proposer, executor, admin 구분 없음.

**비트코인 대응**: P2SH redeemScript의 공개키 목록은 평등하게 나열된다.

**EVM 구현**: `SIGNERS_ROOT`에 대한 Merkle proof 검증은 모든 서명자에게 균일하게 적용. 누구든 `spend`를 호출할 수 있다(relayer는 별도 신뢰 주체가 아님).

---

## 2. 불변식 (Invariants I1~I6)

설계를 S1~S6에 정합적으로 유지하기 위한 강제 조건.

### 코드 수준 불변식 (opcode 단위 검증 가능)

**I1 — No delegatecall**
컨트랙트 바이트코드에 `DELEGATECALL` opcode가 등장하지 않는다. 프록시 기반 코드 주입 벡터 차단.

**I2 — No arbitrary call target**
외부 call의 목적지는 생성자에서 확정된 `TO` 주소로만 한정된다. arbitrary contract call 경로 0.

**I3 — No external dependency in decision path**
판정 로직에서 Chainlink 등 외부 오라클, 다른 컨트랙트의 view 함수 등 외부 상태를 참조하지 않는다. 실행 판정의 모든 입력은 트랜잭션 calldata와 immutable 상수에서만 유도.

### 프로세스 수준 불변식 (문서·배포 검증)

**I4 — Reproducible bytecode**
배포 바이트코드는 공개된 소스코드로부터 결정론적으로 재현 가능해야 한다. 이는 S2 불변성을 사용자가 **독립 검증 가능**하게 만드는 전제. CREATE2 주소 예측의 신뢰성도 이에 의존.

**I5 — No reentrancy surface**
`spend` 함수는 선형 실행 모델을 따른다: 서명 검증 → 단일 transfer → selfdestruct. transfer 이후 storage 쓰기 없음, 외부 call 이후 조건 분기 없음. 비트코인 script의 선형 실행과 의미적 등가.

**I6 — Fixed cryptographic suite**
본 컨트랙트는 **secp256k1 ECDSA + Keccak-256**에 hard-bind 되어 있다. post-quantum 전환 등 암호 스킴 교체는 **본 컨트랙트를 대체하는 새 시리즈 배포**로만 수행되며, 본 시리즈는 불변. 문서와 소스 주석에 명시.

---

## 3. 대안 A (Stateless Vault + Ephemeral CREATE2) 확정 설계

본 명세가 채택하는 설계 대안 A의 완성된 형태. 비트코인 UTXO의 'spend once' 성질을 CREATE2 주소 유일성으로 직접 이식한다.

### 3.1 EphemeralMultisigSpend 컨트랙트

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title EphemeralMultisigSpend
/// @notice 일회성 m-of-n 서명 금고. 배포 → 실행 → 자기 소멸.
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
            if (!_verifyMerkle(proofs[i], SIGNERS_ROOT, keccak256(abi.encode(signer)))) {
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
        // 잔여 ETH·토큰은 TO로 이동(ETH는 selfdestruct 자동, 토큰은 사전 transfer).
        selfdestruct(payable(TO));
    }

    function _digest() internal view returns (bytes32) {
        bytes32 structHash = keccak256(abi.encode(
            INTENT_TYPEHASH, TOKEN, TO, AMOUNT, EXPIRES_AT, SIGNERS_ROOT, THRESHOLD
        ));
        return keccak256(abi.encodePacked(bytes2(0x1901), DOMAIN_SEPARATOR, structHash));
    }

    // _recover: ecrecover 래퍼. v/r/s 파싱, invalid 시 revert.
    // _verifyMerkle: OpenZeppelin MerkleProof.verify 동등 구현.
    // 상세 구현은 부록 A 참조.
}
```

### 3.2 실행 흐름 (UTXO 모델과의 동형성)

| 단계 | 비트코인 (UTXO) | PureMultisig (EVM) |
|------|-----------------|---------------------|
| 자산 락 | P2SH 주소로 송금 | CREATE2 예측 주소로 송금 |
| 조건 정의 | redeemScript (off-chain) | initCode (off-chain, salt로 결정) |
| 서명 수집 | 각 서명자가 PSBT에 서명 추가 | 각 서명자가 intent digest에 EIP-712 서명 |
| 실행 | 완성된 트랜잭션 브로드캐스트 | 단일 tx 내 [deploy + spend] 번들 |
| 자산 이동 | UTXO 소각 + output 생성 | selfdestruct + transfer |
| 재사용 방지 | UTXO 소각으로 물리 차단 | CREATE2 주소 유일성 + EIP-6780 |

### 3.3 핵심 설계 선택 요약

- **n-of-m 서명자 집합을 Merkle root로 축약**: 스토리지 1슬롯, off-chain Merkle proof 제출. P2SH가 redeemScript에 공개키를 나열하는 것의 Ethereum 변형.
- **서명자 strictly ascending 정렬 강제**: O(n) 중복 방지, set 자료구조 불필요. Bitcoin OP_CHECKMULTISIG 순서 요구와 동일 기법.
- **nonce 부재**: intent hash 자체가 컨트랙트 주소를 결정하므로 별도 nonce 카운터 없음. 주소 유일성이 replay 방지.
- **모든 변경점 제거**: upgrade·pause·owner·emergency 0개. S2 엄수.

---

## 4. Factory 설계 (View-Only Library)

배포 도구는 stateless library로 제공되며, CREATE2를 **직접 호출하지 않는다**. Factory가 상태·권한을 보유하면 S1·S2 침해 경로가 열리므로 엄격히 계산 도우미로만 작동.

### 4.1 PureMultisigFactory 라이브러리

```solidity
library PureMultisigFactory {
    /// @notice 배포 bytecode를 결정론적으로 구성.
    function computeInitCode(
        address token, address to, uint256 amount,
        uint256 expiresAt, bytes32 signersRoot, uint256 threshold
    ) internal pure returns (bytes memory) {
        return abi.encodePacked(
            type(EphemeralMultisigSpend).creationCode,
            abi.encode(token, to, amount, expiresAt, signersRoot, threshold)
        );
    }

    /// @notice CREATE2 주소 예측 (deployer는 release에 공개된 fixed address).
    function predictAddress(
        address deployer, bytes32 salt, bytes memory initCode
    ) internal pure returns (address) {
        return address(uint160(uint256(keccak256(
            abi.encodePacked(bytes1(0xff), deployer, salt, keccak256(initCode))
        ))));
    }

    /// @notice Signer 주소 배열에서 Merkle root 계산 (strictly ascending 필수).
    function computeSignersRoot(address[] memory sortedSigners)
        internal pure returns (bytes32)
    {
        // 사전 정렬 검증
        for (uint256 i = 1; i < sortedSigners.length; i++) {
            require(sortedSigners[i] > sortedSigners[i-1], "NotSorted");
        }
        bytes32[] memory leaves = new bytes32[](sortedSigners.length);
        for (uint256 i = 0; i < sortedSigners.length; i++) {
            leaves[i] = keccak256(abi.encode(sortedSigners[i]));
        }
        return _merkleRoot(leaves); // 표준 Merkle tree 구성
    }
}
```

### 4.2 Factory가 갖추어야 할 성질

- **오직 `pure` 함수만 제공**. storage 접근·state 변경 0.
- **CREATE2 opcode 직접 호출 없음**. 실제 배포는 릴레이어 또는 사용자의 EOA 트랜잭션 bytecode에서 수행.
- **immutable library로 배포**. Etherscan 검증과 배포 bytecode 해시 공개 필수(I4 실천).
- **주소 고정 공개**. 공식 배포 주소를 release notes·npm package·GitHub release에 명시하여 악성 factory 위조 방지.

### 4.3 deploy-and-spend 번들 실행 패턴

사용자·릴레이어가 단일 트랜잭션 내에서 두 연산을 묶어 실행:

```solidity
// Pseudo-code: 릴레이어 EOA의 tx data
// 1) CREATE2 배포
address vault = address(new EphemeralMultisigSpend{salt: INTENT_SALT}(
    token, to, amount, expiresAt, signersRoot, threshold
));
// 2) spend 호출
EphemeralMultisigSpend(vault).spend(sigs, proofs);
// 실패 시 전체 revert, 주소 재사용 가능
```

이 패턴은 비트코인의 "트랜잭션이 성공 또는 완전 무효" 원자성과 동형이다. 부분 실패 상태가 존재할 수 없다.

---

## (섹션 5~8은 partner가 작성하여 병합)

- 5. Threat Model (PROTECTED / NOT PROTECTED / ASSUMPTIONS)
- 6. L2 Compatibility Matrix
- 7. Use-Case Suitability (적합/부적합)
- 8. Future Research (post-quantum, ZK compression, MuSig2 ceremony UX)
