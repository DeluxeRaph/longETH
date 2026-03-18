// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LongETH} from "../../../src/LongETH.sol";

/**
 * @notice Sets YieldHub on LongETH.
 *
 * Usage:
 * forge script script/unichain/11_SetLongETHYieldHub.s.sol:SetLongETHYieldHub --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - LONGETH
 * - YIELD_HUB
 * - DEV_PRIVATE_KEY
 */
contract SetLongETHYieldHub is Script {
    function run() external {
        address payable hook = payable(vm.envAddress("LONGETH"));
        address hub = vm.envAddress("YIELD_HUB");
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        LongETH(hook).setYieldHub(hub);
        vm.stopBroadcast();

        console.log("LongETH:", hook);
        console.log("YieldHub:", hub);
    }
}
