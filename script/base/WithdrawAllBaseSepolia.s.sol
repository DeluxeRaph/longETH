// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LongETH} from "../../src/LongETH.sol";

contract WithdrawAllBaseSepolia is Script {
    address internal constant DEFAULT_LONG_ETH_HOOK = 0x92670c235dd4B6652a4869605F98Bd89a46bA8C0;

    function run() external {
        uint256 privateKey = vm.envUint("DEV_PRIVATE_KEY");
        address sender = vm.addr(privateKey);
        address hookAddress = vm.envOr("LONG_ETH_HOOK", DEFAULT_LONG_ETH_HOOK);

        LongETH hook = LongETH(payable(hookAddress));
        uint256 shares = hook.balanceOf(sender);
        require(shares > 0, "No shares to withdraw");

        (uint256 preview0, uint256 preview1) = hook.previewRedeem(shares);
        uint256 pendingEth = hook.pendingEthYield(sender);

        console.log("=== Withdraw All ===");
        console.log("Hook:", hookAddress);
        console.log("Sender:", sender);
        console.log("Shares:", shares);
        console.log("Preview USDC (amount0):", preview0);
        console.log("Preview USDT (amount1):", preview1);
        console.log("Pending ETH yield:", pendingEth);

        vm.startBroadcast(privateKey);
        hook.removeLiquidity(shares);
        vm.stopBroadcast();

        uint256 remainingShares = hook.balanceOf(sender);
        console.log("Remaining shares:", remainingShares);
    }
}
