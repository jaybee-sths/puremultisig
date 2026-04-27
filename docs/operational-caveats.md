# PureMultisig — Operational Caveats

> Stage 0 기준 운영 주의사항 모음.
>
> 이 문서는 감사 리포트가 아니다. 코어 설계가 의도한 경계와, 제품/SDK/릴레이어가
> 반드시 책임져야 하는 전제를 한 곳에 모아 둔다.

---

## 1. EIP-6780과 single-use 의미

PureMultisig의 핵심 문장은 "CREATE2 vault는 spend 후 selfdestruct되어 single-use"다.
다만 Cancun 이후 EIP-6780에서 `selfdestruct`는 실행 경로에 따라 의미가 달라진다.

| 실행 경로 | 설명 | single-use 성질 |
|---|---|---|
| canonical path | 같은 tx 안에서 `deploy + spend` 실행 (`BundlerHelper`, `FlushBundler`, `PermitBundler`, `FlexBundlerHelper` 등) | 코드가 삭제되어 같은 CREATE2 주소 재사용 불가. 의도한 single-use 성질 성립 |
| sequential path | tx1에서 vault deploy, tx2에서 `spend` 실행 | `selfdestruct`가 잔여 ETH는 보낼 수 있지만 코드 삭제를 보장하지 않음. 같은 서명이 만료 전 재사용될 수 있음 |

따라서 제품/운영 문맥에서 "single-use"라고 말할 때는 다음처럼 해석해야 한다.

```text
deploy + spend가 같은 트랜잭션에 묶인 canonical path 기준 single-use
```

### 운영 규칙

- 프로덕션 기본 경로는 bundler 또는 ERC-4337 initCode처럼 `deploy + spend`를 같은 tx에 묶는 경로로 제한한다.
- sequential path를 열어둘 경우 `EXPIRES_AT`을 짧게 두고, spend 이후 같은 vault 주소로 재펀딩되지 않도록 모니터링한다.
- 이미 deploy된 vault에 다시 자금을 보내는 UX는 기본적으로 금지한다.
- README/spec에서 "single-use"를 설명할 때는 EIP-6780 전제와 canonical path 조건을 같이 적는다.

---

## 2. flex 구현 상태와 문서 동기화

flex 가족은 현재 구현되어 있다.

```text
src/vaults/flex/FlexibleMultisigSpend.sol
src/vaults/flex/FlexFactory.sol
src/vaults/flex/FlexBundlerHelper.sol
```

따라서 문서에서 flex를 "미구현", "작성 예정", `families/flex/...` 경로로 설명하면
현재 레포 상태와 어긋난다. flex 관련 문서는 아래 기준으로 맞춘다.

- 구현 경로: `src/vaults/flex/`
- 스펙: `spec/v2.md`
- 인터페이스: `src/interfaces/IFlexMultisigVault.sol`
- 모델: `extensions/models/flex-custody/`

문서 stale 자체는 온체인 취약점이 아니지만, SDK 작성자와 감사자가 잘못된 구현 상태를
전제로 분석할 수 있으므로 Stage 0에서도 바로 고치는 편이 낫다.

---

## 3. signer/proof 크기 상한은 코드가 아니라 운영 정책

스펙은 gas griefing을 설명하며 `n <= 32` 같은 bounded signer set을 전제로 한다.
하지만 vault 코드는 signer 수나 proof 길이에 상한을 두지 않는다. 현재 온체인 검사는
아래 정도만 수행한다.

```text
threshold != 0
sigs.length == threshold
proofs.length == threshold
signer addresses strictly ascending
each recovered signer has a valid Merkle proof
```

이는 의도적으로 단순한 코어를 유지하기 위한 선택이다. 그러나 off-chain toolchain이
상한을 검증하지 않으면 실행 불가능하거나 과도하게 비싼 intent를 만들 수 있다.

### 권장 off-chain 정책

- `signers.length <= 32`
- `1 <= threshold <= signers.length`
- `threshold <= 32`
- 각 signer proof 길이가 signer set 크기에서 기대되는 Merkle depth 범위 안에 있는지 확인
- calldata/gas estimate가 product policy를 넘으면 intent 생성을 거절

이 문제는 일반적으로 자금 탈취 취약점은 아니다. 다만 잘못 만든 vault가 spend 불가능해지는
운영 리스크가 된다.

---

## 4. invariant 테스트 범위

현재 invariant 테스트는 v1 core의 principal hazard를 우선 검증한다.

```text
EphemeralMultisigSpend creation/runtime bytecode에 DELEGATECALL 없음
BundlerHelper creation/runtime bytecode에 DELEGATECALL 없음
```

이는 v1 core 검증으로는 의미가 있지만, 문서가 말하는 "가족 공통 불변식" 전체를
기계적으로 보장한다고 보기는 아직 좁다.

### 확장 권장 범위

감사/배포 준비 단계에서는 opcode/static invariant scan을 아래로 넓힌다.

- `FlexibleMultisigSpend`
- `FlexBundlerHelper`
- extension bundlers: `FlushBundler`, `ChainFlushBundler`, `DepositBundler`,
  `PermitBundler`, `PermitFlushBundler`, `FlexFlushBundler`
- adapters: `LoggingForwarder`, `Splitter`, `FixedSplitter`

Paymaster는 ERC-4337 `BasePaymaster` 상속과 EntryPoint 연동이 있으므로 core vault와
동일한 invariant로 단순 분류하지 말고 별도 policy test로 다룬다.

---

## 5. 비표준 ERC20 (USDT-류) 호환 한계

코어 vault는 ERC20 자산 이체에 다음 패턴을 사용한다.

```solidity
if (!IERC20Minimal(TOKEN).transfer(TO, AMOUNT)) revert TransferFailed();
```

`IERC20Minimal.transfer`는 `returns (bool)`로 선언되어 있어 Solidity ABI 디코더가
**32바이트 returndata를 요구**한다. 그러나 USDT(메인넷 등)처럼 표준을 어긋나
*아무것도 반환하지 않는* ERC20은 returndata 0바이트로 디코딩 단계에서 revert한다.

영향 범위:

| 컨트랙트 | 영향 |
|---|---|
| `EphemeralMultisigSpend` (ERC20 path) | 비호환 토큰 spend 시 `TransferFailed` 이전 디코딩 단계에서 revert |
| `FlexibleMultisigSpend` (ERC20 path) | 동일 |
| `PermitBundler`·`PermitFlushBundler` (transferFrom) | EIP-2612 permit이 표준 토큰에만 있어 실제 영향 작음 |
| `Splitter`·`FixedSplitter`·`LoggingForwarder` (ERC20 flush) | README에 이미 명시 |

### 운영 정책

- 코어 시리즈는 **표준 준수 ERC20 한정**. USDC·DAI·WETH 등은 호환, 메인넷 USDT는 비호환.
- 관리자가 USDT-류 자산을 다루려면 SafeERC20 대응 wrapper를 별도 어댑터/번들러로
  도입해야 함. 코어를 patching하는 경로는 Stage 0 범위 외.
- SDK는 토큰 컨트랙트의 `transfer`/`transferFrom` ABI를 사전 검사해
  reverts/decode 실패가 예상되는 토큰을 intent 생성 단계에서 거절.

이는 자금 탈취 취약점이 아니다. 그러나 잘못 만든 vault가 spend 불가능해지면
사전 펀딩된 자금이 영구 락될 수 있어 §6의 footgun과 같은 카테고리로 다룬다.

---

## 6. EIP-2612 permit 프론트러닝 griefing

`PermitBundler`와 `PermitFlushBundler`는 진입 함수 초반에 토큰의 `permit()`을
호출해 allowance를 만든다.

```solidity
try IERC20Permit(p.token).permit(p.owner, address(this), p.amount, p.deadline, p.v, p.r, p.s) {
    return;
} catch (bytes memory reason) {
    if (IERC20Permit(p.token).allowance(p.owner, address(this)) >= p.amount) {
        return;
    }
    // otherwise rethrow original token revert reason
}
```

mempool에서 본 번들러 호출을 관찰한 공격자는 동일한 permit 서명을 추출해
**토큰 컨트랙트에 직접** `permit()`을 먼저 호출할 수 있다. 그 결과:

1. 공격자의 직접 호출이 owner의 nonce를 소모 (allowance는 어차피 bundler 주소로 설정됨)
2. 사용자의 번들러 tx가 `permit()` 재호출 단계에서 nonce 불일치를 관찰
3. 번들러가 이미 생긴 allowance를 확인하고 충분하면 계속 진행

이 완화 전에는 자금 탈취가 아니라 거의 무료로 반복 가능한 DoS였다. 현재 구현은
spender가 번들러 자신인 표준 EIP-2612 경로에서 이 griefing을 체인 레벨로 완화한다.
allowance가 부족하면 기존 permit 실패 reason을 그대로 재전파한다.

### 남은 운영 권장

- 가능하면 SDK가 번들러 tx를 *프라이빗 멤풀(MEV-safe relay)*로 전송한다. 이 완화는
  nonce griefing을 막지만 일반적인 mempool 관찰·실패 유도 리스크를 모두 제거하지는 않는다.
- SDK는 여전히 `p.amount`, `p.token`, `owner`, `spender == bundler`, `deadline`을
  initCode와 대조해야 한다(§8).

---

## 7. 코어 방어적 가드 (생성자·spend 진입)

`EphemeralMultisigSpend`와 `FlexibleMultisigSpend`는 비가역적 fund-lock·burn을
**코어에서 즉시 차단**하는 가드를 둔다. 본 가드는 보안 불변식(I1–I6)이나
순수성(S1–S6)과 별개의 *방어적 precondition*이다.

| 위치 | 가족 | 가드 | 동기 |
|---|---|---|---|
| constructor | ephemeral | `Expired` (`expiresAt < block.timestamp`) | 과거 시각 배포 → spend 영구 revert → 사전 펀딩 자금 영구 락 |
| constructor | ephemeral | `BadTo` (`to == address(0)`) | TO immutable. 0번지 배포 시 모든 ETH가 0번지 burn, ERC20은 토큰별 reverts/burns |
| constructor | flex | `Expired` (`expiresAt != 0 && expiresAt < block.timestamp`) | 같은 동기. 단 F3 (`expiresAt == 0` = never expires) 보존 |
| spend(to,…) | flex | `BadTo` (`to == address(0)`) | runtime-bound `to`. 0번지 입력은 거의 항상 SDK 버그. 서명 검증 이전 fail-fast |

경계 `expiresAt == block.timestamp`은 spend-time strict `>` 비교와 호환되므로
deploy 블록 내 spend가 가능 → **양쪽 가족 모두 허용**.

`expiresAt == 0`의 의미는 가족별로 다르다 (spec/v1.md §3.4, spec/v2.md §3.5,
F3 참조):
- ephemeral: 즉시 expired (단명 가족, 무한 유효 의미 없음)
- flex: 무한 유효 (custody 가족, heir vault·장기 DAO 시나리오)

---

## 8. Permit 계열의 initCode 검증 책임

`PermitBundler`와 `PermitFlushBundler`는 의도적으로 `initCode`를 파싱하지 않는다.
번들러가 initCode 내부의 constructor args를 해석하기 시작하면 특정 vault 구현에 강하게
결합되고, "얇은 pre-hook"이라는 확장 경계가 흐려지기 때문이다.

대신 SDK/백엔드/릴레이어가 아래 조건을 강하게 검증해야 한다.

| 조건 | 틀리면 생기는 문제 |
|---|---|
| `p.token == vault TOKEN` | 다른 토큰 permit/transferFrom을 실행해 spend 실패 또는 자금 락 |
| `p.amount == vault AMOUNT` | 초과분 ERC20이 vault 주소에 락되거나, 부족해서 spend revert |
| `predicted == CREATE2(bundlerAddress, salt, initCode)` | EIP-712 `verifyingContract` 불일치로 signature 검증 실패 |
| 실행에 쓰는 bundler 주소 == 예측에 쓴 deployer 주소 | `PermitBundler`와 `PermitFlushBundler`는 서로 다른 vault 주소를 만든다 |
| flush 경로에서 `adapter == vault TO` 또는 명시한 downstream flush target | 잘못된 adapter를 flush하면 `NoBalance` 등으로 전체 revert |
| `permit.deadline`과 `vault.EXPIRES_AT`이 모두 합리적 | permit만 유효하거나 vault만 유효한 혼란스러운 실패 모드 |

특히 ERC20은 `selfdestruct`로 sweep되지 않는다. `p.amount > vault AMOUNT`인 경우 초과분은
vault 주소에 남아 영구 락될 수 있다.

---

## 배포 전 체크리스트

- README/spec의 "single-use" 표현이 canonical path 조건을 포함하는지 확인
- flex 관련 문서가 `src/vaults/flex/` 구현 상태를 기준으로 최신인지 확인
- 코어 방어적 가드(§7)가 SDK 정책과 정합한지 확인 (특히 `expiresAt == 0` 가족별 의미)
- 운영 토큰 목록이 §5 표준 ERC20 한정 정책에 부합하는지 확인 (USDT-류 제외 또는 별도 wrapper 도입)
- 번들러가 §6 permit 프론트러닝 완화 경로(프라이빗 멤풀 또는 try/catch) 중 하나를 갖췄는지 확인
- SDK가 signer/proof 상한과 permit/initCode 일치 검증을 수행하는지 확인
- invariant test 범위를 flex와 extension까지 확장할지 결정
- sequential path를 제품에서 허용할지 명시적으로 결정
