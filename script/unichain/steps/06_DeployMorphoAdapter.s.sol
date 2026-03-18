// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {MorphoVaultV2Adapter} from "../../../src/MorphoVaultV2Adapter.sol";

/**
 * @notice Deploys one Morpho adapter only.
 *
 * Usage:
 * forge script script/unichain/06_DeployMorphoAdapter.s.sol:DeployMorphoAdapter --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - YIELD_HUB
 * - ASSET
 * - MORPHO_VAULT
 * - DEV_PRIVATE_KEY
 */
contract DeployMorphoAdapter is Script {
    function run() external {
        address hub = vm.envAddress("YIELD_HUB");
        address asset = vm.envAddress("ASSET");
        address vault = vm.envAddress("MORPHO_VAULT");
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);
        MorphoVaultV2Adapter adapter = new MorphoVaultV2Adapter(hub, asset, vault);
        vm.stopBroadcast();

        console.log("Adapter:", address(adapter));
        console.log("Hub:", hub);
        console.log("Asset:", asset);
        console.log("Vault:", vault);
    }
}
