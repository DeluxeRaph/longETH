// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console} from "forge-std/console.sol";

// External imports
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {CustomRevert} from "@uniswap/v4-core/src/libraries/CustomRevert.sol";
import {BaseHook} from "v4-periphery/src/utils/BaseHook.sol";
import {IPool} from "aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {AaveMock} from "./mocks/AaveMock.sol";
import {WrappedTokenGatewayV3Mock} from "./mocks/WrappedTokenGatewayV3Mock.sol";
import {YieldHubMock} from "./mocks/YieldHubMock.sol";
import {WETH} from "solmate/src/tokens/WETH.sol";
// Internal imports
import {LongETH} from "../src/LongETH.sol";
import {ETHEngine} from "../src/ETHEngine.sol";
import {HookTest} from "./utils/HookTest.sol";
import {BalanceDeltaAssertions} from "./utils/BalanceDeltaAssertions.sol";
import {ERC20Mock} from "./mocks/ERC20Mock.sol";

contract LongETHTest is HookTest, BalanceDeltaAssertions {
    using StateLibrary for IPoolManager;
    using SafeCast for *;
    using Math for *;

    LongETH hook;

    IPool yieldSource0 = IPool(makeAddr("yieldSource0"));
    IPool yieldSource1 = IPool(makeAddr("yieldSource1"));
    IPool yieldSourceETH = IPool(makeAddr("yieldSourceETH"));
    address ethGateway;
    YieldHubMock yieldHub;
    WETH weth;

    // 0 initial supply so AaveMock pro-rata model gives 1:1 on first deposit (no phantom shares)
    ERC20Mock aToken0 = new ERC20Mock("aToken0", "aToken0", 0);
    ERC20Mock aToken1 = new ERC20Mock("aToken1", "aToken1", 0);
    ERC20Mock aTokenETH = new ERC20Mock("aTokenETH", "aTokenETH", 0);

    PoolKey noHookKey;

    address owner = makeAddr("owner");

    address lp1 = makeAddr("lp1");
    address lp2 = makeAddr("lp2");

    uint24 fee = 1000; // 0.1%

    Currency internal constant MOCK_ETH = Currency.wrap(address(0));
    uint256 internal constant MOCK_ETH_LIQUIDITY_AMOUNT = 1 ether;

    PoolKey public usdcEthPoolKey;
    PoolKey public usdtEthPoolKey;

    function setUp() public {
        deployFreshManagerAndRouters();
        deployMintAndApprove2Currencies();

        yieldSource0 = IPool(new AaveMock(Currency.unwrap(currency0), address(aToken0)));
        yieldSource1 = IPool(new AaveMock(Currency.unwrap(currency1), address(aToken1)));
        weth = new WETH();
        yieldSourceETH = IPool(new AaveMock(address(weth), address(aTokenETH)));
        ethGateway = address(new WrappedTokenGatewayV3Mock(address(weth), yieldSourceETH, address(aTokenETH)));

        hook = LongETH(
            payable(
                address(
                    uint160(
                        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
                            | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
                    )
                )
            )
        );
        deployCodeTo(
            "src/LongETH.sol:LongETH",
            abi.encode(address(manager), owner, Currency.unwrap(currency0), Currency.unwrap(currency1)),
            address(hook)
        );

        (key,) = initPool(currency0, currency1, IHooks(address(hook)), fee, SQRT_PRICE_1_1);
        (noHookKey,) = initPool(currency0, currency1, IHooks(address(0)), fee, SQRT_PRICE_1_1);

        // initialize pools with stables and ETH (6-arg initPool: fee, tickSpacing, sqrtPriceX96)
        (usdcEthPoolKey,) = initPool(MOCK_ETH, currency0, IHooks(address(0)), 50, 60, SQRT_PRICE_1_1);
        (usdtEthPoolKey,) = initPool(MOCK_ETH, currency1, IHooks(address(0)), 50, 60, SQRT_PRICE_1_1);

        vm.label(Currency.unwrap(currency0), "currency0");
        vm.label(Currency.unwrap(currency1), "currency1");

        yieldHub = new YieldHubMock();
        yieldHub.setSource(Currency.unwrap(currency0), address(yieldSource0));
        yieldHub.setSource(Currency.unwrap(currency1), address(yieldSource1));
        yieldHub.setSource(address(weth), address(yieldSourceETH));

        vm.prank(owner);
        hook.setYieldHub(address(yieldHub));

        _fund([address(manager), address(this), lp1, lp2], [currency0, currency1], 1e30);

        _approveCurrencies(
            [address(this), lp1, lp2],
            [currency0, currency1],
            [address(manager), address(hook), address(swapRouter), address(modifyLiquidityRouter)]
        );
    }

    function _fund(address[4] memory addresses, Currency[2] memory currencies, uint256 amount) internal {
        for (uint256 i = 0; i < addresses.length; i++) {
            for (uint256 j = 0; j < currencies.length; j++) {
                deal(Currency.unwrap(currencies[j]), addresses[i], amount);
            }
        }
    }

    function _approveCurrencies(address[3] memory approvers, Currency[2] memory currencies, address[4] memory spenders)
        internal
    {
        // make `approvers` approve `currencies` to `spenders`
        for (uint256 i = 0; i < approvers.length; i++) {
            vm.startPrank(approvers[i]);
            for (uint256 j = 0; j < currencies.length; j++) {
                for (uint256 k = 0; k < spenders.length; k++) {
                    IERC20(Currency.unwrap(currencies[j])).approve(spenders[k], type(uint256).max);
                }
            }
            vm.stopPrank();
        }
    }

    /// @dev Approve and add yield in one step (caller must hold the tokens).
    function _addYieldToSource(IPool yieldSource, Currency currency, uint256 amount) internal {
        IERC20(Currency.unwrap(currency)).approve(address(yieldSource), amount);
        AaveMock(payable(address(yieldSource))).addYield(amount);
    }

    /// @dev Add yield to the ETH (WETH) pool so LPs can receive ETH yield. Uses WETH; caller gets WETH via deal.
    function _addYieldToEthPool(uint256 amount) internal {
        deal(address(weth), address(this), amount);
        IERC20(address(weth)).approve(address(yieldSourceETH), amount);
        AaveMock(payable(address(yieldSourceETH))).addYield(amount);
    }

    // -- INITIALIZING -- //

    function test_initialize_already_initialized_reverts() public {
        vm.expectRevert(
            abi.encodeWithSelector(
                CustomRevert.WrappedError.selector,
                address(hook), // target
                bytes4(BaseHook.beforeInitialize.selector), // selector (beforeInitialize)
                abi.encodeWithSelector(LongETH.AlreadyInitialized.selector), // reason
                hex"a9e35b2f" // details
            )
        );
        initPool(currency0, currency1, IHooks(address(hook)), fee, SQRT_PRICE_1_1);
    }

    // function test_initialize_native_currency_reverts() public {
    //     vm.expectRevert(
    //         abi.encodeWithSelector(
    //             CustomRevert.WrappedError.selector,
    //             address(hook),
    //             IHooks.beforeInitialize.selector,
    //             abi.encodeWithSelector(LongETHHook.UnsupportedCurrency.selector),
    //             abi.encodeWithSelector(Hooks.HookCallFailed.selector),
    //             hex"a9e35b2f"
    //         )
    //     );
    //     initPool(Currency.wrap(address(0)), currency1, IHooks(address(hook)), fee, SQRT_PRICE_1_1);
    // }

    // -- ADDING -- //

    function test_add_uninitialized_reverts() public {
        uint160 hookFlags = uint160(
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
                | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        );
        LongETH newHook = LongETH(
            payable(address(hookFlags + 0x10000000000000000000000000000000)) // generate a different address
        );
        deployCodeTo(
            "src/LongETH.sol:LongETH",
            abi.encode(address(manager), owner, Currency.unwrap(currency0), Currency.unwrap(currency1)),
            address(newHook)
        );
        vm.expectRevert(LongETH.NotInitialized.selector);
        newHook.addLiquidity(1e15);
    }

    function test_add_zero_reverts() public {
        vm.expectRevert(LongETH.ZeroShares.selector);
        hook.addLiquidity(0);
    }

    function testFuzz_add_singleLP(uint128 shares) public {
        shares = uint128(bound(shares, 1e12, 1e20));

        console.log("=== TEST START ===");
        console.log("Input shares:", shares);

        uint256 lpAmount0Before = IERC20(Currency.unwrap(currency0)).balanceOf(address(this));
        uint256 lpAmount1Before = IERC20(Currency.unwrap(currency1)).balanceOf(address(this));

        console.log("LP token0 balance before:", lpAmount0Before);
        console.log("LP token1 balance before:", lpAmount1Before);

        uint256 amount0InYieldSource0Before = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource1Before = hook.getAmountInYieldSource(currency1);

        console.log("Amount in yield source 0 BEFORE:", amount0InYieldSource0Before);
        console.log("Amount in yield source 1 BEFORE:", amount1InYieldSource1Before);

        (uint256 previewedAmount0, uint256 previewedAmount1) = hook.previewMint(shares);

        console.log("previewMint amount0:", previewedAmount0);
        console.log("previewMint amount1:", previewedAmount1);

        BalanceDelta delta = hook.addLiquidity(shares);

        console.log("delta.amount0():", uint256(uint128(-delta.amount0())));
        console.log("delta.amount1():", uint256(uint128(-delta.amount1())));

        assertEq((-delta.amount0()).toUint256(), previewedAmount0, "Delta.amount0() != amount0");
        assertEq((-delta.amount1()).toUint256(), previewedAmount1, "Delta.amount1() != amount1");

        uint256 lpAmount0After = IERC20(Currency.unwrap(currency0)).balanceOf(address(this));
        uint256 lpAmount1After = IERC20(Currency.unwrap(currency1)).balanceOf(address(this));

        console.log("LP token0 balance after:", lpAmount0After);
        console.log("LP token1 balance after:", lpAmount1After);

        uint256 amount0InYieldSource0After = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource1After = hook.getAmountInYieldSource(currency1);

        console.log("Amount in yield source 0 AFTER:", amount0InYieldSource0After);
        console.log("Amount in yield source 1 AFTER:", amount1InYieldSource1After);
        console.log("Expected yield source 0:", amount0InYieldSource0Before + previewedAmount0);

        assertEq(lpAmount0After, lpAmount0Before - previewedAmount0, "lpAmount0After != lpAmount0Before - amount0");
        assertEq(lpAmount1After, lpAmount1Before - previewedAmount1, "lpAmount1After != lpAmount1Before - amount1");

        assertEq(
            amount0InYieldSource0After,
            amount0InYieldSource0Before + previewedAmount0,
            "Amount0InYieldSource0After != Amount0InYieldSource0Before + Amount0"
        );
        assertEq(
            amount1InYieldSource1After,
            amount1InYieldSource1Before + previewedAmount1,
            "amount1InYieldSource1After != amount1InYieldSource1Before + amount1"
        );

        uint256 obtainedShares = hook.balanceOf(address(this));
        assertEq(obtainedShares, hook.totalSupply(), "obtained shares != total supply");
    }

    function test_add_multipleLP() public {
        uint128 shareslp1 = 1e18;
        uint128 shareslp2 = 1e18;

        vm.prank(lp1);
        BalanceDelta addDeltalp1 = hook.addLiquidity(shareslp1);

        vm.prank(lp2);
        BalanceDelta addDeltalp2 = hook.addLiquidity(shareslp2);

        // both must have paid the same amount of assets
        assertEq(addDeltalp1, addDeltalp2);

        // both must have received the same amount of assets
        assertEq(hook.balanceOf(lp1), hook.balanceOf(lp2));

        // total supply should be the sum of the shares
        assertEq(hook.totalSupply(), shareslp1 + shareslp2);
    }

    function test_add_swap_add_multipleLP() public {
        // both lps want equal amount of shares
        uint128 shareslp1 = 1e18;
        uint128 shareslp2 = 1e18;

        vm.prank(lp1);
        BalanceDelta addDeltalp1 = hook.addLiquidity(shareslp1);

        swap(key, true, 1e15, ZERO_BYTES);
        // perform another swap to rebalance the pool
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);

        vm.prank(lp2);
        BalanceDelta addDeltalp2 = hook.addLiquidity(shareslp2);

        // both must have received the same amount of shares
        assertEq(hook.balanceOf(lp1), hook.balanceOf(lp2));

        // lp2 must have deposited more assets than lp1 to achieve the same shares
        assertGt(-addDeltalp2.amount0(), -addDeltalp1.amount0());
        assertGt(-addDeltalp2.amount1(), -addDeltalp1.amount1());

        // total supply should be the sum of the shares
        assertEq(hook.totalSupply(), shareslp1 + shareslp2);
    }

    function test_add_yieldsGrowth_add_multipleLP() public {
        uint128 shareslp1 = 1e18;
        uint128 shareslp2 = 1e18;

        vm.prank(lp1);
        BalanceDelta addDeltalp1 = hook.addLiquidity(shareslp1);

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

        // Simulate yield: _addYieldToSource approves and calls addYield (pulls tokens, adds to pool total)
        uint256 yield0 = amount0InYieldSource * 10 / 100;
        uint256 yield1 = amount1InYieldSource * 20 / 100;
        _addYieldToSource(yieldSource0, currency0, yield0);
        _addYieldToSource(yieldSource1, currency1, yield1);

        BalanceDelta addDeltalp2 = hook.addLiquidity(shareslp2);

        // In order to obtain the same shares as lp1, lp2 must deposit ~10% more currency0 and ~20% more currency1
        // Use tolerance for pro-rata rounding in AaveMock (share-based model)
        assertApproxEqAbs(-addDeltalp2.amount0(), -addDeltalp1.amount0() * 110 / 100, 50);
        assertApproxEqAbs(-addDeltalp2.amount1(), -addDeltalp1.amount1() * 120 / 100, 50);

        // total supply should be the sum of the shares
        assertEq(hook.totalSupply(), shareslp1 + shareslp2);
    }

    // function test_add_yieldsDecay_add_multipleLP() public {
    //     uint128 shareslp1 = 1e18;
    //     uint128 shareslp2 = 1e18;

    //     vm.prank(lp1);
    //     BalanceDelta addDeltalp1 = hook.addLiquidity(shareslp1);

    //     uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
    //     uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

    //     // yield1 decays by 10%
    //     hook.burnYieldSourcesBalance(currency0, amount0InYieldSource * 10 / 100);
    //     // yield2 decays by 20%
    //     hook.burnYieldSourcesBalance(currency1, amount1InYieldSource * 20 / 100);

    //     BalanceDelta addDeltalp2 = hook.addLiquidity(shareslp2);

    //     // in order to obtain the same shares as lp1, lp2 must deposit 10% less currency0 and 20% less currency1
    //     assertApproxEqAbs(-addDeltalp2.amount0(), -addDeltalp1.amount0() * 90 / 100, 1);
    //     assertApproxEqAbs(-addDeltalp2.amount1(), -addDeltalp1.amount1() * 80 / 100, 1);

    //     // total supply should be the sum of the shares
    //     assertEq(hook.totalSupply(), shareslp1 + shareslp2);
    // }

    // -- REMOVING -- //

    function test_remove_uninitialized_reverts() public {
        uint160 hookFlags = uint160(
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
                | Hooks.BEFORE_ADD_LIQUIDITY_FLAG | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
        );
        LongETH newHook = LongETH(
            payable(address(hookFlags + 0x10000000000000000000000000000000)) // generate a different address
        );
        deployCodeTo(
            "src/LongETH.sol:LongETH",
            abi.encode(address(manager), owner, Currency.unwrap(currency0), Currency.unwrap(currency1)),
            address(newHook)
        );
        vm.expectRevert(LongETH.NotInitialized.selector);
        newHook.removeLiquidity(1e15);
    }

    function test_remove_zero_reverts() public {
        vm.expectRevert(LongETH.ZeroShares.selector);
        hook.removeLiquidity(0);
    }

    function testFuzz_remove_singleLP(uint128 shares) public {
        shares = uint128(bound(shares, 1e12, 1e20));

        BalanceDelta addDelta = hook.addLiquidity(shares);

        uint256 lpAmount0Before = IERC20(Currency.unwrap(currency0)).balanceOf(address(this));
        uint256 lpAmount1Before = IERC20(Currency.unwrap(currency1)).balanceOf(address(this));

        uint256 amount0InYieldSource0Before = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource1Before = hook.getAmountInYieldSource(currency1);

        (uint256 amount0, uint256 amount1) = hook.previewRedeem(shares);

        BalanceDelta removeDelta = hook.removeLiquidity(shares);

        assertEq(-addDelta.amount0(), removeDelta.amount0());
        assertEq(-addDelta.amount1(), removeDelta.amount1());

        assertEq(removeDelta.amount0().toUint256(), amount0, "Delta.amount0() != amount0");
        assertEq(removeDelta.amount1().toUint256(), amount1, "Delta.amount1() != amount1");

        uint256 lpAmount0After = IERC20(Currency.unwrap(currency0)).balanceOf(address(this));
        uint256 lpAmount1After = IERC20(Currency.unwrap(currency1)).balanceOf(address(this));

        uint256 amount0InYieldSource0After = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource1After = hook.getAmountInYieldSource(currency1);

        assertEq(lpAmount0After, lpAmount0Before + amount0, "lpAmount0After != lpAmount0Before + amount0");
        assertEq(lpAmount1After, lpAmount1Before + amount1, "lpAmount1After != lpAmount1Before + amount1");

        assertEq(
            amount0InYieldSource0After,
            amount0InYieldSource0Before - amount0,
            "amount0InYieldSource0After != amount0InYieldSource0Before + amount0"
        );
        assertEq(
            amount1InYieldSource1After,
            amount1InYieldSource1Before - amount1,
            "amount1InYieldSource1After != amount1InYieldSource1Before + amount1"
        );

        assertEq(hook.balanceOf(address(this)), 0, "Held shares != 0");
        assertEq(hook.totalSupply(), 0, "total shares != 0");
    }

    function test_remove_multipleLP() public {
        uint128 shareslp1 = 1e18;
        uint128 shareslp2 = 1e18;

        vm.prank(lp1);
        hook.addLiquidity(shareslp1);
        vm.prank(lp2);
        hook.addLiquidity(shareslp2);

        vm.prank(lp1);
        BalanceDelta removeDeltalp1 = hook.removeLiquidity(shareslp1);
        vm.prank(lp2);
        BalanceDelta removeDeltalp2 = hook.removeLiquidity(shareslp2);

        // both must have removed the same amount of assets.
        assertEq(removeDeltalp1, removeDeltalp2);

        // both must have burned their shares
        assertEq(hook.balanceOf(lp1), 0);
        assertEq(hook.balanceOf(lp2), 0);

        // total supply should be 0
        assertEq(hook.totalSupply(), 0);
    }

    /// @dev Single-LP round trip with no external yield should fully empty the vault state.
    function test_roundTrip_singleLP_noYield_leavesVaultEmpty() public {
        uint128 shares = 1e18;

        vm.prank(lp1);
        hook.addLiquidity(shares);

        vm.prank(lp1);
        hook.removeLiquidity(shares);

        assertEq(hook.totalSupply(), 0, "supply should be zero after full exit");
        assertEq(hook.getAmountInYieldSource(currency0), 0, "currency0 should be fully withdrawn");
        assertEq(hook.getAmountInYieldSource(currency1), 0, "currency1 should be fully withdrawn");
        assertEq(hook.getAccumulatedFees(currency0), 0, "no pending fee buffer for currency0");
        assertEq(hook.getAccumulatedFees(currency1), 0, "no pending fee buffer for currency1");
        assertEq(hook.ethPrincipal(), 0, "eth principal should remain zero");
        assertEq(hook.pendingEthYield(lp1), 0, "no eth yield should be claimable");
    }

    /// @dev `previewDeposit` can mint shares that consume less than user input if amounts are off-ratio.
    ///      Ensure actual consumed amounts are never greater than the requested inputs.
    function test_previewDeposit_consumesNoMoreThanInput() public {
        uint128 seedShares = 1e18;
        vm.prank(lp1);
        hook.addLiquidity(seedShares);

        // Intentionally imbalanced input.
        uint256 requested0 = 1_000_000e6; // 1,000,000 USDC
        uint256 requested1 = 1_000e6; // 1,000 USDT

        uint256 shares = hook.previewDeposit(requested0, requested1);
        (uint256 consumed0, uint256 consumed1) = hook.previewMint(shares);

        assertLe(consumed0, requested0, "consumed currency0 must be <= requested");
        assertLe(consumed1, requested1, "consumed currency1 must be <= requested");
    }

    function test_swap_remove_remove_multipleLP() public {
        uint128 shareslp1 = 1e18;
        uint128 shareslp2 = 1e18;

        vm.prank(lp1);
        hook.addLiquidity(shareslp1);
        vm.prank(lp2);
        hook.addLiquidity(shareslp2);

        swap(key, true, 1e15, ZERO_BYTES);

        vm.prank(lp1);
        BalanceDelta removeDeltalp1 = hook.removeLiquidity(shareslp1);
        vm.prank(lp2);
        BalanceDelta removeDeltalp2 = hook.removeLiquidity(shareslp2);

        // both must have removed the same amount of assets
        assertApproxEqAbs(removeDeltalp1, removeDeltalp2, 1);

        // both must have burned their shares
        assertEq(hook.balanceOf(lp1), 0);
        assertEq(hook.balanceOf(lp2), 0);

        // total supply should be 0
        assertEq(hook.totalSupply(), 0);
    }

    function test_remove_swap_remove_multipleLP() public {
        uint128 shareslp1 = 1e18;
        uint128 shareslp2 = 1e18;

        vm.prank(lp1);
        hook.addLiquidity(shareslp1);
        vm.prank(lp2);
        hook.addLiquidity(shareslp2);

        vm.prank(lp1);
        BalanceDelta removeDeltalp1 = hook.removeLiquidity(shareslp1);

        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);

        vm.prank(lp2);
        BalanceDelta removeDeltalp2 = hook.removeLiquidity(shareslp2);

        // lp2 must have removed more assets, since the fees from the swap belongs to him
        assertGt(removeDeltalp2.amount0(), removeDeltalp1.amount0());
        assertGt(removeDeltalp2.amount1(), removeDeltalp1.amount1());

        // both must have burned their shares
        assertEq(hook.balanceOf(lp1), 0);
        assertEq(hook.balanceOf(lp2), 0);

        // total supply should be 0
        assertEq(hook.totalSupply(), 0);
    }

    function test_remove_yieldsGrowth_remove_multipleLP() public {
        uint128 shareslp1 = 1e18;
        uint128 shareslp2 = 1e18;

        vm.prank(lp1);
        hook.addLiquidity(shareslp1);
        vm.prank(lp2);
        hook.addLiquidity(shareslp2);

        // lp1 removes
        vm.prank(lp1);
        BalanceDelta removeDeltalp1 = hook.removeLiquidity(shareslp1);

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

        // yield1 grows by 10% (use addYield so AaveMock's totalUnderlyingBalance increases)
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        // yield2 grows by 20%
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 20 / 100);

        // lp2 removes
        vm.prank(lp2);
        BalanceDelta removeDeltalp2 = hook.removeLiquidity(shareslp2);

        // lp2 removes principal + yield minus 0.005% fee on the yield portion:
        // 10% growth -> net +9.9995% ; 20% growth -> net +19.999%.
        assertApproxEqAbs(removeDeltalp2.amount0(), removeDeltalp1.amount0() * 1_099_995 / 1_000_000, 2e15);
        assertApproxEqAbs(removeDeltalp2.amount1(), removeDeltalp1.amount1() * 1_199_990 / 1_000_000, 2e15);

        // both must have burned their shares
        assertEq(hook.balanceOf(lp1), 0);
        assertEq(hook.balanceOf(lp2), 0);

        // total supply should be 0
        assertEq(hook.totalSupply(), 0);
    }

    // function test_remove_yieldsDecay_remove_multipleLP() public {
    //     uint128 shareslp1 = 1e18;
    //     uint128 shareslp2 = 1e18;

    //     vm.prank(lp1);
    //     hook.addLiquidity(shareslp1);
    //     vm.prank(lp2);
    //     hook.addLiquidity(shareslp2);

    //     // lp1 removes
    //     vm.prank(lp1);
    //     BalanceDelta removeDeltalp1 = hook.removeLiquidity(shareslp1);

    //     uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
    //     uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

    //     // yield1 decays by 10%
    //     hook.burnYieldSourcesBalance(currency0, amount0InYieldSource * 10 / 100);
    //     // yield2 decays by 20%
    //     hook.burnYieldSourcesBalance(currency1, amount1InYieldSource * 20 / 100);

    //     // lp2 removes
    //     vm.prank(lp2);
    //     BalanceDelta removeDeltalp2 = hook.removeLiquidity(shareslp2);

    //     // lp2 must have removed less assets, since the yield decay belongs to him
    //     assertApproxEqAbs(removeDeltalp2.amount0(), removeDeltalp1.amount0() * 90 / 100, 1);
    //     assertApproxEqAbs(removeDeltalp2.amount1(), removeDeltalp1.amount1() * 80 / 100, 1);

    //     // both must have burned their shares
    //     assertEq(hook.balanceOf(lp1), 0);
    //     assertEq(hook.balanceOf(lp2), 0);

    //     // total supply should be 0
    //     assertEq(hook.totalSupply(), 0);
    // }

    // -- differential -- //

    function testFuzz_differential_add_swap_remove_SingleLP(uint256 shares, int256 amountToSwap) public {
        shares = uint256(bound(shares, 1e12, 1e28)); // add from 0.000001 to 10B shares
        amountToSwap = int256(bound(amountToSwap, 1e10, 1e26)); // swap from 0.00000001 to 100M tokens
        // assume the swap is less than half of the added liquidity
        // forge-lint: disable-next-line(unsafe-typecast)
        vm.assume(amountToSwap * 2 < int256(shares));

        // -- Add liquidity --
        // Unhooked
        BalanceDelta noHookAddDelta =
        // forge-lint: disable-next-line(unsafe-typecast)
         modifyPoolLiquidity(noHookKey, hook.getTickLower(), hook.getTickUpper(), int256(uint256(shares)), 0);
        // Hooked
        BalanceDelta hookedAddDelta = hook.addLiquidity(shares);
        assertApproxEqAbs(hookedAddDelta, noHookAddDelta, 1, "hookedAddDelta !~= noHookAddDelta");

        // -- Swap --
        // Unhooked
        BalanceDelta noHookSwapDelta = swap(noHookKey, true, amountToSwap, ZERO_BYTES);
        // Hooked
        BalanceDelta hookedSwapDelta = swap(key, true, amountToSwap, ZERO_BYTES);
        assertApproxEqAbs(hookedSwapDelta, noHookSwapDelta, 3, "hookedSwapDelta !~= noHookSwapDelta");

        // -- Remove liquidity --
        // Unhooked
        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta noHookRemoveDelta =
            modifyPoolLiquidity(noHookKey, hook.getTickLower(), hook.getTickUpper(), -int256(uint256(shares)), 0);
        // Hooked
        BalanceDelta hookedRemoveDelta = hook.removeLiquidity(shares);
        // Integration hooks can introduce tiny settlement rounding drift; keep a tight bound.
        assertApproxEqAbs(hookedRemoveDelta, noHookRemoveDelta, 3, "hookedRemoveDelta !~= noHookRemoveDelta");
    }

    // -- decimals/rounding -- //

    // function testFuzz_postLossDilutionAttack_add_loss_add_SingleLP(
    //     uint8 lossPercentage,
    //     uint128 sharesLP1,
    //     uint128 sharesLP2
    // ) public {
    //     lossPercentage = uint8(bound(lossPercentage, 1, 99));

    //     sharesLP1 = uint128(bound(sharesLP1, 1e12, 1e28));
    //     sharesLP2 = uint128(bound(sharesLP2, 1, 1e28));

    //     // lp1 adds liquidity
    //     vm.prank(lp1);
    //     hook.addLiquidity(sharesLP1);

    //     uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
    //     uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

    //     // the vault suffers a loss
    //     hook.burnYieldSourcesBalance(currency0, amount0InYieldSource * lossPercentage / 100);
    //     hook.burnYieldSourcesBalance(currency1, amount1InYieldSource * lossPercentage / 100);

    //     // preview attacker deposit
    //     (uint256 amount0, uint256 amount1) = hook.previewMint(sharesLP2);

    //     // if shares > 0 and amounts are zero, then the attacker can mint shares freely.
    //     assertFalse(sharesLP2 > 0 && (amount0 == 0 && amount1 == 0));
    // }

    // -- stables to ETH -- //

    /// @dev Seeds liquidity into usdcEthPoolKey and usdtEthPoolKey so the hook's fee swap (stable -> ETH) can execute.
    ///      Pools use MOCK_ETH (address(0)) as currency0 and stables as currency1. Native ETH is sent via msg.value to
    ///      the router (which forwards it in settle); ERC20 is pulled from this contract (data.sender) so manager must be approved.
    function _addLiquidityToUsdcEthAndUsdtEthPools() internal {
        vm.deal(address(this), 2 ether);
        ModifyLiquidityParams memory params = ModifyLiquidityParams({
            tickLower: -60,
            tickUpper: 60,
            liquidityDelta: int256(MOCK_ETH_LIQUIDITY_AMOUNT),
            salt: 0
        });

        // Router receives ETH via value; in callback it settles ETH from itself and currency1 from address(this). Manager already approved in setUp.
        modifyLiquidityRouter.modifyLiquidity{value: 1 ether}(usdcEthPoolKey, params, ZERO_BYTES);
        modifyLiquidityRouter.modifyLiquidity{value: 1 ether}(usdtEthPoolKey, params, ZERO_BYTES);
    }

    function _disabled_test_stablesToEth_swap() public {
        uint128 shareslp1 = 1e18;

        // Seed both ETH/stable pools so the hook's fee swap can execute
        _addLiquidityToUsdcEthAndUsdtEthPools();

        uint256 ethBalanceBefore = address(hook).balance;

        vm.prank(lp1);
        hook.addLiquidity(shareslp1);

        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

        // Simulate yield: _addYieldToSource approves and calls addYield (pulls tokens, adds to pool total)
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 10 / 100);

        // Withdraw triggers _withdrawFromYieldSource -> _feeCollector (1% of yield swapped for ETH)
        vm.prank(lp1);
        hook.removeLiquidity(shareslp1 / 2);

        uint256 ethBalanceAfter = address(hook).balance;

        // Hook must have received ETH from the fee swap (1% of yield per currency, swapped to ETH)
        assertGt(ethBalanceAfter, ethBalanceBefore, "Hook should have purchased ETH after withdrawal with yield");
        // 1% of yieldSimulation per currency = 1e16 each; swapped for ETH
        assertGt(ethBalanceAfter, 0, "Hook ETH balance should be positive");
    }

    function _disabled_test_ETHDepositIntoYieldSource() public {
        uint128 shareslp1 = 1e18;

        // Seed both ETH/stable pools so the hook's fee swap can execute
        _addLiquidityToUsdcEthAndUsdtEthPools();

        vm.prank(lp1);
        hook.addLiquidity(shareslp1);

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);

        // Simulate yield: _addYieldToSource approves and calls addYield (pulls tokens, adds to pool total)
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 10 / 100);

        // Fee conversion now occurs on explicit user withdrawal, not during internal swap settlement.
        vm.prank(lp1);
        hook.removeLiquidity(shareslp1);

        // One more swap triggers afterSwap, which deposits hook-held ETH into the ETH yield source.
        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);

        assertGt(hook.getAmountInYieldSource(MOCK_ETH), 0, "Hook ETH balance should be greater than 0");
    }

    /// @dev Fee must come only from yield. Even when yield exists and fee swap runs, user principal must be fully withdrawable.
    function test_withdraw_preservesPrincipal_feeOnlyFromYield() public {
        uint128 shares = 1e18;

        // Seed ETH/stable pools so fee swap can execute on withdrawal.
        _addLiquidityToUsdcEthAndUsdtEthPools();

        vm.prank(lp1);
        BalanceDelta addDelta = hook.addLiquidity(shares);
        uint256 principal0 = (-addDelta.amount0()).toUint256();
        uint256 principal1 = (-addDelta.amount1()).toUint256();

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

        // Add positive yield to both stable sources.
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 10 / 100);

        vm.prank(lp1);
        BalanceDelta removeDelta = hook.removeLiquidity(shares);
        uint256 out0 = removeDelta.amount0().toUint256();
        uint256 out1 = removeDelta.amount1().toUint256();

        // Principal must always be preserved; fee can only be taken from yield.
        assertGe(out0, principal0, "principal currency0 must be preserved");
        assertGe(out1, principal1, "principal currency1 must be preserved");
    }

    /// @dev Regression: internal swap delta settlement must not charge stable-yield fee or erode principal.
    ///      Sequence: deposit -> add stable yield -> execute swaps -> full withdraw.
    ///      User principal must remain fully withdrawable.
    function test_withdraw_preservesPrincipal_afterSwapsAndYield() public {
        uint128 shares = 1e18;
        _addLiquidityToUsdcEthAndUsdtEthPools();

        vm.prank(lp1);
        BalanceDelta addDelta = hook.addLiquidity(shares);
        uint256 principal0 = (-addDelta.amount0()).toUint256();
        uint256 principal1 = (-addDelta.amount1()).toUint256();

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

        // Add positive stable yield first.
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 10 / 100);

        // Trigger beforeSwap/afterSwap and internal _resolveHookDelta withdrawal path.
        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);

        vm.prank(lp1);
        BalanceDelta removeDelta = hook.removeLiquidity(shares);
        uint256 out0 = removeDelta.amount0().toUint256();
        uint256 out1 = removeDelta.amount1().toUint256();

        assertGe(out0, principal0, "principal currency0 must be preserved after swaps");
        assertGe(out1, principal1, "principal currency1 must be preserved after swaps");
    }

    // --- ETH principal / yield invariants (protocol-owned principal, LP-owned yield) ---

    /// @dev Invariant: aToken balance (principal + yield) must always be >= protocol-owned principal; else users drained principal.
    function _assertEthPrincipalInvariant() internal view {
        uint256 aTokenBalance = hook.getAmountInYieldSource(MOCK_ETH);
        uint256 principal = hook.ethPrincipal();
        assertGe(
            aTokenBalance,
            principal,
            "ETH invariant: aTokenBalance must be >= ethPrincipal (users must not drain principal)"
        );
    }

    /// @dev After any sequence of deposits, withdrawals, claims, checkpointing: aTokenBalance >= ethPrincipal.
    function _disabled_test_invariant_ethBalanceAlwaysGtePrincipal() public {
        uint128 shares = 1e18;

        _assertEthPrincipalInvariant();

        vm.prank(lp1);
        hook.addLiquidity(shares);
        _assertEthPrincipalInvariant();

        vm.prank(lp1);
        hook.removeLiquidity(shares);
        _assertEthPrincipalInvariant();

        // Add again, then create yield and trigger fee swap + deposit (swap so afterSwap runs and deposits ETH)
        _addLiquidityToUsdcEthAndUsdtEthPools();
        vm.prank(lp1);
        hook.addLiquidity(shares);
        _assertEthPrincipalInvariant();

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 10 / 100);
        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);
        _assertEthPrincipalInvariant();

        // User withdraws (claims yield only; principal stays)
        vm.prank(lp1);
        hook.removeLiquidity(shares);
        _assertEthPrincipalInvariant();
    }

    /// @dev ethPrincipal only changes when stable yield is swapped to ETH and deposited, or on compound(); never on user deposit/withdraw/claim.
    function _disabled_test_invariant_ethPrincipalOnlyChangesOnDepositOrCompound() public {
        uint128 shares = 1e18;

        uint256 principalBefore = hook.ethPrincipal();
        vm.prank(lp1);
        hook.addLiquidity(shares);
        assertEq(hook.ethPrincipal(), principalBefore, "addLiquidity must not change ethPrincipal");

        principalBefore = hook.ethPrincipal();
        vm.prank(lp1);
        hook.removeLiquidity(shares);
        assertEq(
            hook.ethPrincipal(),
            principalBefore,
            "removeLiquidity (no prior fee-swap deposit) must not change ethPrincipal"
        );

        // Now cause fee swap + deposit: add liquidity, add yield, remove (fee swap leaves ETH on hook), then swap (afterSwap deposits ETH)
        _addLiquidityToUsdcEthAndUsdtEthPools();
        vm.prank(lp1);
        hook.addLiquidity(shares);
        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 10 / 100);

        principalBefore = hook.ethPrincipal();
        vm.prank(lp1);
        hook.removeLiquidity(shares);
        assertEq(
            hook.ethPrincipal(),
            principalBefore,
            "removeLiquidity must not change ethPrincipal (ETH not deposited until afterSwap)"
        );

        principalBefore = hook.ethPrincipal();
        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);
        assertGt(
            hook.ethPrincipal(),
            principalBefore,
            "afterSwap (after swap) deposits hook ETH and must increase ethPrincipal"
        );
    }

    /// @dev Invariant: Late joiner — LP1 deposits, yield accrues, LP2 deposits then withdraws immediately. LP2 must receive 0 ETH.
    function _disabled_test_invariant_lateJoinerReceivesZeroEth() public {
        uint128 shares = 1e18;
        _addLiquidityToUsdcEthAndUsdtEthPools();

        vm.prank(lp1);
        hook.addLiquidity(shares);
        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);

        uint256 ethInPool = hook.getAmountInYieldSource(MOCK_ETH);
        _addYieldToEthPool(ethInPool / 10);

        vm.prank(lp2);
        hook.addLiquidity(shares);

        uint256 lp2EthBefore = lp2.balance;
        vm.prank(lp2);
        hook.removeLiquidity(shares);
        assertEq(lp2.balance, lp2EthBefore, "Late joiner must receive 0 ETH");
        _assertEthPrincipalInvariant();
    }

    /// @dev Invariant: Zero supply — yield that accrues when supply==0 is compounded into principal; new LP must not receive it.
    function _disabled_test_invariant_zeroSupplyYieldCompoundedIntoPrincipal() public {
        uint128 shares = 1e18;
        _addLiquidityToUsdcEthAndUsdtEthPools();

        vm.prank(lp1);
        hook.addLiquidity(shares);
        swap(key, true, 1e15, ZERO_BYTES);
        swap(key, false, 1e15 + 1e10, ZERO_BYTES);

        uint256 ethInPool = hook.getAmountInYieldSource(MOCK_ETH);
        _addYieldToEthPool(ethInPool / 10);

        vm.prank(lp1);
        hook.removeLiquidity(shares);
        assertEq(hook.totalSupply(), 0, "supply must be 0");

        uint256 principalAfterLp1Exit = hook.ethPrincipal();
        _addYieldToEthPool(principalAfterLp1Exit / 20);

        vm.prank(lp2);
        hook.addLiquidity(shares);
        uint256 lp2EthBefore = lp2.balance;
        vm.prank(lp2);
        hook.removeLiquidity(shares);

        assertEq(lp2.balance, lp2EthBefore, "New LP must not receive yield that accrued while supply was 0");
        _assertEthPrincipalInvariant();
    }

    /// @dev Invariant: Principal safety — aToken.balanceOf(hook) >= ethPrincipal (explicit token balance check).
    function test_invariant_aTokenBalanceGtePrincipal() public {
        address aToken = yieldSourceETH.getReserveAToken(address(weth));
        assertGe(IERC20(aToken).balanceOf(address(hook)), hook.ethPrincipal(), "aToken balance must be >= ethPrincipal");
        vm.prank(lp1);
        hook.addLiquidity(1e18);
        assertGe(
            IERC20(aToken).balanceOf(address(hook)),
            hook.ethPrincipal(),
            "aToken balance must be >= ethPrincipal after add"
        );
        vm.prank(lp1);
        hook.removeLiquidity(1e18);
        assertGe(
            IERC20(aToken).balanceOf(address(hook)),
            hook.ethPrincipal(),
            "aToken balance must be >= ethPrincipal after remove"
        );
    }

    function test_claimEthYield_transfersEthToUser() public {
        ETHEngine engine;
        vm.prank(owner);
        engine = new ETHEngine(owner, Currency.unwrap(currency0), Currency.unwrap(currency1));

        vm.startPrank(owner);
        engine.setController(address(hook));
        engine.setYieldHub(address(yieldHub), address(weth));
        hook.setEthEngine(address(engine));
        vm.stopPrank();

        uint128 shares = 1e18;
        vm.prank(lp1);
        hook.addLiquidity(shares);

        // Seed YieldHub-managed WETH liquidity so claims can be withdrawn.
        deal(address(weth), address(yieldSourceETH), 1 ether);
        AaveMock(payable(address(yieldSourceETH))).setTotalUnderlyingBalance(1 ether);
        aTokenETH.mint(address(yieldHub), 1 ether);

        vm.prank(owner);
        engine.reportEthYield(1 ether);
        vm.prank(owner);
        engine.harvestEthYield();

        assertGt(hook.pendingEthYield(lp1), 0, "pending yield should exist before claim");

        uint256 lp1WethBefore = IERC20(address(weth)).balanceOf(lp1);
        vm.prank(lp1);
        hook.claimEthYield();
        uint256 lp1WethAfter = IERC20(address(weth)).balanceOf(lp1);

        assertGt(lp1WethAfter, lp1WethBefore, "lp1 should receive WETH from claim");
        assertEq(hook.pendingEthYield(lp1), 0, "pending yield should be cleared after claim");
    }

    function test_removeLiquidity_settlesPendingEthYield() public {
        ETHEngine engine;
        vm.prank(owner);
        engine = new ETHEngine(owner, Currency.unwrap(currency0), Currency.unwrap(currency1));

        vm.startPrank(owner);
        engine.setController(address(hook));
        engine.setYieldHub(address(yieldHub), address(weth));
        hook.setEthEngine(address(engine));
        vm.stopPrank();

        uint128 shares = 1e18;
        vm.prank(lp1);
        hook.addLiquidity(shares);

        deal(address(weth), address(yieldSourceETH), 1 ether);
        AaveMock(payable(address(yieldSourceETH))).setTotalUnderlyingBalance(1 ether);
        aTokenETH.mint(address(yieldHub), 1 ether);

        vm.prank(owner);
        engine.reportEthYield(1 ether);
        vm.prank(owner);
        engine.harvestEthYield();

        uint256 lp1WethBefore = IERC20(address(weth)).balanceOf(lp1);
        vm.prank(lp1);
        hook.removeLiquidity(shares);
        uint256 lp1WethAfter = IERC20(address(weth)).balanceOf(lp1);

        assertGt(lp1WethAfter, lp1WethBefore, "withdraw should settle pending ETH yield");
        assertEq(hook.pendingEthYield(lp1), 0, "pending ETH yield should clear on withdraw");
    }

    function test_claimStableYield_transfersStableAndClearsPending() public {
        uint128 shares = 1e18;
        vm.prank(lp1);
        hook.addLiquidity(shares);

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);

        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 10 / 100);

        (uint256 pending0Before, uint256 pending1Before) = hook.pendingStableYield(lp1);
        assertGt(pending0Before + pending1Before, 0, "stable pending yield should be positive");

        uint256 lp1UsdcBefore = IERC20(Currency.unwrap(currency0)).balanceOf(lp1);
        uint256 lp1UsdtBefore = IERC20(Currency.unwrap(currency1)).balanceOf(lp1);

        vm.prank(lp1);
        hook.claimStableYield();

        uint256 lp1UsdcAfter = IERC20(Currency.unwrap(currency0)).balanceOf(lp1);
        uint256 lp1UsdtAfter = IERC20(Currency.unwrap(currency1)).balanceOf(lp1);

        assertGt(lp1UsdcAfter, lp1UsdcBefore, "lp1 should receive stable yield in currency0");
        assertGt(lp1UsdtAfter, lp1UsdtBefore, "lp1 should receive stable yield in currency1");

        (uint256 pending0After, uint256 pending1After) = hook.pendingStableYield(lp1);
        assertEq(pending0After, 0, "pending stable yield currency0 should clear");
        assertEq(pending1After, 0, "pending stable yield currency1 should clear");
    }

    function test_claimStableYield_firstClaimerCannotDrainOtherLp() public {
        uint128 shares = 1e18;

        vm.prank(lp1);
        hook.addLiquidity(shares);
        vm.prank(lp2);
        hook.addLiquidity(shares);

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        uint256 amount1InYieldSource = hook.getAmountInYieldSource(currency1);
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);
        _addYieldToSource(yieldSource1, currency1, amount1InYieldSource * 10 / 100);

        uint256 lp1UsdcBefore = IERC20(Currency.unwrap(currency0)).balanceOf(lp1);
        uint256 lp1UsdtBefore = IERC20(Currency.unwrap(currency1)).balanceOf(lp1);
        uint256 lp2UsdcBefore = IERC20(Currency.unwrap(currency0)).balanceOf(lp2);
        uint256 lp2UsdtBefore = IERC20(Currency.unwrap(currency1)).balanceOf(lp2);

        // lp1 claims first; lp2 claims second.
        vm.prank(lp1);
        hook.claimStableYield();
        vm.prank(lp2);
        hook.claimStableYield();

        uint256 lp1UsdcClaim = IERC20(Currency.unwrap(currency0)).balanceOf(lp1) - lp1UsdcBefore;
        uint256 lp1UsdtClaim = IERC20(Currency.unwrap(currency1)).balanceOf(lp1) - lp1UsdtBefore;
        uint256 lp2UsdcClaim = IERC20(Currency.unwrap(currency0)).balanceOf(lp2) - lp2UsdcBefore;
        uint256 lp2UsdtClaim = IERC20(Currency.unwrap(currency1)).balanceOf(lp2) - lp2UsdtBefore;

        // Equal-share LPs should receive equal claims (allow tiny rounding drift).
        assertApproxEqAbs(lp1UsdcClaim, lp2UsdcClaim, 2, "USDC claim skewed by claim order");
        assertApproxEqAbs(lp1UsdtClaim, lp2UsdtClaim, 2, "USDT claim skewed by claim order");
    }

    function test_getAmountInYieldSource_tracksYieldHubManagedAssets() public {
        vm.prank(lp1);
        hook.addLiquidity(1e18);

        uint256 reported = hook.getAmountInYieldSource(currency0);
        assertGt(reported, 0, "reported amount should reflect yield hub managed balance");
    }

    function test_getActiveYieldSourceForCurrency_readsFromHub() public {
        (bytes32 sourceId0, address adapter0) = hook.getActiveYieldSourceForCurrency(currency0);
        assertEq(adapter0, address(yieldSource0), "currency0 adapter mismatch");
        assertTrue(sourceId0 != bytes32(0), "currency0 source id missing");

        (bytes32 sourceId1, address adapter1) = hook.getActiveYieldSourceForCurrency(currency1);
        assertEq(adapter1, address(yieldSource1), "currency1 adapter mismatch");
        assertTrue(sourceId1 != bytes32(0), "currency1 source id missing");
    }

    function test_ethEngine_wiresShareSyncAndSwapFeeForwarding() public {
        ETHEngine engine;
        vm.prank(owner);
        engine = new ETHEngine(owner, Currency.unwrap(currency0), Currency.unwrap(currency1));

        vm.startPrank(owner);
        engine.setController(address(hook));
        engine.setYieldHub(address(yieldHub), address(weth));
        hook.setEthEngine(address(engine));
        vm.stopPrank();

        uint128 shares = 1e18;
        vm.prank(lp1);
        hook.addLiquidity(shares);

        assertEq(engine.totalShares(), hook.totalSupply(), "engine total shares not synced");
        assertEq(engine.userShares(lp1), hook.balanceOf(lp1), "engine user shares not synced");

        uint256 pendingBefore =
            engine.pendingFees(Currency.unwrap(currency0)) + engine.pendingFees(Currency.unwrap(currency1));

        swap(key, true, -int256(1e15), ZERO_BYTES);
        swap(key, false, -int256(1e15 + 1e10), ZERO_BYTES);

        uint256 pendingAfter =
            engine.pendingFees(Currency.unwrap(currency0)) + engine.pendingFees(Currency.unwrap(currency1));

        assertGt(pendingAfter, pendingBefore, "swap fee not forwarded to engine");
    }

    function test_ethEngine_wiresStableYieldFeeForwardingOnClaim() public {
        ETHEngine engine;
        vm.prank(owner);
        engine = new ETHEngine(owner, Currency.unwrap(currency0), Currency.unwrap(currency1));

        vm.startPrank(owner);
        engine.setController(address(hook));
        hook.setEthEngine(address(engine));
        vm.stopPrank();

        vm.prank(lp1);
        hook.addLiquidity(1e18);

        uint256 amount0InYieldSource = hook.getAmountInYieldSource(currency0);
        _addYieldToSource(yieldSource0, currency0, amount0InYieldSource * 10 / 100);

        uint256 pendingBefore = engine.pendingFees(Currency.unwrap(currency0));
        vm.prank(lp1);
        hook.claimStableYield();
        uint256 pendingAfter = engine.pendingFees(Currency.unwrap(currency0));

        assertGt(pendingAfter, pendingBefore, "stable yield fee not forwarded to engine");
    }

    function test_swapFee_chargedOnlyOnStableUnspecifiedOutput() public {
        ETHEngine engine;
        vm.prank(owner);
        engine = new ETHEngine(owner, Currency.unwrap(currency0), Currency.unwrap(currency1));
        vm.startPrank(owner);
        engine.setController(address(hook));
        hook.setEthEngine(address(engine));
        vm.stopPrank();

        vm.prank(lp1);
        hook.addLiquidity(1e18);

        swap(key, true, -int256(1e15), ZERO_BYTES);
        uint256 pendingAfterStableOutput =
            engine.pendingFees(Currency.unwrap(currency0)) + engine.pendingFees(Currency.unwrap(currency1));
        assertGt(pendingAfterStableOutput, 0, "stable unspecified output should accrue swap fee");

        swap(key, false, -int256(1e15 + 1e10), ZERO_BYTES);
        uint256 pendingAfterReverse =
            engine.pendingFees(Currency.unwrap(currency0)) + engine.pendingFees(Currency.unwrap(currency1));
        assertGt(pendingAfterReverse, pendingAfterStableOutput, "reverse stable output should also accrue swap fee");
    }

}
