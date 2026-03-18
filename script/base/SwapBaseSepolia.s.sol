// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {PoolSwapTest} from "@uniswap/v4-core/src/test/PoolSwapTest.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {LongETH} from "../../src/LongETH.sol";

contract SwapBaseSepolia is Script {
    address internal constant POOL_MANAGER = 0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408;
    address internal constant LONG_ETH_HOOK = 0x92670c235dd4B6652a4869605F98Bd89a46bA8C0;

    address internal constant USDT = 0x0a215D8ba66387DCA84B284D18c3B4ec3de6E54a;
    address internal constant USDC = 0xba50Cd2A20f6DA35D788639E581bca8d0B5d4D5f;

    uint24 internal constant POOL_FEE = 1000;
    int24 internal constant TICK_SPACING = 60;
    uint256 internal constant DEFAULT_SWAP_AMOUNT = 1e6; // 1 USDC (6 decimals)

    function _buildPoolKey() internal pure returns (PoolKey memory key) {
        Currency usdtCurrency = Currency.wrap(USDT);
        Currency usdcCurrency = Currency.wrap(USDC);
        (Currency currency0, Currency currency1) =
            usdtCurrency < usdcCurrency ? (usdtCurrency, usdcCurrency) : (usdcCurrency, usdtCurrency);

        key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: POOL_FEE,
            tickSpacing: TICK_SPACING,
            hooks: IHooks(LONG_ETH_HOOK)
        });
    }

    function run() external {
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");
        uint256 amountIn = vm.envOr("SWAP_AMOUNT_USDC", DEFAULT_SWAP_AMOUNT);
        PoolKey memory key = _buildPoolKey();

        LongETH hook = LongETH(payable(LONG_ETH_HOOK));

        uint256 ethPrincipalBefore = hook.ethPrincipal();
        uint256 ethInYieldBefore = hook.getAmountInYieldSource(Currency.wrap(address(0)));

        vm.startBroadcast(privateKey);

        // Swap helper that handles unlock callback + settle/take flows.
        PoolSwapTest swapRouter = new PoolSwapTest(IPoolManager(POOL_MANAGER));

        // USDC is input token for oneForZero swap (currency1 -> currency0).
        IERC20(USDC).approve(address(swapRouter), amountIn);

        BalanceDelta delta = swapRouter.swap(
            key,
            SwapParams({
                zeroForOne: false, // currency1 (USDC) -> currency0 (USDT)
                amountSpecified: -int256(amountIn), // exact input
                sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );

        vm.stopBroadcast();

        uint256 ethPrincipalAfter = hook.ethPrincipal();
        uint256 ethInYieldAfter = hook.getAmountInYieldSource(Currency.wrap(address(0)));

        console.log("=== Swap Executed ===");
        console.log("Sender:", vm.addr(privateKey));
        console.log("Swap Router:", address(swapRouter));
        console.log("Input USDC:", amountIn);
        console.log("delta.amount0() (USDT signed):", delta.amount0());
        console.log("delta.amount1() (USDC signed):", delta.amount1());
        console.log("ETH principal before:", ethPrincipalBefore);
        console.log("ETH principal after :", ethPrincipalAfter);
        console.log("ETH in yield before :", ethInYieldBefore);
        console.log("ETH in yield after  :", ethInYieldAfter);
    }
}
