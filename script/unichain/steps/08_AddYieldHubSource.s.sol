// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {YieldHub} from "../../../src/YieldHub.sol";

/**
 * @notice Adds one source to YieldHub.
 *
 * Usage:
 * forge script script/unichain/08_AddYieldHubSource.s.sol:AddYieldHubSource --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - YIELD_HUB
 * - ASSET
 * - ADAPTER
 * - SOURCE_ID
 * - DEV_PRIVATE_KEY
 *
 * Optional env vars:
 * - MAX_MIGRATION_AMOUNT (default: max uint256)
 */
contract AddYieldHubSource is Script {
    function run() external {
        address hub = vm.envAddress("YIELD_HUB");
        address asset = vm.envAddress("ASSET");
        address adapter = vm.envAddress("ADAPTER");
        bytes32 sourceId = vm.envBytes32("SOURCE_ID");
        uint256 maxMigrationAmount = vm.envOr("MAX_MIGRATION_AMOUNT", type(uint256).max);
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        YieldHub(hub).addSource(asset, sourceId, adapter, maxMigrationAmount);
        vm.stopBroadcast();

        console.log("YieldHub:", hub);
        console.log("Asset:", asset);
        console.logBytes32(sourceId);
        console.log("Adapter:", adapter);
        console.log("Max migration amount:", maxMigrationAmount);
    }
}
