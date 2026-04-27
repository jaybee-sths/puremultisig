// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  PermitBundler — 첫 bundler 확장. permit → transferFrom → deploy → spend.
 * =============================================================================
 *
 *  본 컨트랙트는 `extensions/models/` 하위 첫 확장으로, 이후 작성될 모든
 *  번들러의 템플릿이다. 어댑터(`extensions/common/adapters/`)가 post-hook(볼트가 보낸
 *  자산을 어떻게 처리할지)을 담당한다면, 번들러는 pre-hook(어떤 조합의 호출로
 *  볼트를 배포·spend할지)을 담당한다.
 *
 *
 *  해결하는 문제
 *  -------------
 *  기본 BundlerHelper는 ERC20 인텐트에서 "예측 주소로 먼저 자금을 보내두는"
 *  단계를 사용자가 직접 수행해야 한다. 이는 보통 다음 중 하나를 의미:
 *    (i)  사용자 EOA가 별도 tx로 `token.transfer(predictedVault, amount)` 실행
 *    (ii) 사용자 EOA가 `token.approve(helper, amount)` 후 helper가 transferFrom
 *  (i)은 tx 2회, (ii)는 allowance 상태 남음. 둘 다 UX가 나쁘다.
 *
 *  EIP-2612 `permit`을 지원하는 ERC20이라면 "서명만"으로 allowance를 부여할 수
 *  있다. 본 번들러는:
 *      (1) 사용자의 permit 서명을 써서 본 번들러에 allowance 부여
 *      (2) 즉시 `transferFrom(사용자, 예측볼트주소, amount)` 실행
 *      (3) CREATE2로 볼트 배포
 *      (4) `vault.spend(sigs, proofs)` 실행
 *  를 한 트랜잭션에 묶는다. 사용자는 가스 tx가 0번(서명 2개만 생성: permit +
 *  PureMultisig intent). Paymaster를 얹으면 완전 가스리스.
 *
 *
 *  배경 문서
 *    - spec/v1.md                                  (frozen core 스펙)
 *    - docs/extension-insights.md §3               (Bundler 계층 확장)
 *    - CLAUDE.md §4.3                              (확장 추가 체크리스트)
 *    - extensions/models/ephemeral-permit/bundlers/permit-bundler/README.md (상세 · 불변식 · 제한)
 *    - src/BundlerHelper.sol                       (core bundler — 참조만)
 *
 *
 *  어댑터와의 구조 차이 (첫 번들러이므로 꼭 짚어둠)
 *  --------------------------------------------------
 *  [어댑터 (TO 위치)]
 *    * 자산을 **받는 쪽**에 배치. 볼트가 어댑터를 `TO`로 지정해 transfer
 *    * 서명자가 TO 주소에 commit → 어댑터의 동작이 서명 의도에 포함
 *    * 따라서 admin/upgrade/immutable 조건이 엄격해야 함
 *
 *  [번들러 (pre-hook 호출자)]
 *    * 볼트 배포·spend의 **호출자** 역할. 즉, EOA나 4337 entrypoint가 볼트를
 *      직접 부를 때의 편의 래퍼
 *    * 서명자는 번들러 주소에 대해 서명하지 **않는다** — 서명 대상은 볼트
 *      주소(intent digest)만. 단, CREATE2 deployer로서 번들러 주소는
 *      예측 주소 계산에 영향 (§BundlerHelper 주석 참조)
 *    * 따라서 번들러의 신뢰 요구치는 어댑터보다 다소 완화됨:
 *      - immutable/admin 제약은 여전히 중요(공격 시 예측 주소가 바뀔 수 있음)
 *      - 그러나 "의도에 포함되는 코드"는 아니므로 수수료·조건부 경로 같은 추가
 *        로직을 더 유연하게 붙일 수 있음(PermitBundler는 그런 자유를 안 씀 —
 *        오직 permit+transferFrom만 추가)
 *
 *
 *  CREATE2 deployer 고정 사실 (반드시 읽을 것)
 *  --------------------------------------------
 *  path (a) BundlerHelper의 예측 주소는 `keccak(0xff ++ bundler ++ salt ++
 *  keccak(initCode))[12:]`로 결정된다. 여기서 `bundler`가 deployer다.
 *  본 PermitBundler도 자기가 create2를 실행하므로 `deployer = address(this)` —
 *  즉 PermitBundler 주소가 예측 주소 계산에 들어간다. 오프체인 코드는 반드시
 *  `PureMultisigFactory.predictAddress(permitBundler, salt, initCode)`로 주소를
 *  계산하고 그 값을 intent의 "서명 대상 주소"로 써야 한다.
 *
 *  **잘못 계산하면** 볼트의 DOMAIN_SEPARATOR가 다른 주소 기준으로 서명됐기
 *  때문에 spend 단계에서 서명 검증이 실패 → 전체 tx revert → 자금은 예측
 *  주소로 이미 이동했으므로 거기 락된다. 재시도 전에 예측 주소로 자금이 넘어간
 *  것을 주의. (현실적으로 오프체인 툴이 이 계산을 해주므로 실수 위험은 낮음.)
 *
 *
 *  Amount 일치 요구사항
 *  ---------------------
 *  `permitArgs.amount`는 **반드시 볼트의 `AMOUNT`와 정확히 일치**해야 한다.
 *    - 크면: 볼트 spend 후 초과분이 볼트에 락됨(selfdestruct가 ERC20을 수거하지
 *            못함, N4 관련 주의사항)
 *    - 작으면: 볼트의 내부 transfer가 잔액 부족으로 실패 → tx 전체 revert →
 *             자금은 예측 주소에 모인 채 락 위험
 *  오프체인 툴은 항상 `permitArgs.amount == initCode 안의 AMOUNT`를 검증해야
 *  한다. 본 컨트랙트는 initCode를 파싱해 검증하지 않는다 — 그건 번들러의
 *  책임 범위 밖(번들러가 initCode를 해석하면 core 사양에 결합됨).
 *
 *
 *  제한사항 (의도된 것)
 *  --------------------
 *   1. EIP-2612 permit **미지원** 토큰과는 호환 불가. USDT는 표준 이후
 *      버전에서만 작동, legacy USDT는 permit()이 없어 revert. 서명자/오프체인
 *      툴이 사전 검증 필요.
 *   2. permit 호출이 성공한 뒤 transferFrom이 실패하면 **permit nonce는
 *      소모됨** — 이건 동일 tx에서 revert할 경우 롤백되지만, 만약 permit만
 *      성공하고 외부에서 갑자기 다른 allowance 경로가 끼어든다면 (이 함수
 *      내부 플로우에서는 불가능) 이야기가 달라진다. 본 함수는 한 tx에 모든
 *      것을 원자적으로 처리하므로 부분 실패 시 nonce까지 롤백됨 → 재시도에
 *      같은 signature 재사용 가능.
 *   3. 본 번들러는 ERC20 경로 전용이다. ETH 인텐트는 permit 개념이 없으므로
 *      BundlerHelper 또는 ETH-specific 번들러(향후 `DepositBundler`)를 쓴다.
 * =============================================================================
 */

import { EphemeralMultisigSpend } from "../../../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";

/// @dev EIP-2612 최소 서피스 + ERC20 transferFrom.
interface IERC20Permit {
    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    )
        external;
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
}

/// @title PermitBundler
/// @notice EIP-2612 permit 기반 pre-hook 번들러. 사용자가 ERC20 approve tx를
///         보내지 않아도 deploy+spend를 한 트랜잭션에 처리한다.
contract PermitBundler {
    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    /// @notice CREATE2 실패. 동일 salt로 이미 배포된 컨트랙트가 있거나,
    ///         initCode가 유효하지 않음.
    error DeployFailed();

    /// @notice transferFrom이 false를 반환(또는 표준 어긋남으로 revert되지 않고 도달).
    error TransferFromFailed();

    // ---------------------------------------------------------------------
    // Structs
    // ---------------------------------------------------------------------

    /// @notice 함수 인자 수를 줄여 stack-too-deep을 피하기 위한 래퍼.
    /// @dev PermitBundler.PermitArgs로 외부에서 참조 가능.
    struct PermitArgs {
        address token; // permit-supporting ERC20
        address owner; // 자금 소유자 = permit 서명자
        uint256 amount; // permit value. 볼트의 AMOUNT와 동일해야 함 (§주석)
        uint256 deadline; // permit 만료 시각
        uint8 v; // permit 서명 v
        bytes32 r; // permit 서명 r
        bytes32 s; // permit 서명 s
    }

    // ---------------------------------------------------------------------
    // Entry point
    // ---------------------------------------------------------------------

    /// @notice permit 서명으로 allowance를 획득, 자금을 예측 볼트 주소로 이동,
    ///         CREATE2 배포 후 spend까지 한 트랜잭션에 처리.
    /// @param p          EIP-2612 permit 인자 + amount.
    /// @param salt       CREATE2 salt. 오프체인이 예측 주소 계산할 때 썼던 값과 동일해야 함.
    /// @param initCode   볼트 배포 바이트코드 (PureMultisigFactory.computeInitCode 결과).
    /// @param sigs       m-of-n 서명 배열 (core EphemeralMultisigSpend.spend 인자).
    /// @param proofs     서명자별 Merkle proof 배열 (core spend 인자).
    /// @return vault     실제 배포된 볼트 주소. 예측 주소와 반드시 일치.
    function permitDeployAndSpend(
        PermitArgs calldata p,
        bytes32 salt,
        bytes calldata initCode,
        bytes[] calldata sigs,
        bytes32[][] calldata proofs
    )
        external
        returns (address vault)
    {
        // 1. permit — allowance[owner][this] = p.amount 로 세팅.
        //    동일 permit 서명을 제3자가 토큰 컨트랙트에 먼저 제출해 nonce를
        //    소모하는 griefing을 완화하기 위해, permit 실패 시 이미 충분한
        //    allowance가 생겼는지 확인한다. 부족하면 원래 revert reason을
        //    그대로 재전파한다.
        _permitOrExistingAllowance(p);

        // 2. 예측 볼트 주소 계산 (CREATE2 표준).
        //    deployer = address(this) — 본 PermitBundler 주소. 오프체인도 동일한
        //    deployer로 예측해야 함 (§CREATE2 deployer 고정 사실).
        address predicted = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(initCode)))))
        );

        // 3. owner → 예측 주소로 자금 이동. 볼트가 배포되기 직전에 예측 주소는
        //    아직 코드 없는 EOA 같은 상태 — ERC20.transferFrom은 target 코드
        //    여부와 무관하게 동작하므로 문제없음.
        bool ok = IERC20Permit(p.token).transferFrom(p.owner, predicted, p.amount);
        if (!ok) revert TransferFromFailed();

        // 4. CREATE2 배포. BundlerHelper와 동일한 저수준 어셈블리.
        assembly {
            let ptr := mload(0x40)
            let len := initCode.length
            calldatacopy(ptr, initCode.offset, len)
            vault := create2(0, ptr, len, salt)
        }
        if (vault == address(0)) revert DeployFailed();
        // vault와 predicted는 수학적으로 반드시 일치한다. 일치하지 않는다면
        // EVM CREATE2 의미론이 깨진 것 — 여기서 추가 검증할 필요 없음.

        // 5. 볼트의 spend 호출. 실패 시 revert가 전파되어 전체 tx 롤백 →
        //    permit nonce도 롤백되어 사용자는 같은 서명으로 재시도 가능.
        EphemeralMultisigSpend(vault).spend(sigs, proofs);
    }

    function _permitOrExistingAllowance(PermitArgs calldata p) private {
        IERC20Permit token = IERC20Permit(p.token);
        try token.permit(p.owner, address(this), p.amount, p.deadline, p.v, p.r, p.s) {
            return;
        } catch (bytes memory reason) {
            if (token.allowance(p.owner, address(this)) >= p.amount) {
                return;
            }
            assembly {
                revert(add(reason, 0x20), mload(reason))
            }
        }
    }
}
