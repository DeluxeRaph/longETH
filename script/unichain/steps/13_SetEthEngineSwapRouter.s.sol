// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {ETHEngine} from "../../../src/ETHEngine.sol";

/**
 * @notice Sets the swap router on ETHEngine.
 *
 * Usage:
 * forge script script/unichain/13_SetEthEngineSwapRouter.s.sol:SetEthEngineSwapRouter --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - ETH_ENGINE
 * - SWAP_ROUTER
 * - DEV_PRIVATE_KEY
 */
contract SetEthEngineSwapRouter is Script {
    function run() external {
        address payable engine = payable(vm.envAddress("ETH_ENGINE"));
        address router = vm.envAddress("SWAP_ROUTER");
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        ETHEngine(engine).setSwapRouter(router);
        vm.stopBroadcast();

        console.log("ETHEngine:", engine);
        console.log("Swap router:", router);
    }
}
