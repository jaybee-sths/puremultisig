// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { EphemeralMultisigSpend } from "./EphemeralMultisigSpend.sol";

/// @notice Stateless relayer that deploys an EphemeralMultisigSpend vault
///         and invokes its `spend` in the same transaction.
/// @dev Implements path (a) from spec §4.3. Using this helper is optional;
///      paths (b) ERC-4337 initCode and (c) sequential txs are also supported
///      by the core contract and do not depend on this bundler.
///
///      Because CREATE2 address depends on the deployer, any predicted vault
///      address for path (a) MUST be computed with `deployer = address(this)`
///      (the BundlerHelper instance), not the caller's EOA. Off-chain code
///      should call `PureMultisigFactory.predictAddress(bundler, salt, initCode)`
///      and fund that prediction before calling `deployAndSpend`.
///
///      Invariants this helper preserves:
///      - No storage, no owner, no upgrade path, no admin.
///      - No per-call state leakage: either the vault is deployed and its
///        `spend` self-destructs inside this same tx, or the whole call
///        reverts and no contract is left behind.
///      - The signature verification and transfer logic lives entirely in
///        EphemeralMultisigSpend; this helper performs zero trust checks.
contract BundlerHelper {
    error DeployFailed();

    /// @notice Deploy the vault at `CREATE2(this, salt, keccak256(initCode))`,
    ///         then call `spend(sigs, proofs)` on it.
    /// @return vault Address of the deployed (and self-destructed) vault.
    function deployAndSpend(
        bytes32 salt,
        bytes calldata initCode,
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
        EphemeralMultisigSpend(vault).spend(sigs, proofs);
    }
}
