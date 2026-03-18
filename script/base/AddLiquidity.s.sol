// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LongETH} from "../../src/longETH.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/**
 * Script to add liquidity to the LongETH amm
 *
 * Usage:
 * forge script script/AddLiquidity.s.sol:AddLiquidityScript --rpc-url "https://base-sepolia.g.alchemy.com/v2/Qhkyzs-TjGLfjAGvdkr0K" --broadcast -vvvv
 */
contract AddLiquidityScript is Script {
    // Base Sepolia addresses (Base Sepolia chain ID: 84532)
    address internal constant USDC = 0xba50Cd2A20f6DA35D788639E581bca8d0B5d4D5f;
    address internal constant USDT = 0x0a215D8ba66387DCA84B284D18c3B4ec3de6E54a;
    address internal constant LONG_ETH_HOOK = 0x92670c235dd4B6652a4869605F98Bd89a46bA8C0;

    // Amounts to deposit (6 decimals for stablecoins)
    uint256 internal constant AMOUNT_USDC = 10 * 1e6; // 10 USDC
    uint256 internal constant AMOUNT_USDT = 10 * 1e6; // 10 USDT

    address internal constant OWNER = 0x0CD090fb4bb72Fa55189e540Fa815a0612FDf09b;

    LongETH public longEth;
    IERC20 public usdc;
    IERC20 public usdt;

    function setUp() public {
        longEth = LongETH(payable(LONG_ETH_HOOK));
        usdc = IERC20(USDC);
        usdt = IERC20(USDT);
    }

    function run() public {
        vm.startBroadcast(vm.envUint("DEV_PRIVATE_KEY"));

        console.log("====================");
        console.log("Add Liquidity Script");
        console.log("====================");
        console.log("LongETH Hook:", LONG_ETH_HOOK);
        console.log("USDC Address:", address(usdc));
        console.log("USDT Address:", address(usdt));
        console.log("Amount USDC:", AMOUNT_USDC);
        console.log("Amount USDT:", AMOUNT_USDT);
        console.log("====================");

        // Check balances
        uint256 usdcBalance = usdc.balanceOf(OWNER);
        uint256 usdtBalance = usdt.balanceOf(OWNER);

        console.log("Deployer USDC Balance:", usdcBalance);
        console.log("Deployer USDT Balance:", usdtBalance);

        // Preview shares that will be minted
        console.log("Previewing deposit...");
        uint256 shares = longEth.previewDeposit(AMOUNT_USDC, AMOUNT_USDT);
        console.log("Shares to be minted:", shares);

        // Check current allowances
        uint256 usdcAllowance = usdc.allowance(OWNER, address(longEth));
        uint256 usdtAllowance = usdt.allowance(OWNER, address(longEth));

        console.log("Current USDC Allowance:", usdcAllowance);
        console.log("Current USDT Allowance:", usdtAllowance);

        // Approve tokens if needed
        if (usdcAllowance < AMOUNT_USDC) {
            console.log("Approving USDC...");
            usdc.approve(address(longEth), AMOUNT_USDC);
            console.log("USDC approved");
        }

        if (usdtAllowance < AMOUNT_USDT) {
            console.log("Approving USDT...");
            usdt.approve(address(longEth), AMOUNT_USDT);
            console.log("USDT approved");
        }

        // Get balances before
        uint256 sharesBefore = longEth.balanceOf(OWNER);
        uint256 totalSupplyBefore = longEth.totalSupply();

        console.log("====================");
        console.log("Before Add Liquidity");
        console.log("====================");
        console.log("Deployer Shares:", sharesBefore);
        console.log("Total Supply:", totalSupplyBefore);
        console.log("====================");

        // Add liquidity
        console.log("Adding liquidity...");
        longEth.addLiquidity(shares);
        console.log("Liquidity added successfully!");

        // Get balances after
        uint256 sharesAfter = longEth.balanceOf(OWNER);
        uint256 totalSupplyAfter = longEth.totalSupply();
        uint256 sharesMinted = sharesAfter - sharesBefore;

        console.log("====================");
        console.log("After Add Liquidity");
        console.log("====================");
        console.log("Deployer Shares:", sharesAfter);
        console.log("Shares Minted:", sharesMinted);
        console.log("Total Supply:", totalSupplyAfter);
        console.log("====================");

        // Verify shares were minted
        require(sharesMinted == shares, "Shares minted mismatch");
        require(sharesAfter > sharesBefore, "No shares were minted");

        console.log("====================");
        console.log("Add Liquidity Complete!");
        console.log("====================");

        vm.stopBroadcast();
    }
}
