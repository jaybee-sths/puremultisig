// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

import { Script, console2 } from "forge-std/Script.sol";
import { BundlerHelper } from "../src/BundlerHelper.sol";

/// @notice Deploy BundlerHelper to the current network.
/// @dev PureMultisigFactory is a library with only `internal` functions; it
///      gets inlined at each call site and needs no standalone deployment.
///      EphemeralMultisigSpend is deployed per-intent by the caller (or by
///      BundlerHelper during `deployAndSpend`) — not from this script.
contract Deploy is Script {
    function run() external returns (BundlerHelper bundler) {
        vm.startBroadcast();
        bundler = new BundlerHelper();
        vm.stopBroadcast();

        console2.log("BundlerHelper deployed at:", address(bundler));
    }
}
