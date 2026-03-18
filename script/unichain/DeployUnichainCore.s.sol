// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LongETH} from "../../src/LongETH.sol";
import {ETHEngine} from "../../src/ETHEngine.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {HookMiner} from "v4-periphery/src/utils/HookMiner.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";

    // forge script script/unichain/DeployUnichainCore.s.sol:DeployUnichainCore --rpc-url "https://unichain-mainnet.g.alchemy.com/v2/3V4xgHTYKBnVEJLrCe8YN" --broadcast --optimize --optimizer-runs 0 --verify -vvvv


/// @notice Fresh Unichain deployment for LongETH + ETHEngine (without YieldHub wiring).
contract DeployUnichainCore is Script {
    function run() external {
        address poolManager = vm.envAddress("POOL_MANAGER");
        address manager = vm.envAddress("MANAGER");
        address create2Deployer = vm.envAddress("CREATE2_DEPLOYER");
        address usdc = vm.envAddress("USDC");
        address usdt0 = vm.envAddress("USDT0");
        uint24 fee = uint24(vm.envUint("POOL_FEE"));
        int24 tickSpacing = int24(int256(vm.envInt("TICK_SPACING")));
        uint160 sqrtPriceX96 = uint160(vm.envUint("SQRT_PRICE_X96"));

        vm.startBroadcast(vm.envUint("DEV_PRIVATE_KEY"));

        bytes memory constructorArgs = abi.encode(IPoolManager(poolManager), manager, usdc, usdt0);
        uint160 flags = uint160(
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
                | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        );
        (address hookAddress, bytes32 salt) =
            HookMiner.find(create2Deployer, flags, type(LongETH).creationCode, constructorArgs);

        LongETH hook = new LongETH{salt: salt}(IPoolManager(poolManager), manager, usdc, usdt0);
        require(address(hook) == hookAddress, "Hook address mismatch");

        Currency currency0 = Currency.wrap(usdt0) < Currency.wrap(usdc) ? Currency.wrap(usdt0) : Currency.wrap(usdc);
        Currency currency1 = Currency.wrap(usdt0) < Currency.wrap(usdc) ? Currency.wrap(usdc) : Currency.wrap(usdt0);

        PoolKey memory key =
            PoolKey({currency0: currency0, currency1: currency1, fee: fee, tickSpacing: tickSpacing, hooks: IHooks(address(hook))});
        IPoolManager(poolManager).initialize(key, sqrtPriceX96);

        ETHEngine engine = new ETHEngine(manager, usdc, usdt0);
        engine.setController(address(hook));
        hook.setEthEngine(address(engine));

        vm.stopBroadcast();

        console.log("LongETH:", address(hook));
        console.log("ETHEngine:", address(engine));
        console.log("Pool initialized with fee:", fee);
        console.log("Tick spacing:", tickSpacing);
    }
}
