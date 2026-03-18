// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "openzeppelin-contracts/contracts/utils/ReentrancyGuardTransient.sol";
import {IYieldHub} from "./interfaces/IYieldHub.sol";
import {IWETH9} from "./interfaces/IWETH9.sol";
import {ISwapRouter02} from "./interfaces/ISwapRouter02.sol";

/**
 * @title ETHEngine
 * @notice Simplified ETH accounting engine for LongETH.
 * @dev This contract:
 *  - receives fee revenue in supported stable assets from LongETH,
 *  - swaps those assets into WETH through an approved router,
 *  - deposits bought WETH through YieldHub as protocol-owned principal,
 *  - tracks/distributes only ETH yield to LPs with an accumulator + reward debt model.
 */
contract ETHEngine is Ownable, ReentrancyGuardTransient {
    using Math for uint256;
    using SafeERC20 for IERC20;

    uint256 public constant X128 = 2 ** 128;

    error InvalidParams();
    error Unauthorized();
    error UnsupportedAsset();
    error InvalidRouter();
    error InsufficientFees();
    error BuyFailed();
    error InsufficientOutput();
    error BuysPaused();

    event ControllerSet(address indexed controller);
    event YieldHubSet(address indexed hub, address indexed wethAsset);
    event SwapRouterSet(address indexed router);
    event SwapFeeTierSet(address indexed asset, uint24 fee);
    event BuysPausedSet(bool paused);
    event PoolStateSynced(uint256 totalStableAssets, uint256 totalShares);
    event FeesHarvested(address indexed asset, uint256 amount, uint256 pendingAssetFees);
    event EthBuyExecuted(
        address indexed caller,
        address indexed asset,
        uint256 stableIn,
        uint256 wethOut,
        uint256 remainingAssetFees
    );
    event EthYieldReported(uint256 amount);
    event EthYieldCheckpointed(uint256 distributedEth, uint256 newAccEthPerShareX128);
    event UserSharesSet(address indexed user, uint256 oldShares, uint256 newShares);
    event EthYieldClaimed(address indexed user, address indexed to, uint256 amount);

    address public controller;
    address public immutable usdc;
    address public immutable usdt0;
    address public yieldHub;
    address public wethAsset;
    address public swapRouter;
    bool public buysPaused;

    uint256 public totalStableAssets;
    uint256 public totalShares;
    uint256 public ethPrincipal;
    uint256 public ethYieldAccrued;
    uint256 public accEthPerShareX128;
    uint256 public pendingEthYieldBuffer;

    mapping(address asset => uint256 amount) public pendingFees;
    mapping(address asset => uint24 fee) public swapFeeTier;
    mapping(address user => uint256 shares) public userShares;
    mapping(address user => uint256 debt) public userRewardDebt;
    mapping(address user => uint256 claimable) public userUnclaimedEth;

    modifier onlyControllerOrOwner() {
        if (msg.sender != controller && msg.sender != owner()) revert Unauthorized();
        _;
    }

    constructor(address initialOwner, address usdc_, address usdt0_) Ownable(initialOwner) {
        if (usdc_ == address(0) || usdt0_ == address(0) || usdc_ == usdt0_) revert InvalidParams();
        controller = initialOwner;
        usdc = usdc_;
        usdt0 = usdt0_;
    }

    function setController(address controller_) external onlyOwner {
        controller = controller_;
        emit ControllerSet(controller_);
    }

    function setYieldHub(address hub_, address wethAsset_) external onlyOwner {
        if (hub_ == address(0) || wethAsset_ == address(0)) revert InvalidParams();
        yieldHub = hub_;
        wethAsset = wethAsset_;
        emit YieldHubSet(hub_, wethAsset_);
    }

    function setSwapRouter(address router_) external onlyOwner {
        if (router_ == address(0)) revert InvalidRouter();
        swapRouter = router_;
        emit SwapRouterSet(router_);
    }

    function setSwapFeeTier(address asset, uint24 fee) external onlyOwner {
        _validateStableAsset(asset);
        swapFeeTier[asset] = fee;
        emit SwapFeeTierSet(asset, fee);
    }

    function setBuysPaused(bool paused) external onlyOwner {
        buysPaused = paused;
        emit BuysPausedSet(paused);
    }

    function syncPoolState(uint256 totalStableAssets_, uint256 totalShares_) external onlyControllerOrOwner {
        totalStableAssets = totalStableAssets_;
        totalShares = totalShares_;
        emit PoolStateSynced(totalStableAssets_, totalShares_);
    }

    function harvestFees(address asset, uint256 amount) external onlyControllerOrOwner {
        _validateStableAsset(asset);
        pendingFees[asset] += amount;
        totalStableAssets += amount;
        emit FeesHarvested(asset, amount, pendingFees[asset]);
    }

    function buyEth(address asset, uint256 amountIn, uint256 minWethOut)
        external
        onlyOwner
        nonReentrant
        returns (uint256 wethOut)
    {
        if (buysPaused) revert BuysPaused();
        _validateStableAsset(asset);
        if (yieldHub == address(0) || wethAsset == address(0) || swapRouter == address(0)) revert InvalidParams();
        uint24 fee = swapFeeTier[asset];
        if (fee == 0) revert InvalidParams();

        uint256 availableFees = pendingFees[asset];
        if (amountIn == 0 || amountIn > availableFees) revert InsufficientFees();

        (uint256 stableSpent, uint256 boughtWeth) = _executeBuy(asset, amountIn, fee, minWethOut);
        wethOut = boughtWeth;

        pendingFees[asset] = availableFees - stableSpent;
        ethPrincipal += wethOut;

        IERC20(wethAsset).forceApprove(yieldHub, wethOut);
        IYieldHub(yieldHub).deposit(wethAsset, wethOut);

        emit EthBuyExecuted(msg.sender, asset, stableSpent, wethOut, pendingFees[asset]);
    }

    function reportEthYield(uint256 amount) external onlyOwner {
        pendingEthYieldBuffer += amount;
        emit EthYieldReported(amount);
    }

    function harvestEthYield() external onlyOwner returns (uint256 harvestedEth) {
        harvestedEth = pendingEthYieldBuffer;
        if (harvestedEth == 0) return 0;

        pendingEthYieldBuffer = 0;
        ethYieldAccrued += harvestedEth;
        _distributeEthYield(harvestedEth);
    }

    function checkpointRewards() external {
        _checkpoint(msg.sender);
    }

    function setUserShares(address user, uint256 newShares) external onlyControllerOrOwner {
        _checkpoint(user);
        uint256 oldShares = userShares[user];
        userShares[user] = newShares;
        emit UserSharesSet(user, oldShares, newShares);
    }

    function claimEthYield(address to) external nonReentrant returns (uint256 claimedAmount) {
        return _claim(msg.sender, to);
    }

    function claimEthYieldFor(address user, address to)
        external
        nonReentrant
        onlyControllerOrOwner
        returns (uint256 claimedAmount)
    {
        return _claim(user, to);
    }

    function pendingEthYield(address user) public view returns (uint256) {
        uint256 shares = userShares[user];
        uint256 debt = userRewardDebt[user];
        uint256 accrued = (shares * accEthPerShareX128) / X128;
        uint256 pendingFromAcc = accrued > debt ? accrued - debt : 0;
        return userUnclaimedEth[user] + pendingFromAcc;
    }

    function totalAccountedEthYield() external view returns (uint256) {
        return ethYieldAccrued;
    }

    function accEthPerShare() external view returns (uint256) {
        return accEthPerShareX128;
    }

    receive() external payable {}

    function _claim(address user, address to) internal returns (uint256 claimedAmount) {
        if (yieldHub == address(0) || wethAsset == address(0)) revert InvalidParams();
        _checkpoint(user);
        claimedAmount = userUnclaimedEth[user];
        if (claimedAmount == 0) return 0;

        userUnclaimedEth[user] = 0;
        IYieldHub(yieldHub).withdraw(wethAsset, claimedAmount, to);
        emit EthYieldClaimed(user, to, claimedAmount);
    }

    function _distributeEthYield(uint256 harvestedEth) internal {
        if (totalShares == 0) {
            ethPrincipal += harvestedEth;
            return;
        }
        accEthPerShareX128 += (harvestedEth * X128) / totalShares;
        emit EthYieldCheckpointed(harvestedEth, accEthPerShareX128);
    }

    function _executeBuy(address asset, uint256 amountIn, uint24 fee, uint256 minWethOut)
        internal
        returns (uint256 stableSpent, uint256 wethOut)
    {
        IERC20 stableToken = IERC20(asset);
        uint256 stableBefore = stableToken.balanceOf(address(this));
        uint256 wethBefore = IERC20(wethAsset).balanceOf(address(this));
        uint256 nativeBefore = address(this).balance;

        stableToken.forceApprove(swapRouter, amountIn);

        try ISwapRouter02(swapRouter).exactInputSingle(
            ISwapRouter02.ExactInputSingleParams({
                tokenIn: asset,
                tokenOut: wethAsset,
                fee: fee,
                recipient: address(this),
                amountIn: amountIn,
                amountOutMinimum: minWethOut,
                sqrtPriceLimitX96: 0
            })
        ) returns (uint256 amountOut) {
            wethOut = amountOut;
        } catch {
            stableToken.forceApprove(swapRouter, 0);
            revert BuyFailed();
        }

        stableToken.forceApprove(swapRouter, 0);

        uint256 stableAfter = stableToken.balanceOf(address(this));
        stableSpent = stableBefore > stableAfter ? stableBefore - stableAfter : 0;
        if (stableSpent == 0 || stableSpent > amountIn) revert BuyFailed();

        uint256 nativeReceived = address(this).balance > nativeBefore ? address(this).balance - nativeBefore : 0;
        if (nativeReceived > 0) {
            IWETH9(wethAsset).deposit{value: nativeReceived}();
        }

        uint256 wethAfter = IERC20(wethAsset).balanceOf(address(this));
        uint256 balanceOut = wethAfter > wethBefore ? wethAfter - wethBefore : 0;
        if (wethOut == 0) wethOut = balanceOut;
        if (wethOut < minWethOut || balanceOut < minWethOut) revert InsufficientOutput();
    }

    function _checkpoint(address user) internal {
        uint256 shares = userShares[user];
        uint256 debt = userRewardDebt[user];
        uint256 accrued = (shares * accEthPerShareX128) / X128;
        if (accrued > debt) {
            userUnclaimedEth[user] += accrued - debt;
        }
        userRewardDebt[user] = accrued;
    }

    function _validateStableAsset(address asset) internal view {
        if (asset != usdc && asset != usdt0) revert UnsupportedAsset();
    }
}
