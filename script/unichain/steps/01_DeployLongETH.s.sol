// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LongETH} from "../../../src/LongETH.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {HookMiner} from "v4-periphery/src/utils/HookMiner.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

/**
 * @notice Step 1: deploy the LongETH hook only.
 *
 * Usage:
 * forge script script/unichain/steps/01_DeployLongETH.s.sol:DeployLongETH --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - POOL_MANAGER
 * - MANAGER
 * - CREATE2_DEPLOYER
 * - USDC
 * - USDT0
 * - DEV_PRIVATE_KEY
 */
contract DeployLongETH is Script {
    function run() external {
        address poolManager = vm.envAddress("POOL_MANAGER");
        address manager = vm.envAddress("MANAGER");
        address create2Deployer = vm.envAddress("CREATE2_DEPLOYER");
        address usdc = vm.envAddress("USDC");
        address usdt0 = vm.envAddress("USDT0");
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        vm.startBroadcast(privateKey);

        bytes memory constructorArgs = abi.encode(IPoolManager(poolManager), manager, usdc, usdt0);
        uint160 flags = uint160(
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
                | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        );
        (address hookAddress, bytes32 salt) =
            HookMiner.find(create2Deployer, flags, type(LongETH).creationCode, constructorArgs);

        LongETH hook = new LongETH{salt: salt}(IPoolManager(poolManager), manager, usdc, usdt0);
        require(address(hook) == hookAddress, "Hook address mismatch");

        vm.stopBroadcast();

        console.log("LongETH:", address(hook));
    }
}
