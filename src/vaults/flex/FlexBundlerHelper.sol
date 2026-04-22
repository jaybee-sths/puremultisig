// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { FlexibleMultisigSpend } from "./FlexibleMultisigSpend.sol";

/// @notice Stateless relayer that deploys a FlexibleMultisigSpend vault and
///         invokes its `spend` in the same transaction.
/// @dev Mirror of the v1 `BundlerHelper`, differing only in the `spend`
///      signature — flex takes `to` at spend time, so the bundler threads it
///      through as well.
///
///      CREATE2 address derivation depends on the deployer, so predicted
///      flex vault addresses for this helper MUST be computed with
///      `deployer = address(this)`. Off-chain code should call
///      `PureMultisigFlexFactory.predictAddress(flexBundler, salt, initCode)`
///      and fund that prediction before calling `deployAndSpend`.
///
///      Invariants preserved (same as v1 bundler):
///      - No storage, no owner, no upgrade path, no admin.
///      - No per-call state leakage: either the vault is deployed, its
///        `spend` self-destructs inside this tx, or the whole call reverts.
///      - Zero trust checks in this helper; all verification lives in the
///        vault.
contract FlexBundlerHelper {
    error DeployFailed();

    /// @notice Deploy the vault at `CREATE2(this, salt, keccak256(initCode))`,
    ///         then call `spend(to, sigs, proofs)` on it.
    /// @return vault Address of the deployed (and self-destructed) vault.
    function deployAndSpend(
        bytes32 salt,
        bytes calldata initCode,
        address to,
        bytes[] calldata sigs,
        bytes32[][] calldata proofs
    )
        external
        returns (address vault)
    {
        assembly {
            let ptr := mload(0x40)
            let len := initCode.length
            calldatacopy(ptr, initCode.offset, len)
            vault := create2(0, ptr, len, salt)
        }
        if (vault == address(0)) revert DeployFailed();
        FlexibleMultisigSpend(vault).spend(to, sigs, proofs);
    }
}
