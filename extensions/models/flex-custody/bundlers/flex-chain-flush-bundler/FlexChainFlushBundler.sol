// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  FlexChainFlushBundler — flex 가족용 multi-adapter flush 번들러
 * =============================================================================
 *
 *  FlexFlushBundler의 chain 버전. flex vault는 spend 시점에 `to`를 받으므로,
 *  본 번들러도 `to`를 vault.spend(to, ...)에 전달한 뒤 여러 flush target을
 *  upstream -> downstream 순서로 호출한다.
 *
 *  `to`는 서명 digest에 바인딩된다. 릴레이어가 `to`를 바꾸면 vault의 서명 검증에서
 *  revert한다. 반면 `flushTargets`는 서명 digest의 일부가 아니므로, off-chain
 *  toolchain과 호출자가 adapter graph를 검증해야 한다.
 * =============================================================================
 */

import { FlexibleMultisigSpend } from "../../../../../src/vaults/flex/FlexibleMultisigSpend.sol";

interface IFlushable {
    function flush() external;
}

/// @title FlexChainFlushBundler
/// @notice flex vault의 deploy + spend(to, ...) + 여러 adapter.flush 호출을 한 tx에 묶는다.
contract FlexChainFlushBundler {
    error DeployFailed();
    error EmptyFlushTargets();

    /// @notice deploy + spend(to, ...) 후 `flushTargets`를 순서대로 flush한다.
    /// @dev `flushTargets`는 보통 `[to, downstream1, downstream2, ...]`.
    function deployAndSpendThenFlushChain(
        bytes32 salt,
        bytes calldata initCode,
        address to,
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

        FlexibleMultisigSpend(vault).spend(to, sigs, proofs);

        for (uint256 i = 0; i < len; i++) {
            IFlushable(flushTargets[i]).flush();
        }
    }
}
