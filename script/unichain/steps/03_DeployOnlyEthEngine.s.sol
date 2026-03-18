// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {ETHEngine} from "../../../src/ETHEngine.sol";

/**
 * @notice Deploys only the ETHEngine for an existing Unichain LongETH deployment.
 *
 * Usage:
 * forge script script/unichain/steps/03_DeployOnlyEthEngine.s.sol:DeployOnlyEthEngine --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - USDC
 * - USDT0
 * - DEV_PRIVATE_KEY
 *
 * Notes:
 * - The engine is intentionally owned by the broadcaster so the follow-up wiring script can call owner-only methods.
 * - Hand off ownership to `MANAGER` in `WireOnlyEthEngine.s.sol` after wiring is complete.
 */
contract DeployOnlyEthEngine is Script {
    function run() external {
        address usdc = vm.envAddress("USDC");
        address usdt0 = vm.envAddress("USDT0");
        uint256 deployerPrivateKey = vm.envUint("DEV_PRIVATE_KEY");
        address broadcaster = vm.addr(deployerPrivateKey);

        vm.startBroadcast(deployerPrivateKey);

        ETHEngine engine = new ETHEngine(broadcaster, usdc, usdt0);

        vm.stopBroadcast();

        console.log("ETHEngine:", address(engine));
        console.log("Owner:", broadcaster);
    }
}
