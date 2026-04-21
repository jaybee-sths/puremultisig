// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/// @notice Minimal ERC20 test double. Supports mint + transfer only; the
///         vault consumes nothing else. A `returnsFalse` mode is provided for
///         negative path tests exercising EphemeralMultisigSpend's
///         `TransferFailed` branch.
contract ERC20Mock {
    mapping(address => uint256) public balanceOf;
    bool public returnsFalse;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setReturnsFalse(bool v) external {
        returnsFalse = v;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (returnsFalse) return false;
        uint256 bal = balanceOf[msg.sender];
        require(bal >= amount, "ERC20Mock: insufficient");
        unchecked {
            balanceOf[msg.sender] = bal - amount;
        }
        balanceOf[to] += amount;
        return true;
    }
}
