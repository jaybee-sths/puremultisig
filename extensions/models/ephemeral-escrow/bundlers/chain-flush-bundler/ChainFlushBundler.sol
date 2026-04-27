// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  ChainFlushBundler — ephemeral 가족용 multi-adapter flush 번들러
 * =============================================================================
 *
 *  FlushBundler가 `deploy + spend + flush(adapter)` 한 개를 원자화한다면,
 *  ChainFlushBundler는 `deploy + spend + flush(targets[0..n])`를 원자화한다.
 *
 *  대표 케이스:
 *      vault -> FixedSplitter
 *                   ├─ buyer
 *                   └─ remainder -> Splitter
 *                                      ├─ platform
 *                                      └─ affiliate
 *
 *  위 플로우는 FixedSplitter.flush() 이후 Splitter.flush()가 한 tx 안에서 이어져야
 *  중간 어댑터 잔액이 외부에 관찰되지 않는다. 호출자는 upstream -> downstream
 *  순서로 flushTargets를 넘겨야 한다.
 *
 *  제한:
 *   - 자금 공급 기능 없음. 예측 주소 사전 펀딩(path c) 전제.
 *   - vault TO / downstream graph를 파싱하지 않음. 순서는 off-chain toolchain 책임.
 *   - 하나라도 flush revert 시 전체 tx revert(strict mode).
 * =============================================================================
 */

import { EphemeralMultisigSpend } from "../../../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";

interface IFlushable {
    function flush() external;
}

/// @title ChainFlushBundler
/// @notice ephemeral vault의 deploy + spend + 여러 adapter.flush 호출을 한 tx에 묶는다.
contract ChainFlushBundler {
    error DeployFailed();
    error EmptyFlushTargets();

    /// @notice deploy + spend 후 `flushTargets`를 순서대로 flush한다.
    /// @dev `flushTargets`는 보통 `[vault TO, downstream1, downstream2, ...]`.
    ///      순서가 틀리면 downstream이 먼저 `NoBalance` 등으로 revert하고 전체 tx가 롤백된다.
    function deployAndSpendThenFlushChain(
        bytes32 salt,
        bytes calldata initCode,
        bytes[] calldata sigs,
        bytes32[][] calldata proofs,
        address[] calldata flushTargets
    )
        external
        returns (address vault)
    {
        uint256 len = flushTargets.length;
        if (len == 0) revert EmptyFlushTargets();

        assembly {
            let ptr := mload(0x40)
            let codeLen := initCode.length
            calldatacopy(ptr, initCode.offset, codeLen)
            vault := create2(0, ptr, codeLen, salt)
        }
        if (vault == address(0)) revert DeployFailed();

        EphemeralMultisigSpend(vault).spend(sigs, proofs);

        for (uint256 i = 0; i < len; i++) {
            IFlushable(flushTargets[i]).flush();
        }
    }
}
