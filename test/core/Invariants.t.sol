// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Test } from "forge-std/Test.sol";
import { EphemeralMultisigSpend } from "../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";
import { BundlerHelper } from "../../src/vaults/ephemeral/BundlerHelper.sol";

/// @notice Static bytecode invariants for PureMultisig spec I1.
/// @dev EIP-6780 note: post-`selfdestruct` code clearing happens at the tx
///      boundary, so runtime `extcodehash` / `code.length` observation inside
///      a test frame cannot confirm clearing. We therefore verify I1 by
///      scanning the emitted bytecode for the DELEGATECALL (0xF4) opcode in
///      both the core vault and the reference bundler. I5 (no reentrancy
///      surface) is enforced structurally by the single-path spend + transfer
///      + selfdestruct sequence; the scan here bounds I5's principal hazard
///      (delegatecall-based code injection) in addition to I1.
///
///      `type(X).runtimeCode` is unavailable for contracts with immutables,
///      so runtime scans are performed on `address(deployed).code` after a
///      dummy construction in `setUp`. Immutable resolution does not introduce
///      new opcodes — immutables are placed into fixed bytecode slots by
///      Solidity at deploy time.
contract InvariantsTest is Test {
    uint8 private constant OP_DELEGATECALL = 0xF4;
    uint8 private constant OP_PUSH1 = 0x60;
    uint8 private constant OP_PUSH32 = 0x7F;

    EphemeralMultisigSpend private vault;
    BundlerHelper private bundler;

    function setUp() public {
        vault = new EphemeralMultisigSpend({
            token: address(0),
            to: address(0xBEEF),
            amount: 1,
            expiresAt: type(uint256).max,
            signersRoot: bytes32(uint256(1)),
            threshold: 1
        });
        bundler = new BundlerHelper();
    }

    function test_I1_vault_runtime_has_no_delegatecall() public view {
        bytes memory code = address(vault).code;
        assertFalse(_containsOpcode(code, OP_DELEGATECALL), "vault runtime contains DELEGATECALL");
    }

    function test_I1_vault_creation_has_no_delegatecall() public pure {
        bytes memory code = type(EphemeralMultisigSpend).creationCode;
        assertFalse(_containsOpcode(code, OP_DELEGATECALL), "vault creation contains DELEGATECALL");
    }

    function test_I1_bundler_runtime_has_no_delegatecall() public view {
        bytes memory code = address(bundler).code;
        assertFalse(_containsOpcode(code, OP_DELEGATECALL), "bundler runtime contains DELEGATECALL");
    }

    function test_I1_bundler_creation_has_no_delegatecall() public pure {
        bytes memory code = type(BundlerHelper).creationCode;
        assertFalse(_containsOpcode(code, OP_DELEGATECALL), "bundler creation contains DELEGATECALL");
    }

    /// @notice Self-check: the scanner must detect DELEGATECALL when present
    ///         and must not flag 0xF4 bytes inside PUSH immediates. A scanner
    ///         that silently returns `false` for every input would pass all
    ///         assertions above without verifying anything.
    function test_scanner_self_check() public pure {
        // Layout: PUSH1 0xF4 (immediate data), then DELEGATECALL at offset 2.
        bytes memory positive = hex"60F4F4";
        assertTrue(_containsOpcode(positive, OP_DELEGATECALL), "scanner missed real DELEGATECALL");

        // Layout: PUSH1 0xF4 — the 0xF4 byte is immediate data, not an opcode.
        bytes memory decoy = hex"60F4";
        assertFalse(_containsOpcode(decoy, OP_DELEGATECALL), "scanner mistook PUSH immediate for opcode");
    }

    /// @dev EVM bytecode scanner that skips PUSHn immediate bytes. A 0xF4 byte
    ///      sitting inside a PUSH32 argument is data, not an instruction — a
    ///      naive byte scan would flag it as a false positive. PUSH1..PUSH32
    ///      (0x60..0x7F) encode the immediate length directly, so
    ///      `op - 0x5F` is the number of bytes to skip.
    function _containsOpcode(bytes memory code, uint8 target) private pure returns (bool) {
        uint256 len = code.length;
        uint256 i = 0;
        while (i < len) {
            uint8 op = uint8(code[i]);
            if (op == target) return true;
            if (op >= OP_PUSH1 && op <= OP_PUSH32) {
                i += 1 + (uint256(op) - uint256(OP_PUSH1) + 1);
            } else {
                i += 1;
            }
        }
        return false;
    }
}
