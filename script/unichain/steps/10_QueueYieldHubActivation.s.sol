// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {YieldHub} from "../../../src/YieldHub.sol";

/**
 * @notice Queues activation for one YieldHub source.
 *
 * Usage:
 * forge script script/unichain/10_QueueYieldHubActivation.s.sol:QueueYieldHubActivation --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - YIELD_HUB
 * - ASSET
 * - SOURCE_ID
 * - ACTIVATE_AFTER
 * - DEV_PRIVATE_KEY
 */
contract QueueYieldHubActivation is Script {
    function run() external {
        address hub = vm.envAddress("YIELD_HUB");
        address asset = vm.envAddress("ASSET");
        bytes32 sourceId = vm.envBytes32("SOURCE_ID");
        uint64 activateAfter = uint64(vm.envUint("ACTIVATE_AFTER"));
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        YieldHub(hub).queueActivation(asset, sourceId, activateAfter);
        vm.stopBroadcast();

        console.log("YieldHub:", hub);
        console.log("Asset:", asset);
        console.logBytes32(sourceId);
        console.log("Activate after:", activateAfter);
    }
}
