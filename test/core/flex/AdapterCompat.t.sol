// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Test } from "forge-std/Test.sol";
import { FlexibleMultisigSpend } from "../../../src/vaults/flex/FlexibleMultisigSpend.sol";
import { LoggingForwarder } from "../../../extensions/common/adapters/logging-forwarder/LoggingForwarder.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";
import { FlexVaultHarness } from "../../helpers/FlexVaultHarness.sol";

/// @notice Spot-check the claim in `spec/v2.md` Appendix B: existing TO adapters
///         are auto-compatible with flex, because the vault only performs a
///         standard call/transfer to `to`. We exercise ETH → LoggingForwarder
///         since its `receive()` path executes within the vault's spend tx
///         and produces an observable event.
contract FlexAdapterCompatTest is Test {
    uint256 internal constant M = 2;
    uint256 internal constant N = 3;

    VaultHarness.Signer[] internal signers;

    function setUp() public {
        VaultHarness.Signer[] memory s = VaultHarness.makeSigners(vm, N);
        for (uint256 i = 0; i < N; i++) {
            signers.push(s[i]);
        }
    }

    function _signersArr() internal view returns (VaultHarness.Signer[] memory out) {
        out = new VaultHarness.Signer[](signers.length);
        for (uint256 i = 0; i < signers.length; i++) {
            out[i] = signers[i];
        }
    }

    function test_flex_vault_forwards_ETH_through_LoggingForwarder() public {
        address finalRecipient = address(0xF1A1);
        bytes32 intentTag = keccak256("flex-adapter-compat");
        LoggingForwarder forwarder = new LoggingForwarder(address(0), finalRecipient, intentTag);

        VaultHarness.Intent memory intent = VaultHarness.Intent({
            token: address(0),
            to: address(forwarder),
            amount: 1 ether,
            expiresAt: block.timestamp + 1 hours,
            signersRoot: bytes32(0),
            threshold: M
        });

        (FlexibleMultisigSpend vault,) = FlexVaultHarness.deployVault(_signersArr(), intent);
        vm.deal(address(vault), 1 ether);

        bytes32 domainSeparator = VaultHarness.computeDomainSeparator(block.chainid, address(vault));
        (bytes[] memory sigs, bytes32[][] memory proofs) =
            FlexVaultHarness.signWithFirstM(vm, _signersArr(), intent, address(forwarder), domainSeparator);

        vm.expectEmit(true, true, true, true, address(forwarder));
        emit LoggingForwarder.Forwarded(address(0), finalRecipient, 1 ether, intentTag);

        vault.spend(address(forwarder), sigs, proofs);

        assertEq(finalRecipient.balance, 1 ether, "final recipient did not receive ETH");
        assertEq(address(forwarder).balance, 0, "forwarder retained ETH");
    }
}
