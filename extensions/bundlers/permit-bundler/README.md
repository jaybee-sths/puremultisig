# PermitBundler

PureMultisig 첫 **번들러** 확장. EIP-2612 `permit` 서명을 사용해서 사용자가 별도 `approve` 또는 선입금 tx를 보내지 않고도 ERC20 인텐트를 **한 트랜잭션**에 완결한다.

> 첫 번들러이자 이후 번들러 확장의 레퍼런스 템플릿. `extensions/adapters/logging-forwarder/`가 어댑터 템플릿인 것과 같은 관계.

## 해결하는 문제

기본 `BundlerHelper` 경로는 ERC20 인텐트에서:

1. 사용자가 예측 주소로 `token.transfer(...)` 또는
2. `token.approve(...)` 후 헬퍼가 `transferFrom(...)`

둘 중 하나를 사용자가 별도 tx로 해야 함. PermitBundler는 `permit` 서명만으로 allowance를 획득 + 즉시 인텐트 완료 → **사용자 tx 0회**.

## 플로우

```
User 서명:
  (A) ERC-2612 permit (owner → PermitBundler, amount, deadline)
  (B) PureMultisig intent (m-of-n 중 본인 몫)

Relayer or anyone 호출:
  PermitBundler.permitDeployAndSpend(permitArgs, salt, initCode, sigs, proofs)
  ├─ token.permit(...)                 // allowance 세팅
  ├─ token.transferFrom(owner, predictedVault, amount)
  ├─ CREATE2 deploy vault
  └─ vault.spend(sigs, proofs)         // 볼트가 TO로 전송 + selfdestruct
```

## 주요 파라미터

```solidity
struct PermitArgs {
    address token;     // EIP-2612 지원 ERC20
    address owner;     // 자금 소유자
    uint256 amount;    // permit value = 볼트 AMOUNT과 정확히 일치해야 함
    uint256 deadline;  // permit 만료
    uint8 v;
    bytes32 r;
    bytes32 s;
}
```

## 사용 시 주의사항

### Amount 일치

`permitArgs.amount`는 반드시 **볼트의 AMOUNT와 동일**해야 함:
- 크면: 초과분이 볼트에 영구 락 (selfdestruct가 ERC20을 수거 못함)
- 작으면: 볼트 spend 시 잔액 부족으로 전체 revert (자금은 예측 주소에 남음)

오프체인 도구가 `initCode` 안의 AMOUNT를 파싱해서 이 값과 맞추는 것이 표준 관례.

### CREATE2 deployer

예측 주소 계산 시 `deployer = PermitBundler` 주소. `BundlerHelper`와 다른 주소이므로 둘을 혼용하지 말 것. 오프체인:
```
predictAddress(permitBundler, salt, initCode)
```

### 실패 시 nonce 롤백

permit이 성공한 뒤 이후 단계에서 revert하면 **permit nonce까지 롤백**됨(EVM atomic tx). 사용자는 **같은 서명**으로 재시도 가능.

## 지원 토큰

- ✅ EIP-2612 표준 permit 구현
  - DAI, USDC (일부 네트워크), 대부분의 신규 ERC20
- ❌ Legacy USDT (permit 미구현)
- ❌ permit 포함해 revert하는 비표준 토큰

## 제한

- ERC20 경로 전용 (ETH는 permit 개념이 없음 → `DepositBundler` 등 별도)
- 토큰 컨트랙트가 EIP-2612 DOMAIN_SEPARATOR / PERMIT_TYPEHASH 표준을 따라야 함
- permit과 intent는 **별개 서명** — 사용자가 2개 서명을 생성해야 함(같은 UI에서 두 번 서명 프롬프트)

## 관련 파일

```
extensions/bundlers/permit-bundler/
├── PermitBundler.sol                         ← 본 컨트랙트
├── README.md                                 ← 본 파일
└── STATUS.md                                 ← 감사 상태

test/extensions/bundlers/PermitBundler.t.sol  ← 8 tests
test/helpers/ERC20PermitMock.sol              ← EIP-2612 지원 mock (SHARED)
spec/extensions/permit-bundler-v1.md          ← 정식 스펙
docs/extensions/permit-bundler-rationale.md   ← 설계 근거
```
