// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolModifyLiquidityTest} from "@uniswap/v4-core/src/test/PoolModifyLiquidityTest.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-core/test/utils/LiquidityAmounts.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract InitEthStablePoolsBaseSepolia is Script {
    address internal constant POOL_MANAGER = 0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408;
    address internal constant USDT = 0x0a215D8ba66387DCA84B284D18c3B4ec3de6E54a;
    address internal constant USDC = 0xba50Cd2A20f6DA35D788639E581bca8d0B5d4D5f;

    uint24 internal constant FEE = 50;
    int24 internal constant TICK_SPACING = 60;
    uint160 internal constant SQRT_PRICE_1_1 = 79228162514264337593543950336; // 1:1
    uint256 internal constant ETH_PER_POOL = 0.01 ether;
    uint256 internal constant DEFAULT_STABLE_PER_POOL = 1e6; // 1 stable (6 decimals)

    function _poolKey(address stable) internal pure returns (PoolKey memory key) {
        key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(stable),
            fee: FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(address(0))
        });
    }

    function _initializePoolIfNeeded(IPoolManager manager, PoolKey memory key) internal {
        try manager.initialize(key, SQRT_PRICE_1_1) {
            console.log("Initialized pool for stable:", Currency.unwrap(key.currency1));
        } catch {
            console.log("Pool already initialized for stable:", Currency.unwrap(key.currency1));
        }
    }

    function _seedPool(PoolModifyLiquidityTest router, PoolKey memory key, uint256 ethAmount, uint256 stableAmount)
        internal
    {
        int24 tickLower = TickMath.minUsableTick(TICK_SPACING);
        int24 tickUpper = TickMath.maxUsableTick(TICK_SPACING);

        uint128 liquidity = LiquidityAmounts.getLiquidityForAmounts(
            SQRT_PRICE_1_1,
            TickMath.getSqrtPriceAtTick(tickLower),
            TickMath.getSqrtPriceAtTick(tickUpper),
            ethAmount,
            stableAmount
        );
        require(liquidity > 0, "Zero liquidity");

        ModifyLiquidityParams memory params = ModifyLiquidityParams({
            tickLower: tickLower,
            tickUpper: tickUpper,
            liquidityDelta: int256(uint256(liquidity)),
            salt: bytes32(0)
        });

        router.modifyLiquidity{value: ethAmount}(key, params, "");
    }

    function run() external {
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");
        uint256 stablePerPool = vm.envOr("STABLE_PER_POOL", DEFAULT_STABLE_PER_POOL);

        IPoolManager manager = IPoolManager(POOL_MANAGER);
        PoolKey memory usdtEthKey = _poolKey(USDT);
        PoolKey memory usdcEthKey = _poolKey(USDC);

        vm.startBroadcast(privateKey);

        // Initialize both ETH/stable pools if needed.
        _initializePoolIfNeeded(manager, usdtEthKey);
        _initializePoolIfNeeded(manager, usdcEthKey);

        // Deploy helper router for modifyLiquidity unlock flow.
        PoolModifyLiquidityTest router = new PoolModifyLiquidityTest(manager);

        // Approve stables to router so it can settle currency1 deltas.
        IERC20(USDT).approve(address(router), type(uint256).max);
        IERC20(USDC).approve(address(router), type(uint256).max);

        _seedPool(router, usdtEthKey, ETH_PER_POOL, stablePerPool);
        _seedPool(router, usdcEthKey, ETH_PER_POOL, stablePerPool);

        vm.stopBroadcast();

        console.log("=== Pools seeded ===");
        console.log("Router:", address(router));
        console.log("ETH per pool:", ETH_PER_POOL);
        console.log("Stable per pool:", stablePerPool);
    }
}
