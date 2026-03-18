// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {YieldHub} from "../../../src/YieldHub.sol";

/**
 * @notice Deploys YieldHub only.
 *
 * Usage:
 * forge script script/unichain/05_DeployYieldHub.s.sol:DeployYieldHub --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Unichain YieldHub sequence:
 * 5. forge script script/unichain/05_DeployYieldHub.s.sol:DeployYieldHub --rpc-url $RPC_URL --broadcast -vvvv
 * 6. forge script script/unichain/06_DeployMorphoAdapter.s.sol:DeployMorphoAdapter --rpc-url $RPC_URL --broadcast -vvvv
 * 7. forge script script/unichain/07_SetYieldHubAssetController.s.sol:SetYieldHubAssetController --rpc-url $RPC_URL --broadcast -vvvv
 * 8. forge script script/unichain/08_AddYieldHubSource.s.sol:AddYieldHubSource --rpc-url $RPC_URL --broadcast -vvvv
 * 9. forge script script/unichain/09_SetYieldHubMigrationTolerance.s.sol:SetYieldHubMigrationTolerance --rpc-url $RPC_URL --broadcast -vvvv
 * 10. forge script script/unichain/10_QueueYieldHubActivation.s.sol:QueueYieldHubActivation --rpc-url $RPC_URL --broadcast -vvvv
 * 11. forge script script/unichain/11_SetLongETHYieldHub.s.sol:SetLongETHYieldHub --rpc-url $RPC_URL --broadcast -vvvv
 * 12. forge script script/unichain/12_SetEthEngineYieldHub.s.sol:SetEthEngineYieldHub --rpc-url $RPC_URL --broadcast -vvvv
 * 13. forge script script/unichain/13_SetEthEngineSwapRouter.s.sol:SetEthEngineSwapRouter --rpc-url $RPC_URL --broadcast -vvvv
 * 14. forge script script/unichain/14_SetEthEngineSwapFeeTier.s.sol:SetEthEngineSwapFeeTier --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - OWNER
 * - DEV_PRIVATE_KEY
 *
 * Optional env vars:
 * - ACTIVATION_DELAY (default: 86400)
 */
contract DeployYieldHub is Script {
    function run() external {
        address owner = vm.envAddress("OWNER");
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");
        uint256 activationDelay = vm.envOr("ACTIVATION_DELAY", uint256(1 days));

        vm.startBroadcast(privateKey);
        YieldHub hub = new YieldHub(owner, activationDelay);
        vm.stopBroadcast();

        console.log("YieldHub:", address(hub));
        console.log("Owner:", owner);
        console.log("Activation delay:", activationDelay);
    }
}
