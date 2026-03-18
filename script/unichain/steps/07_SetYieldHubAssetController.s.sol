// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {YieldHub} from "../../../src/YieldHub.sol";

/**
 * @notice Sets one YieldHub asset controller.
 *
 * Usage:
 * forge script script/unichain/07_SetYieldHubAssetController.s.sol:SetYieldHubAssetController --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - YIELD_HUB
 * - ASSET
 * - CONTROLLER
 * - DEV_PRIVATE_KEY
 */
contract SetYieldHubAssetController is Script {
    function run() external {
        address hub = vm.envAddress("YIELD_HUB");
        address asset = vm.envAddress("ASSET");
        address controller = vm.envAddress("CONTROLLER");
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        YieldHub(hub).setAssetController(asset, controller);
        vm.stopBroadcast();

        console.log("YieldHub:", hub);
        console.log("Asset:", asset);
        console.log("Controller:", controller);
    }
}
