// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";

/**
 * @notice Step 2: initialize the Unichain pool for an existing LongETH hook.
 *
 * Usage:
 * forge script script/unichain/02_InitializeLongETHPool.s.sol:InitializeLongETHPool --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - POOL_MANAGER
 * - LONGETH
 * - USDC
 * - USDT0
 * - POOL_FEE
 * - TICK_SPACING
 * - SQRT_PRICE_X96
 * - DEV_PRIVATE_KEY
 */
contract InitializeLongETHPool is Script {
    function run() external {
        address poolManager = vm.envAddress("POOL_MANAGER");
        address longEthAddr = vm.envAddress("LONGETH");
        address usdc = vm.envAddress("USDC");
        address usdt0 = vm.envAddress("USDT0");
        uint24 fee = uint24(vm.envUint("POOL_FEE"));
        int24 tickSpacing = int24(int256(vm.envInt("TICK_SPACING")));
        uint160 sqrtPriceX96 = uint160(vm.envUint("SQRT_PRICE_X96"));
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");

        Currency currency0 = Currency.wrap(usdt0) < Currency.wrap(usdc) ? Currency.wrap(usdt0) : Currency.wrap(usdc);
        Currency currency1 = Currency.wrap(usdt0) < Currency.wrap(usdc) ? Currency.wrap(usdc) : Currency.wrap(usdt0);

        PoolKey memory key =
            PoolKey({currency0: currency0, currency1: currency1, fee: fee, tickSpacing: tickSpacing, hooks: IHooks(longEthAddr)});

        vm.startBroadcast(privateKey);
        IPoolManager(poolManager).initialize(key, sqrtPriceX96);
        vm.stopBroadcast();

        console.log("LongETH:", longEthAddr);
        console.log("Pool fee:", fee);
        console.log("Tick spacing:", tickSpacing);
    }
}
