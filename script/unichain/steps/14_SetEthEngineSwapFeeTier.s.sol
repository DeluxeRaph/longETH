// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {ETHEngine} from "../../../src/ETHEngine.sol";

/**
 * @notice Sets the swap fee tier for one stable asset on ETHEngine.
 *
 * Usage:
 * forge script script/unichain/14_SetEthEngineSwapFeeTier.s.sol:SetEthEngineSwapFeeTier --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - ETH_ENGINE
 * - ASSET
 * - FEE_TIER
 * - DEV_PRIVATE_KEY
 */
contract SetEthEngineSwapFeeTier is Script {
    function run() external {
        address payable engine = payable(vm.envAddress("ETH_ENGINE"));
        address asset = vm.envAddress("ASSET");
        uint24 feeTier = uint24(vm.envUint("FEE_TIER"));
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        ETHEngine(engine).setSwapFeeTier(asset, feeTier);
        vm.stopBroadcast();

        console.log("ETHEngine:", engine);
        console.log("Asset:", asset);
        console.log("Fee tier:", feeTier);
    }
}
