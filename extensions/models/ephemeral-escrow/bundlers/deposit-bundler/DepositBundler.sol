// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  DepositBundler — PermitBundler의 ETH 경로 대응
 * =============================================================================
 *
 *  PermitBundler가 "ERC20 approve tx를 제거"한다면, DepositBundler는 "ETH 선입금
 *  tx를 제거"한다. 사용자는 본 번들러를 `payable` 함수로 호출하며 `msg.value`로
 *  자금을 동시에 전달한다. 본 번들러는 그 ETH를 예측 볼트 주소로 forward하고
 *  CREATE2 배포 + spend를 한 tx에 완료한다.
 *
 *
 *  플로우
 *  ------
 *    EOA (또는 4337 entrypoint):
 *      depositDeployAndSpend{value: AMOUNT}(salt, initCode, sigs, proofs)
 *          ↓ msg.value = AMOUNT
 *      1. 예측 볼트 주소 계산 (deployer = this)
 *      2. predicted.call{value: msg.value}("")  → 빈 계정에 ETH 입금
 *      3. CREATE2 → vault 배포
 *      4. vault.spend(...)                      → TO로 전송 + selfdestruct
 *
 *
 *  PermitBundler와의 비교 (첫 번들러 대조 이어서)
 *  -----------------------------------------------
 *                    │ PermitBundler (ERC20)     │ DepositBundler (ETH)
 *  ──────────────────┼───────────────────────────┼─────────────────────────────
 *   입금 경로        │ permit + transferFrom     │ msg.value + call
 *   사용자 tx        │ 0회 (서명만; 릴레이어 호출)│ 1회 본인 호출 필요
 *                    │                           │ (또는 4337 entrypoint가 대신)
 *   토큰 표준 의존   │ EIP-2612 permit 필수      │ 없음 (순수 ETH)
 *   실패 시 재시도   │ 같은 permit 서명 재사용    │ 재호출만 하면 됨
 *   amount 초과 시   │ 초과분 볼트에 락           │ selfdestruct로 TO에 수거 (후술)
 *   amount 부족 시   │ TransferFailed revert     │ TransferFailed revert (동일)
 *
 *
 *  amount 초과 동작이 ERC20과 다른 점 (중요)
 *  -------------------------------------------
 *  PermitBundler는 permit amount > 볼트 AMOUNT일 때 초과분이 볼트에 영구 락.
 *  DepositBundler는 msg.value > 볼트 AMOUNT일 때:
 *      1. 예측 주소에 msg.value 전달됨 (vault 배포 전)
 *      2. vault 배포 → 초과분 포함한 잔액 보유
 *      3. vault.spend: `call{value: AMOUNT}` 로 TO에 AMOUNT 전달 → 초과분은 vault
 *         잔액으로 남음
 *      4. `selfdestruct(payable(TO))` — EIP-6780에 따라 같은 tx에서 생성됐으므로
 *         코드 + 잔액 모두 삭제되며, **남은 잔액은 TO로 전송**됨
 *      5. 결과: TO가 총 msg.value를 받는다(AMOUNT + 초과분 모두)
 *
 *  즉 ETH는 selfdestruct가 초과분을 자동 수거. 이는 ERC20의 "초과분 락" 문제를
 *  자연스럽게 회피하게 되어 **DepositBundler가 PermitBundler보다 구조적으로
 *  관대한 입금 UX**를 제공한다. 다만 TO가 어댑터라면 초과분에 대해 어댑터의
 *  규칙이 적용될 수 있다(예: LoggingForwarder는 초과분을 flush()로 수거 가능,
 *  Splitter는 초과분에 대해서도 비율 분배).
 *
 *
 *  배경 문서
 *    - spec/v1.md                                    (frozen core 스펙)
 *    - docs/extension-insights.md §3                 (Bundler 계층 확장)
 *    - CLAUDE.md §4.3                                (확장 추가 체크리스트)
 *    - extensions/models/ephemeral-escrow/bundlers/deposit-bundler/README.md (상세 · 동작 · 제한)
 *    - extensions/models/ephemeral-permit/bundlers/permit-bundler/PermitBundler.sol
 *                                                    (자매 번들러 — ERC20 경로)
 *
 *
 *  제한사항 (의도된 것)
 *  --------------------
 *   1. ETH 전용 — ERC20 인텐트에 쓰면 볼트의 내부 transfer 시 잔액 부족으로 revert.
 *   2. msg.value가 볼트 AMOUNT보다 작으면 볼트 spend 실패 → 전체 revert.
 *      예측 주소에 남은 잔액도 tx 롤백으로 원위치(= msg.sender).
 *   3. 본 번들러는 상태 없음 · admin 없음 · 이벤트 없음. PermitBundler와 동일 철학.
 * =============================================================================
 */

import { EphemeralMultisigSpend } from "../../../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";

/// @title DepositBundler
/// @notice ETH 인텐트를 한 트랜잭션에 완결. msg.value를 예측 볼트 주소로 forward
///         한 뒤 CREATE2 배포 + spend를 이어서 실행한다.
contract DepositBundler {
    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    /// @notice CREATE2 실패. salt 충돌 또는 initCode 오류.
    error DeployFailed();

    /// @notice 예측 주소로의 ETH 입금 실패. 정상 EVM 실행 경로에서는 거의 발생
    ///         불가(빈 계정 call은 항상 성공)하지만 방어적 체크.
    error DepositFailed();

    // ---------------------------------------------------------------------
    // Entry point
    // ---------------------------------------------------------------------

    /// @notice msg.value 입금 + CREATE2 배포 + spend를 한 tx에 처리.
    /// @param salt      CREATE2 salt. 예측 주소 계산과 동일해야 함.
    /// @param initCode  볼트 배포 바이트코드 (PureMultisigFactory.computeInitCode).
    /// @param sigs      m-of-n 서명 배열.
    /// @param proofs    서명자별 Merkle proof 배열.
    /// @return vault    배포된 볼트 주소 (예측 주소와 일치).
    function depositDeployAndSpend(
        bytes32 salt,
        bytes calldata initCode,
        bytes[] calldata sigs,
        bytes32[][] calldata proofs
    )
        external
        payable
        returns (address vault)
    {
        // 1. 예측 볼트 주소 계산. deployer = address(this).
        //    PermitBundler와 동일한 CREATE2 공식.
        address predicted = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(initCode)))))
        );

        // 2. msg.value를 예측 주소로 전송. 예측 주소는 아직 code 없는 계정 —
        //    call이 성공하면 잔액만 증가한다. 일반적으로 실패하지 않지만,
        //    극히 예외적인 상황(예: 호출자의 gas stipend 부족 등)을 위한
        //    방어적 체크.
        (bool ok,) = predicted.call{ value: msg.value }("");
        if (!ok) revert DepositFailed();

        // 3. CREATE2 배포. 예측 주소에 쌓인 잔액은 새로 생성되는 컨트랙트의
        //    초기 잔액이 된다. (EVM은 empty account + balance 가 있는 주소에
        //    create2로 컨트랙트를 생성하는 것을 허용한다.)
        assembly {
            let ptr := mload(0x40)
            let len := initCode.length
            calldatacopy(ptr, initCode.offset, len)
            vault := create2(0, ptr, len, salt)
        }
        if (vault == address(0)) revert DeployFailed();

        // 4. spend 실행. 볼트 내부 로직이 서명 검증 후 TO로 AMOUNT 전송,
        //    이어서 selfdestruct. 초과 ETH가 있었다면 selfdestruct 단계에서
        //    자동으로 TO에 합쳐 전달된다 (파일 상단 주석 참조).
        EphemeralMultisigSpend(vault).spend(sigs, proofs);
    }
}
