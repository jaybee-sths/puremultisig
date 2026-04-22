// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/// @notice Minimal ERC20 surface consumed by EphemeralMultisigSpend.
/// @dev PureMultisig only uses `transfer`. Omitting the rest of the ERC20
///      interface keeps the dependency surface at zero external packages and
///      preserves I3 (no external decision-path dependency).
interface IERC20Minimal {
    function transfer(address to, uint256 amount) external returns (bool);
}
