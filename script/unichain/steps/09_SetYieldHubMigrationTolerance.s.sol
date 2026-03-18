// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {YieldHub} from "../../../src/YieldHub.sol";

/**
 * @notice Sets migration tolerance for one YieldHub asset.
 *
 * Usage:
 * forge script script/unichain/steps/09_SetYieldHubMigrationTolerance.s.sol:SetYieldHubMigrationTolerance --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - YIELD_HUB
 * - ASSET
 * - TOLERANCE_BPS
 * - DEV_PRIVATE_KEY
 */
contract SetYieldHubMigrationTolerance is Script {
    function run() external {
        address hub = vm.envAddress("YIELD_HUB");
        address asset = vm.envAddress("ASSET");
        uint16 toleranceBps = uint16(vm.envUint("TOLERANCE_BPS"));
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        YieldHub(hub).setMigrationToleranceBps(asset, toleranceBps);
        vm.stopBroadcast();

        console.log("YieldHub:", hub);
        console.log("Asset:", asset);
        console.log("Tolerance BPS:", toleranceBps);
    }
}
