// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  PermitChainFlushBundler — permit funding + multi-adapter flush chain
 * =============================================================================
 *
 *  PermitFlushBundler가 `permit + deploy + spend + flush(adapter)` 한 개를
 *  원자화한다면, PermitChainFlushBundler는 `permit + deploy + spend +
 *  flush(targets[0..n])`을 원자화한다.
 *
 *  플로우:
 *      permit(owner -> this)
 *      transferFrom(owner -> predictedVault)
 *      create2 vault
 *      vault.spend(...)
 *      flushTargets[0].flush()
 *      flushTargets[1].flush()
 *      ...
 *
 *  대표 케이스는 판매자 permit으로 자금을 pull한 뒤, FixedSplitter가 구매자에게
 *  고정 금액을 지급하고 remainder를 downstream Splitter로 넘겨 플랫폼/affiliate
 *  수수료를 다시 나누는 P2P 정산이다.
 *
 *  CREATE2 deployer는 본 컨트랙트 주소다. off-chain toolchain은 반드시
 *  `PureMultisigFactory.predictAddress(address(this), salt, initCode)`와 같은
 *  deployer 기준으로 vault address와 EIP-712 domain을 계산해야 한다.
 * =============================================================================
 */

import { EphemeralMultisigSpend } from "../../../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";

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

interface IFlushable {
    function flush() external;
}

/// @title PermitChainFlushBundler
/// @notice permit funding + ephemeral spend + 여러 adapter.flush 호출을 한 tx에 묶는다.
contract PermitChainFlushBundler {
    error DeployFailed();
    error TransferFromFailed();
    error EmptyFlushTargets();

    struct PermitArgs {
        address token;
        address owner;
        uint256 amount;
        uint256 deadline;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    function permitDeployAndSpendThenFlushChain(
        PermitArgs calldata p,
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

        _permitOrExistingAllowance(p);

        address predicted = address(
            uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(initCode)))))
        );

        bool ok = IERC20Permit(p.token).transferFrom(p.owner, predicted, p.amount);
        if (!ok) revert TransferFromFailed();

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
