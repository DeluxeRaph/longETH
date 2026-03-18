// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {YieldHub} from "../src/YieldHub.sol";
import {MorphoVaultV2Adapter} from "../src/MorphoVaultV2Adapter.sol";
import {ERC20Mock} from "./mocks/ERC20Mock.sol";
import {ERC4626VaultMock} from "./mocks/ERC4626VaultMock.sol";

contract YieldHubTest is Test {
    YieldHub internal hub;
    ERC20Mock internal usdc;
    ERC20Mock internal usdt;
    ERC20Mock internal weth;
    ERC4626VaultMock internal usdcVaultA;
    ERC4626VaultMock internal usdcVaultB;
    ERC4626VaultMock internal usdtVault;
    ERC4626VaultMock internal wethVault;
    MorphoVaultV2Adapter internal usdcAdapterA;
    MorphoVaultV2Adapter internal usdcAdapterB;
    MorphoVaultV2Adapter internal usdtAdapter;
    MorphoVaultV2Adapter internal wethAdapter;

    address internal admin = makeAddr("admin");
    address internal stableController = makeAddr("longEth");
    address internal wethController = makeAddr("ethEngine");
    bytes32 internal constant SRC_A = keccak256("A");
    bytes32 internal constant SRC_B = keccak256("B");

    function setUp() public {
        vm.prank(admin);
        hub = new YieldHub(admin, 1 days);

        usdc = new ERC20Mock("USDC", "USDC", 0);
        usdt = new ERC20Mock("USDT0", "USDT0", 0);
        weth = new ERC20Mock("WETH", "WETH", 0);

        usdcVaultA = new ERC4626VaultMock(usdc);
        usdcVaultB = new ERC4626VaultMock(usdc);
        usdtVault = new ERC4626VaultMock(usdt);
        wethVault = new ERC4626VaultMock(weth);

        usdcAdapterA = new MorphoVaultV2Adapter(address(hub), address(usdc), address(usdcVaultA));
        usdcAdapterB = new MorphoVaultV2Adapter(address(hub), address(usdc), address(usdcVaultB));
        usdtAdapter = new MorphoVaultV2Adapter(address(hub), address(usdt), address(usdtVault));
        wethAdapter = new MorphoVaultV2Adapter(address(hub), address(weth), address(wethVault));

        vm.startPrank(admin);
        hub.setAssetController(address(usdc), stableController);
        hub.setAssetController(address(usdt), stableController);
        hub.setAssetController(address(weth), wethController);

        hub.addSource(address(usdc), SRC_A, address(usdcAdapterA), type(uint256).max);
        hub.addSource(address(usdc), SRC_B, address(usdcAdapterB), type(uint256).max);
        hub.addSource(address(usdt), SRC_A, address(usdtAdapter), type(uint256).max);
        hub.addSource(address(weth), SRC_A, address(wethAdapter), type(uint256).max);

        hub.queueActivation(address(usdc), SRC_A, uint64(block.timestamp + 1 days));
        hub.queueActivation(address(usdt), SRC_A, uint64(block.timestamp + 1 days));
        hub.queueActivation(address(weth), SRC_A, uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 1 days);
        hub.activateSource(address(usdc), SRC_A);
        hub.activateSource(address(usdt), SRC_A);
        hub.activateSource(address(weth), SRC_A);
        vm.stopPrank();
    }

    function test_perAssetControllerEnforced() public {
        usdc.mint(wethController, 100e6);
        vm.startPrank(wethController);
        usdc.approve(address(hub), 100e6);
        vm.expectRevert(YieldHub.UnauthorizedController.selector);
        hub.deposit(address(usdc), 100e6);
        vm.stopPrank();

        usdc.mint(stableController, 100e6);
        vm.startPrank(stableController);
        usdc.approve(address(hub), 100e6);
        hub.deposit(address(usdc), 100e6);
        vm.stopPrank();

        assertEq(hub.totalManagedAssets(address(usdc)), 100e6);
    }

    function test_pauseBlocksDepositWithdraw() public {
        usdc.mint(stableController, 100e6);
        vm.prank(stableController);
        usdc.approve(address(hub), 100e6);

        vm.prank(admin);
        hub.setAssetPaused(address(usdc), true);

        vm.prank(stableController);
        vm.expectRevert(YieldHub.AssetPaused.selector);
        hub.deposit(address(usdc), 100e6);
    }

    function test_migrateAssetPreservesManagedAssets() public {
        usdc.mint(stableController, 500e6);
        vm.startPrank(stableController);
        usdc.approve(address(hub), 500e6);
        hub.deposit(address(usdc), 500e6);
        vm.stopPrank();

        vm.startPrank(admin);
        hub.queueActivation(address(usdc), SRC_B, uint64(block.timestamp + 1 days));
        vm.warp(block.timestamp + 1 days);
        hub.setAssetPaused(address(usdc), true);
        uint256 pre = hub.totalManagedAssets(address(usdc));
        hub.migrateAsset(address(usdc), SRC_A, SRC_B, 500e6);
        hub.activateSource(address(usdc), SRC_B);
        hub.setAssetPaused(address(usdc), false);
        vm.stopPrank();

        uint256 post = hub.totalManagedAssets(address(usdc));
        assertGe(post, pre);
    }
}

