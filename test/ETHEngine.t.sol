// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ETHEngine} from "../src/ETHEngine.sol";
import {AaveMock} from "./mocks/AaveMock.sol";
import {ERC20Mock} from "./mocks/ERC20Mock.sol";
import {YieldHubMock} from "./mocks/YieldHubMock.sol";
import {SwapRouterMock} from "./mocks/SwapRouterMock.sol";

contract ETHEngineTest is Test {
    ETHEngine internal engine;

    address internal owner = makeAddr("owner");
    address internal controller = makeAddr("controller");
    address internal alice = makeAddr("alice");

    ERC20Mock internal usdc;
    ERC20Mock internal usdt0;
    ERC20Mock internal weth;
    ERC20Mock internal aWeth;
    AaveMock internal wethPool;
    YieldHubMock internal hub;
    SwapRouterMock internal router;

    function setUp() public {
        usdc = new ERC20Mock("USD Coin", "USDC", 0);
        usdt0 = new ERC20Mock("USDT0", "USDT0", 0);
        weth = new ERC20Mock("Wrapped Ether", "WETH", 0);
        aWeth = new ERC20Mock("Aave WETH", "aWETH", 0);
        wethPool = new AaveMock(address(weth), address(aWeth));
        hub = new YieldHubMock();
        router = new SwapRouterMock();

        hub.setSource(address(weth), address(wethPool));

        vm.prank(owner);
        engine = new ETHEngine(owner, address(usdc), address(usdt0));

        vm.startPrank(owner);
        engine.setController(controller);
        engine.setYieldHub(address(hub), address(weth));
        engine.setSwapRouter(address(router));
        engine.setSwapFeeTier(address(usdc), 500);
        engine.setSwapFeeTier(address(usdt0), 500);
        vm.stopPrank();
    }

    function test_harvestFees_supportsBothStableAssets() public {
        vm.startPrank(controller);
        engine.harvestFees(address(usdc), 1_000e6);
        engine.harvestFees(address(usdt0), 500e6);
        vm.stopPrank();

        assertEq(engine.pendingFees(address(usdc)), 1_000e6);
        assertEq(engine.pendingFees(address(usdt0)), 500e6);
    }

    function test_buyEth_depositsBoughtWethAndTracksPrincipal() public {
        usdc.mint(address(engine), 1_000e6);

        vm.prank(controller);
        engine.harvestFees(address(usdc), 1_000e6);

        weth.mint(address(router), 1 ether);
        router.setAmountOut(1 ether);

        vm.prank(owner);
        uint256 bought = engine.buyEth(address(usdc), 1_000e6, 0.9 ether);

        assertEq(bought, 1 ether);
        assertEq(engine.ethPrincipal(), 1 ether);
        assertEq(engine.pendingFees(address(usdc)), 0);
        assertEq(hub.totalManagedAssets(address(weth)), 1 ether);
    }

    function test_buyEth_revertsWhenOutputTooLow() public {
        usdc.mint(address(engine), 1_000e6);

        vm.prank(controller);
        engine.harvestFees(address(usdc), 1_000e6);

        weth.mint(address(router), 0.5 ether);
        router.setAmountOut(0.5 ether);

        vm.expectRevert(ETHEngine.BuyFailed.selector);
        vm.prank(owner);
        engine.buyEth(address(usdc), 1_000e6, 0.9 ether);
    }

    function test_harvestEthYield_withZeroShares_rollsIntoPrincipal() public {
        vm.prank(owner);
        engine.reportEthYield(1 ether);

        vm.prank(owner);
        engine.harvestEthYield();

        assertEq(engine.ethPrincipal(), 1 ether);
        assertEq(engine.pendingEthYield(alice), 0);
    }

    function test_claimEthYield_usesAccumulatorDebtModel() public {
        vm.prank(controller);
        engine.syncPoolState(0, 100);

        vm.prank(controller);
        engine.setUserShares(alice, 100);

        weth.mint(address(wethPool), 2 ether);
        wethPool.setTotalUnderlyingBalance(2 ether);
        aWeth.mint(address(hub), 2 ether);

        vm.prank(owner);
        engine.reportEthYield(2 ether);

        vm.prank(owner);
        engine.harvestEthYield();

        uint256 aliceBefore = weth.balanceOf(alice);
        vm.prank(alice);
        uint256 claimed = engine.claimEthYield(alice);

        assertEq(claimed, 2 ether);
        assertEq(weth.balanceOf(alice) - aliceBefore, 2 ether);
        assertEq(engine.userUnclaimedEth(alice), 0);
    }
}
