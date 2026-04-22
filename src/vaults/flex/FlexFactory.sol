// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { FlexibleMultisigSpend } from "./FlexibleMultisigSpend.sol";
import { PureMultisigFactory } from "../ephemeral/MultisigFactory.sol";

/// @notice View-only deterministic factory for FlexibleMultisigSpend vaults.
/// @dev Spec v2 §3.3. All functions are `pure`; this library has no storage,
///      no owner, and does NOT call CREATE2. Actual deployment is performed by
///      the caller's transaction (EOA via relayer, FlexBundlerHelper, or
///      ERC-4337 initCode).
///
///      `predictAddress` and `computeSignersRoot` are family-independent
///      (they depend only on CREATE2 arithmetic and signer-set encoding, not
///      on the vault implementation). They are forwarded to the v1
///      `PureMultisigFactory` library to avoid duplicated primitives; any
///      change to CREATE2 address prediction or leaf hashing must land in
///      exactly one place.
library PureMultisigFlexFactory {
    /// @notice Build flex vault init code. Note the **absence of `to`** — that
    ///         is v2's defining difference from `PureMultisigFactory.computeInitCode`.
    function computeInitCode(
        address token,
        uint256 amount,
        uint256 expiresAt,
        bytes32 signersRoot,
        uint256 threshold
    )
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodePacked(
            type(FlexibleMultisigSpend).creationCode, abi.encode(token, amount, expiresAt, signersRoot, threshold)
        );
    }

    function predictAddress(address deployer, bytes32 salt, bytes memory initCode) internal pure returns (address) {
        return PureMultisigFactory.predictAddress(deployer, salt, initCode);
    }

    function computeSignersRoot(address[] memory sortedSigners) internal pure returns (bytes32) {
        return PureMultisigFactory.computeSignersRoot(sortedSigners);
    }
}
