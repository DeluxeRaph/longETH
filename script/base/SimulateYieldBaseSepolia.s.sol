// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPool} from "aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {LongETH} from "../../src/LongETH.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

/**
 * @notice Supplies USDC/USDT into Aave (not on behalf of the hook by default).
 * @dev Default `onBehalfOf` is the broadcaster wallet. You can override via `ON_BEHALF`.
 *
 * Usage:
 * forge script script/SimulateYieldBaseSepolia.s.sol:SimulateYieldBaseSepolia --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Optional env vars:
 * - YIELD_USDC (default: 1e6 = 1 USDC)
 * - YIELD_USDT (default: 1e6 = 1 USDT)
 * - ON_BEHALF (default: broadcaster wallet)
 */
contract SimulateYieldBaseSepolia is Script {
    address internal constant AAVE_V3_POOL = 0x8bAB6d1b75f19e9eD9fCe8b9BD338844fF79aE27;
    address internal constant LONG_ETH_HOOK = 0x92670c235dd4B6652a4869605F98Bd89a46bA8C0;
    address internal constant USDC = 0xba50Cd2A20f6DA35D788639E581bca8d0B5d4D5f;
    address internal constant USDT = 0x0a215D8ba66387DCA84B284D18c3B4ec3de6E54a;

    uint256 internal constant DEFAULT_YIELD_USDC = 1e6; // 1 USDC
    uint256 internal constant DEFAULT_YIELD_USDT = 1e6; // 1 USDT

    function run() external {
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");
        uint256 yieldUsdc = vm.envOr("YIELD_USDC", DEFAULT_YIELD_USDC);
        uint256 yieldUsdt = vm.envOr("YIELD_USDT", DEFAULT_YIELD_USDT);
        address sender = vm.addr(privateKey);
        address onBehalf = vm.envOr("ON_BEHALF", sender);

        LongETH hook = LongETH(payable(LONG_ETH_HOOK));
        IPool pool = IPool(AAVE_V3_POOL);
        IERC20 usdc = IERC20(USDC);
        IERC20 usdt = IERC20(USDT);

        uint256 beforeUsdc = hook.getAmountInYieldSource(Currency.wrap(USDC));
        uint256 beforeUsdt = hook.getAmountInYieldSource(Currency.wrap(USDT));

        vm.startBroadcast(privateKey);

        if (yieldUsdc > 0) {
            usdc.approve(AAVE_V3_POOL, yieldUsdc);
            pool.supply(USDC, yieldUsdc, onBehalf, 0);
        }

        if (yieldUsdt > 0) {
            usdt.approve(AAVE_V3_POOL, yieldUsdt);
            pool.supply(USDT, yieldUsdt, onBehalf, 0);
        }

        vm.stopBroadcast();

        uint256 afterUsdc = hook.getAmountInYieldSource(Currency.wrap(USDC));
        uint256 afterUsdt = hook.getAmountInYieldSource(Currency.wrap(USDT));

        console.log("=== Simulated Yield Supply ===");
        console.log("Hook:", LONG_ETH_HOOK);
        console.log("Supplier:", sender);
        console.log("On behalf of:", onBehalf);
        console.log("USDC supplied:", yieldUsdc);
        console.log("USDT supplied:", yieldUsdt);
        console.log("USDC in hook before:", beforeUsdc);
        console.log("USDC in hook after :", afterUsdc);
        console.log("USDT in hook before:", beforeUsdt);
        console.log("USDT in hook after :", afterUsdt);

        if (onBehalf != LONG_ETH_HOOK) {
            console.log("Note: onBehalf is not hook, so hook balances may not increase.");
        }
    }
}
