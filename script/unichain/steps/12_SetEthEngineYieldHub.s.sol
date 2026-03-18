// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {ETHEngine} from "../../../src/ETHEngine.sol";

/**
 * @notice Sets YieldHub and WETH on ETHEngine.
 *
 * Usage:
 * forge script script/unichain/12_SetEthEngineYieldHub.s.sol:SetEthEngineYieldHub --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - ETH_ENGINE
 * - YIELD_HUB
 * - WETH
 * - DEV_PRIVATE_KEY
 */
contract SetEthEngineYieldHub is Script {
    function run() external {
        address payable engine = payable(vm.envAddress("ETH_ENGINE"));
        address hub = vm.envAddress("YIELD_HUB");
        address weth = vm.envAddress("WETH");
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        ETHEngine(engine).setYieldHub(hub, weth);
        vm.stopBroadcast();

        console.log("ETHEngine:", engine);
        console.log("YieldHub:", hub);
        console.log("WETH:", weth);
    }
}
