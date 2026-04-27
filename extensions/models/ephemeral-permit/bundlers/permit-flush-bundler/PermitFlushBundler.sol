// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  PermitFlushBundler — 네 번째 번들러. permit + deploy + spend + flush를 한 tx에
 * =============================================================================
 *
 *  PermitBundler와 FlushBundler가 각각 해결한 두 가지 UX 축을 **하나의 호출**로
 *  결합한다:
 *
 *    - PermitBundler 축: ERC20 approve tx 제거 (사용자 서명만으로 allowance)
 *    - FlushBundler 축:   어댑터의 ERC20 2단계 문제 원자화 (spend → flush 분리 방지)
 *
 *  이 둘이 분리돼 있으면 실무의 주요 시나리오(예: P2P 거래 플랫폼에서 판매자가
 *  permit 서명으로 입금하고 수수료까지 자동 분배)가 구현 불가. docs/scenarios/
 *  p2p-trading-platform.md §8 참조.
 *
 *
 *  플로우
 *  ------
 *      릴레이어 호출:
 *          permitDeployAndSpendThenFlush(permitArgs, salt, initCode, sigs, proofs, adapter)
 *              ├─ IERC20Permit.permit(owner, this, amount, ...)  — allowance
 *              ├─ predicted = CREATE2Address(this, salt, initCode)
 *              ├─ IERC20.transferFrom(owner, predicted, amount)  — 자금 예치
 *              ├─ create2(0, initCode, salt) → vault
 *              ├─ vault.spend(sigs, proofs)                      — TO(=adapter)로 전송 + selfdestruct
 *              └─ IFlushable(adapter).flush()                    — 분배 + 이벤트
 *
 *  전체가 원자적: permit 성공 + 그 외 단계 중 하나라도 실패 → tx 전체 revert,
 *  permit nonce도 롤백되어 사용자는 같은 서명으로 재시도 가능.
 *
 *
 *  배경 문서
 *    - spec/v1.md                                      (frozen core)
 *    - docs/scenarios/p2p-trading-platform.md §8       (이 번들러가 존재해야 하는 이유)
 *    - docs/extension-insights.md §3                   (Bundler 계층 확장)
 *    - CLAUDE.md §4.3                                  (확장 추가 체크리스트)
 *    - extensions/models/ephemeral-permit/bundlers/permit-flush-bundler/README.md (상세 · 매트릭스 · 시나리오)
 *    - extensions/models/ephemeral-permit/bundlers/permit-bundler/PermitBundler.sol (자매 — permit 계열)
 *    - extensions/models/ephemeral-escrow/bundlers/flush-bundler/FlushBundler.sol   (자매 — flush 계열)
 *
 *
 *  왜 상속·래핑이 아니라 직접 합성인가
 *  ------------------------------------
 *  대안 1: PermitBundler를 상속한 뒤 flush 단계 추가
 *  대안 2: 내부에서 PermitBundler.permitDeployAndSpend 호출 후 FlushBundler.deployAndSpendThenFlush
 *          호출
 *  대안 3: (채택) 모든 로직을 본 컨트랙트에 직접 인라인
 *
 *  이유:
 *    - 상속은 Solidity multi-inheritance 복잡성을 불러오고 본 번들러의 create2
 *      deployer가 부모 컨트랙트 주소가 아니라 **본 컨트랙트 주소**여야 하므로
 *      상속만으로는 의미가 없음(예측 주소 계산 기준이 달라짐)
 *    - 래핑(대안 2)은 create2 deployer가 PermitBundler가 되어 예측 주소가
 *      달라짐 → 본 번들러 고유 예측 주소가 아니라 PermitBundler 예측 주소를
 *      써야 함. 본 번들러의 독립성 상실
 *    - 직접 인라인은 각 번들러 self-contained 원칙 유지 + 감사 시 한 파일로 완결
 *
 *
 *  CREATE2 deployer 고정
 *  ---------------------
 *  `deployer = address(this)` = 본 PermitFlushBundler 주소. 오프체인은
 *  `PureMultisigFactory.predictAddress(permitFlushBundler, salt, initCode)`로
 *  계산하며, PermitBundler·FlushBundler의 예측 주소와 **다른 별개 주소**다.
 *  서명된 intent는 이 주소를 기준으로 EIP-712 digest를 만들어야 함.
 *
 *
 *  Amount 일치 요구사항 (PermitBundler와 동일)
 *  -------------------------------------------
 *  `p.amount`는 볼트의 `AMOUNT`와 정확히 일치해야 함. 오프체인 책임. 본 번들러는
 *  initCode를 파싱하지 않음 (B5 불변식 유지).
 *
 *
 *  제한사항 (의도된 것)
 *  --------------------
 *   1. ERC20 permit 지원 토큰 전용 (legacy USDT 등 비호환)
 *   2. 어댑터가 `function flush() external` 노출 필수 (IFlushable)
 *   3. ETH 인텐트 비호환 — ETH용 조합은 `DepositFlushBundler`(미래) 대상
 * =============================================================================
 */

import { EphemeralMultisigSpend } from "../../../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";

/// @dev EIP-2612 minimal surface + ERC20 transferFrom. PermitBundler.sol과 동일한 인터페이스.
///      두 파일에서 재선언하는 것은 확장 간 직접 의존을 피하기 위함 — 동일 시그니처이면 호환.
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

/// @dev IFlushable minimal interface. FlushBundler.sol과 동일. 어댑터 3종이 공통 노출.
interface IFlushable {
    function flush() external;
}

/// @title PermitFlushBundler
/// @notice permit 기반 입금 + core spend + 어댑터 flush를 원자적으로 수행.
///         P2P 거래 플랫폼의 Model 2 경로 전용.
contract PermitFlushBundler {
    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    /// @notice CREATE2 실패. salt 충돌 또는 initCode 오류.
    error DeployFailed();

    /// @notice transferFrom false 반환.
    error TransferFromFailed();

    // ---------------------------------------------------------------------
    // Structs
    // ---------------------------------------------------------------------

    /// @notice EIP-2612 permit 인자 + amount. PermitBundler.PermitArgs와 동일 구조.
    /// @dev 외부에서 `PermitFlushBundler.PermitArgs`로 참조 가능.
    struct PermitArgs {
        address token;
        address owner;
        uint256 amount;
        uint256 deadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    // ---------------------------------------------------------------------
    // Entry point
    // ---------------------------------------------------------------------

    /// @notice permit → transferFrom → deploy → spend → flush 를 한 tx에 처리.
    /// @param p          EIP-2612 permit 인자 + amount (볼트 AMOUNT과 일치 요구).
    /// @param salt       CREATE2 salt.
    /// @param initCode   볼트 배포 바이트코드.
    /// @param sigs       m-of-n 서명.
    /// @param proofs     서명자별 Merkle proof.
    /// @param adapter    flush()를 호출할 어댑터 주소. 보통 intent의 TO와 일치.
    /// @return vault     배포된 볼트 주소.
    function permitDeployAndSpendThenFlush(
        PermitArgs calldata p,
        bytes32 salt,
        bytes calldata initCode,
        bytes[] calldata sigs,
        bytes32[][] calldata proofs,
        address adapter
    )
        external
        returns (address vault)
    {
        // 1. permit — allowance[owner][this] = p.amount.
        //    동일 permit 서명을 제3자가 토큰 컨트랙트에 먼저 제출해 nonce를
        //    소모하는 griefing을 완화하기 위해, permit 실패 시 이미 충분한
        //    allowance가 생겼는지 확인한다. 부족하면 원래 revert reason을
        //    그대로 재전파한다.
        _permitOrExistingAllowance(p);

        // 2. 예측 볼트 주소 계산. deployer = address(this).
        //    오프체인 toolchain도 같은 공식을 써야 서명이 유효.
        address predicted = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(initCode)))))
        );

        // 3. owner → 예측 주소로 자금 이동. 예측 주소는 아직 code 없는 계정.
        bool ok = IERC20Permit(p.token).transferFrom(p.owner, predicted, p.amount);
        if (!ok) revert TransferFromFailed();

        // 4. CREATE2 배포. BundlerHelper · PermitBundler · FlushBundler · DepositBundler와
        //    동일 저수준 어셈블리.
        assembly {
            let ptr := mload(0x40)
            let len := initCode.length
            calldatacopy(ptr, initCode.offset, len)
            vault := create2(0, ptr, len, salt)
        }
        if (vault == address(0)) revert DeployFailed();

        // 5. 볼트 spend — 서명 검증 + TO(=adapter)로 전송 + selfdestruct.
        EphemeralMultisigSpend(vault).spend(sigs, proofs);

        // 6. 어댑터 flush — 실제 분배 + 이벤트 발행. B6 strict flush: 실패 시 전체 revert.
        IFlushable(adapter).flush();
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
