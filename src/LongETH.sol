// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {ReentrancyGuardTransient} from "openzeppelin-contracts/contracts/utils/ReentrancyGuardTransient.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {Position} from "@uniswap/v4-core/src/libraries/Position.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {TransientStateLibrary} from "@uniswap/v4-core/src/libraries/TransientStateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta, toBalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams, ModifyLiquidityParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {LiquidityAmounts} from "@uniswap/v4-core/test/utils/LiquidityAmounts.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
// Internal imports
import {BaseHook} from "v4-periphery/src/utils/BaseHook.sol";
import {CurrencySettler} from "@uniswap/v4-core/test/utils/CurrencySettler.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IETHEngine} from "./interfaces/IETHEngine.sol";
import {IYieldHub} from "./interfaces/IYieldHub.sol";
import {PoolId} from "@uniswap/v4-core/src/types/PoolId.sol";

/**
 * @title LongETH
 * @notice Uniswap v4 hook vault that routes pooled USDC/USDT into external yield sources via YieldHub.
 *
 * Users deposit stablecoins by minting receipt shares and withdraw by burning shares. Stable yield is retained
 * in-vault and can be realized on withdrawal or claimed via `claimStableYield`. Protocol fees are captured on swaps
 * (stable-only, via afterSwap return delta) and on realized stable yield (withdrawals/claims), then forwarded to
 * ETHEngine as stable revenue and later converted to WETH by ETHEngine buy policy.
 */
contract LongETH is BaseHook, ERC20, ReentrancyGuardTransient, IUnlockCallback, Ownable {
    using TransientStateLibrary for IPoolManager;
    using StateLibrary for IPoolManager;
    using CurrencySettler for Currency;
    using SafeCast for *;
    using Math for uint256;
    using SafeERC20 for IERC20;

    /// @dev Hooked pool key managed by this contract (single-pool hook model).
    PoolKey private _poolKey;

    /// @dev Unified yield hub address used for all asset routing.
    address private _yieldHub;

    uint24 public constant LP_FEE = 8; // 0.0008%
    uint256 public constant SWAP_FEE_PPM = 50;
    uint256 public constant YIELD_FEE_PPM = 50;
    uint256 public constant FEE_DENOMINATOR = 1_000_000;

    /// @dev Max hook fee supported by Uniswap v4 (100% in hundredths of a bip).
    uint24 internal constant MAX_HOOK_FEE = 1e6;

    address internal constant ETH = 0x0000000000000000000000000000000000000000;

    address internal usdc;
    address internal usdt;
    /// @dev Optional external ETH engine used for v2 accounting/execution.
    address public ethEngine;

    /// @dev Tracks the principal amount (total deposits - total withdrawals) per currency for yield calculation
    mapping(Currency => uint256) private _principalAmount;
    /// @dev Stable yield accumulator per currency (scaled by 1e18).
    mapping(Currency => uint256) private _accStablePerShare;
    /// @dev Last observed aggregate yield per currency used for delta-based checkpointing.
    mapping(Currency => uint256) private _lastStableYield;
    /// @dev User stable reward debt per currency for transfer-safe claim accounting.
    mapping(Currency => mapping(address => uint256)) private _stableRewardDebt;
    /// @dev Stable swap fees captured via afterSwap return delta and awaiting forwarding to ETHEngine.
    mapping(Currency => uint256) private _pendingSwapFees;

    /// @dev Error thrown when trying to initialize a pool that has already been initialized.
    error AlreadyInitialized();

    /// @dev Error thrown when attempting to interact with a pool that has not been initialized.
    error NotInitialized();

    /// @dev Error thrown when attempting to add or remove liquidity with zero shares.
    error ZeroShares();

    /// @dev Error thrown when the message value doesn't match the expected amount for native ETH deposits.
    error InvalidMsgValue();

    /// @dev Error thrown when the refund fails.
    error RefundFailed();
    /// @dev Error thrown when there is no stable yield to claim.
    error NoStableYieldToClaim();

    /// @dev Error thrown when liquidity is attempted to be added or removed via the `PoolManager`.
    error LiquidityOnlyViaHook();

    /**
     * @dev Emitted when a `sender` adds rehypothecated `shares` to the `poolKey` pool,
     *  transferring `amount0` of `currency0` and `amount1` of `currency1` to the hook.
     */
    event LiquidityAdded(
        address indexed sender, PoolKey indexed poolKey, uint256 shares, uint256 amount0, uint256 amount1
    );

    /**
     * @dev Emitted when a `sender` removes rehypothecated `liquidity` from the `poolKey` pool,
     *  receiving `amount0` of `currency0` and `amount1` of `currency1` from the hook.
     */
    event LiquidityRemoved(
        address indexed sender, PoolKey indexed poolKey, uint256 shares, uint256 amount0, uint256 amount1
    );

    /// @dev Emitted when yield hub address is reconfigured.
    event YieldHubSet(address indexed yieldHub);
    /// @dev Emitted when a user claims stable yield.
    event StableYieldClaimed(address indexed user, uint256 amount0, uint256 amount1);
    /// @dev Emitted when ETH engine integration address is changed.
    event EthEngineSet(address indexed engine);
    /// @dev Emitted when stable swap fee is captured by hook return delta.
    event SwapFeeCaptured(
        bytes32 indexed poolId,
        address indexed sender,
        address indexed asset,
        uint256 amount,
        uint256 pendingAmount
    );
    /// @dev Emitted when pending stable swap fee is forwarded to ETHEngine.
    event SwapFeeForwarded(address indexed asset, uint256 amount, uint256 pendingRemaining);

    event PoolInitialized(PoolKey indexed poolKey);

    constructor(IPoolManager _poolManager, address initialOwner, address _usdc, address _usdt)
        BaseHook(_poolManager)
        ERC20("Receipt Token", "RECP")
        Ownable(initialOwner)
    {
        usdc = _usdc;
        usdt = _usdt;
    }

    /**
     * Set the hooks permissions, specifically `beforeInitialize`, `beforeSwap`, `afterSwap`.
     * @return permissions The permissions for the hook.
     */
    function getHookPermissions() public pure virtual override returns (Hooks.Permissions memory permissions) {
        return Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: false,
            beforeAddLiquidity: true,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: false,
            afterSwapReturnDelta: true,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    /**
     * @dev Returns the `poolKey` for the hook pool. Note that the hook supports only one pool key.
     */
    function getPoolKey() public view returns (PoolKey memory poolKey) {
        return _poolKey;
    }

    /**
     * @dev Initialize the hook's `poolKey` pool. The key stored by the hook is unique and
     * should not be modified so that it can safely be used across the hook's lifecycle.
     * Note that the hook supports only one pool key.
     */
    function _beforeInitialize(address, PoolKey calldata key, uint160) internal virtual override returns (bytes4) {
        if (address(_poolKey.hooks) != address(0)) revert AlreadyInitialized();
        _poolKey = key;
        emit PoolInitialized(key);
        return this.beforeInitialize.selector;
    }

    /**
     * @dev Revert when liquidity is attempted to be added via the `PoolManager`.
     */
    function _beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        internal
        virtual
        override
        returns (bytes4)
    {
        revert LiquidityOnlyViaHook();
    }

    /**
     * @notice Mints receipt shares and deposits the corresponding stable amounts into configured yield hubs.
     * @dev Required token amounts are derived from `previewMint(shares)` at call time.
     * @param shares Amount of receipt shares to mint.
     * @return delta Signed token delta from the caller perspective (negative for deposits).
     */
    function addLiquidity(uint256 shares) public payable virtual nonReentrant returns (BalanceDelta delta) {
        if (address(_poolKey.hooks) == address(0)) revert NotInitialized();
        if (shares == 0) revert ZeroShares();

        (uint256 amount0, uint256 amount1) = previewMint(shares);

        _transferFromSenderToHook(_poolKey.currency0, amount0, msg.sender);
        _transferFromSenderToHook(_poolKey.currency1, amount1, msg.sender);

        _depositToYieldSource(_poolKey.currency0, amount0);
        _depositToYieldSource(_poolKey.currency1, amount1);

        _mint(msg.sender, shares);

        emit LiquidityAdded(msg.sender, _poolKey, shares, amount0, amount1);

        // forge-lint: disable-next-line(unsafe-typecast)
        return toBalanceDelta(-int256(amount0).toInt128(), -int256(amount1).toInt128());
    }

    /**
     * @notice Burns receipt shares and withdraws the corresponding stable amounts from configured yield hubs.
     * @dev Stable-yield fee is charged only on the yield portion of this withdrawal; principal remains withdrawable.
     * @param shares Amount of receipt shares to burn.
     * @return delta Signed token delta from the caller perspective (positive for withdrawals).
     */
    function removeLiquidity(uint256 shares) public virtual nonReentrant returns (BalanceDelta delta) {
        if (address(_poolKey.hooks) == address(0)) revert NotInitialized();
        if (shares == 0) revert ZeroShares();

        (uint256 amount0, uint256 amount1) = previewRedeem(shares);
        _burn(msg.sender, shares);

        uint256 net0 = _withdrawFromYieldSource(_poolKey.currency0, amount0, true);
        uint256 net1 = _withdrawFromYieldSource(_poolKey.currency1, amount1, true);

        _transferFromHookToSender(_poolKey.currency0, net0, msg.sender);
        _transferFromHookToSender(_poolKey.currency1, net1, msg.sender);
        _settleEthYieldOnWithdraw(msg.sender);

        emit LiquidityRemoved(msg.sender, _poolKey, shares, net0, net1);

        // forge-lint: disable-next-line(unsafe-typecast)
        return toBalanceDelta(int256(net0).toInt128(), int256(net1).toInt128());
    }

    /// @dev Claims accrued ETH yield for the caller through the configured ETH engine.
    function claimEthYield() external nonReentrant returns (uint256 claimedAmount) {
        if (ethEngine == address(0)) revert("ETH Engine not set");
        IETHEngine engine = IETHEngine(ethEngine);
        engine.setUserShares(msg.sender, balanceOf(msg.sender));
        claimedAmount = engine.claimEthYieldFor(msg.sender, msg.sender);
    }

    /// @dev Claims the caller's pro-rata stable yield (USDC/USDT) without burning shares.
    ///      Principal remains in the vault; only yield is withdrawn.
    function claimStableYield() external nonReentrant returns (uint256 claimed0, uint256 claimed1) {
        if (address(_poolKey.hooks) == address(0)) revert NotInitialized();

        uint256 shares = balanceOf(msg.sender);
        uint256 supply = totalSupply();
        if (shares == 0 || supply == 0) revert NoStableYieldToClaim();

        claimed0 = _claimStableYieldForCurrency(_poolKey.currency0, msg.sender, shares, supply);
        claimed1 = _claimStableYieldForCurrency(_poolKey.currency1, msg.sender, shares, supply);
        if (claimed0 == 0 && claimed1 == 0) revert NoStableYieldToClaim();

        _transferFromHookToSender(_poolKey.currency0, claimed0, msg.sender);
        _transferFromHookToSender(_poolKey.currency1, claimed1, msg.sender);
        emit StableYieldClaimed(msg.sender, claimed0, claimed1);
    }

    /**
     * @dev Hook executed before a swap operation to provide liquidity from rehypothecated assets.
     *
     * Gets the amount of liquidity to be provided from yield sources and temporarily adds it to the pool,
     * in a Just-in-Time provision of liquidity.
     *
     * Note that at this point there are no actual transfers of tokens happening to the pool, instead,
     * thanks to the Flash Accounting model, this addition creates a currencyDelta to the hook, which
     * must be settled during the `_afterSwap` function before locking the poolManager again.
     */
    function _beforeSwap(
        address, /* sender */
        PoolKey calldata, /* key */
        SwapParams calldata, /* params */
        bytes calldata /* hookData */
    ) internal virtual override returns (bytes4, BeforeSwapDelta, uint24) {
        // Get the liquidity to be used from the amounts currently deposited in the yield sources
        uint256 liquidityToUse = _getLiquidityToUse();
        if (liquidityToUse > 0) _modifyLiquidity(liquidityToUse.toInt256());

        return (this.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, LP_FEE);
    }

    /**
     * @dev Hook executed after a swap operation to remove temporary liquidity and rebalance assets.
     *
     * Removes the liquidity that was temporarily added in `_beforeSwap`, and resolves the hook's
     * deltas in each currency in order to neutralize any pending debits or credits.
     */
    function _afterSwap(
        address sender,
        PoolKey calldata key,
        SwapParams calldata params, /* params */
        BalanceDelta delta, /* delta */
        bytes calldata /* hookData */
    ) internal virtual override returns (bytes4, int128) {
        uint128 liquidity = _getHookPositionLiquidity();
        (Currency unspecifiedCurrency, int128 unspecifiedAmount) =
            (params.amountSpecified < 0 == params.zeroForOne) ? (key.currency1, delta.amount1()) : (key.currency0, delta.amount0());

        int128 hookDeltaUnspecified = 0;
        uint256 feeAmount = 0;
        if (unspecifiedAmount > 0 && _isStableCurrency(unspecifiedCurrency)) {
            feeAmount = unspecifiedAmount.toUint256().mulDiv(SWAP_FEE_PPM, FEE_DENOMINATOR, Math.Rounding.Floor);
            if (feeAmount > 0) {
                hookDeltaUnspecified = int256(feeAmount).toInt128();
            }
        }

        // Remove hook owned liquidity from the pool
        if (liquidity > 0) {
            _removeLiquidity(liquidity);
        }

        if (feeAmount > 0) {
            // Pull fee amount from PoolManager inside unlock so hook-return delta can settle to zero.
            unspecifiedCurrency.take(poolManager, address(this), feeAmount, false);
            _pendingSwapFees[unspecifiedCurrency] += feeAmount;
            emit SwapFeeCaptured(
                PoolId.unwrap(key.toId()),
                sender,
                Currency.unwrap(unspecifiedCurrency),
                feeAmount,
                _pendingSwapFees[unspecifiedCurrency]
            );
        }

        // Best-effort flush for any fees already materialized on balance (in practice can be same-swap or next-swap).
        _forwardPendingSwapFee(_poolKey.currency0);
        _forwardPendingSwapFee(_poolKey.currency1);

        return (this.afterSwap.selector, hookDeltaUnspecified);
    }

    /**
     * @dev Takes or settles any pending `currencyDelta` delta with the poolManager by transferring from the yield
     * sources to the poolManager and vice versa, effectively neutralizing the Flash Accounting deltas before being
     * able to lock the poolManager again.
     */
    function _resolveHookDelta(Currency currency) internal virtual {
        int256 currencyDelta = poolManager.currencyDelta(address(this), currency);
        if (currencyDelta > 0) {
            currency.take(poolManager, address(this), currencyDelta.toUint256(), false);
            _depositToYieldSource(currency, currencyDelta.toUint256());
        }
        if (currencyDelta < 0) {
            uint256 amount = (-currencyDelta).toUint256();
            _withdrawFromYieldSource(currency, amount, false);
            currency.settle(poolManager, address(this), amount, false);
        }
    }

    /**
     * @dev Preview the amounts of currency0 and currency1 required for minting a specific amount of shares.
     *
     * NOTE: Rounds up, benefiting current liquidity providers.
     */
    function previewMint(uint256 shares) public view virtual returns (uint256 amount0, uint256 amount1) {
        return _sharesToAmounts(shares, Math.Rounding.Ceil);
    }

    /**
     * @dev Preview the amounts of currency0 and currency1 to be received for redeeming a specific amount of shares.
     *
     * NOTE: Rounds down, benefiting current liquidity providers.
     */
    function previewRedeem(uint256 shares) public view virtual returns (uint256 amount0, uint256 amount1) {
        return _sharesToAmounts(shares, Math.Rounding.Floor);
    }

    /**
     * @dev Preview the shares that would be minted for depositing specific amounts of currency0 and currency1.
     *
     * NOTE: Rounds down, benefiting current liquidity providers (user gets fewer shares).
     * @param amount0 The amount of currency0 to deposit
     * @param amount1 The amount of currency1 to deposit
     * @return shares The number of shares that would be minted
     */
    function previewDeposit(uint256 amount0, uint256 amount1) public view virtual returns (uint256 shares) {
        return _amountsToShares(amount0, amount1, Math.Rounding.Floor);
    }

    /**
     * @dev Preview the shares that need to be burned to withdraw specific amounts of currency0 and currency1.
     *
     * NOTE: Rounds up, benefiting current liquidity providers (user must burn more shares).
     * @param amount0 The amount of currency0 to withdraw
     * @param amount1 The amount of currency1 to withdraw
     * @return shares The number of shares that would need to be burned
     */
    function previewWithdraw(uint256 amount0, uint256 amount1) public view virtual returns (uint256 shares) {
        return _amountsToShares(amount0, amount1, Math.Rounding.Ceil);
    }

    /**
     * @dev Calculates the amounts of currency0 and currency1 required for minting or redeeming a given amount of shares.
     *
     * If the hook has not emitted shares yet, the initial mint/redeem ratio is determined by the internal pool price.
     * Otherwise, it is determined by the ratio of the hook balances in the yield sources.
     */
    function _sharesToAmounts(uint256 shares, Math.Rounding rounding)
        internal
        view
        virtual
        returns (uint256 amount0, uint256 amount1)
    {
        // If the hook has not emitted shares yet, then consider `liquidity == shares`
        if (totalSupply() == 0) {
            (uint160 currentSqrtPriceX96,,,) = poolManager.getSlot0(_poolKey.toId());
            return LiquidityAmounts.getAmountsForLiquidity(
                currentSqrtPriceX96,
                TickMath.getSqrtPriceAtTick(getTickLower()), // @note tighten ranges?
                TickMath.getSqrtPriceAtTick(getTickUpper()),
                shares.toUint128()
            );
        } else {
            amount0 = _shareToAmount(shares, _poolKey.currency0, rounding);
            amount1 = _shareToAmount(shares, _poolKey.currency1, rounding);
        }
    }

    /**
     * @dev Converts receipt shares to an underlying token amount using the selected rounding mode.
     */
    function _shareToAmount(uint256 shares, Currency currency, Math.Rounding rounding)
        internal
        view
        virtual
        returns (uint256 amount)
    {
        uint256 totalAmount = _getAmountInYieldSource(currency);
        if (totalAmount == 0) return 0;

        return shares.mulDiv(totalAmount, totalSupply(), rounding);
    }

    /**
     * @dev Calculates the shares from given amounts of currency0 and currency1.
     *
     * If the hook has not emitted shares yet, uses LiquidityAmounts to calculate shares from the pool price.
     * Otherwise, returns the minimum shares obtainable from either token (to maintain ratio).
     */
    function _amountsToShares(uint256 amount0, uint256 amount1, Math.Rounding rounding)
        internal
        view
        virtual
        returns (uint256 shares)
    {
        // If the hook has not emitted shares yet, calculate based on pool price
        if (totalSupply() == 0) {
            (uint160 currentSqrtPriceX96,,,) = poolManager.getSlot0(_poolKey.toId());
            return LiquidityAmounts.getLiquidityForAmounts(
                currentSqrtPriceX96,
                TickMath.getSqrtPriceAtTick(getTickLower()),
                TickMath.getSqrtPriceAtTick(getTickUpper()),
                amount0,
                amount1
            );
        } else {
            // Calculate shares from each token and return the minimum (limiting factor)
            uint256 shares0 = _amountToShare(amount0, _poolKey.currency0, rounding);
            uint256 shares1 = _amountToShare(amount1, _poolKey.currency1, rounding);
            return shares0 < shares1 ? shares0 : shares1;
        }
    }

    /**
     * @dev Converts an underlying token amount to receipt shares using the selected rounding mode.
     */
    function _amountToShare(uint256 amount, Currency currency, Math.Rounding rounding)
        internal
        view
        virtual
        returns (uint256 shares)
    {
        uint256 totalAmount = _getAmountInYieldSource(currency);
        if (totalAmount == 0) return 0;

        return amount.mulDiv(totalSupply(), totalAmount, rounding);
    }

    /**
     * @dev Calculates the `liquidity` to be provided just-in-time for incoming swaps.
     *
     * By default, returns the maximum liquidity that can be provided given the current balances
     * of the hook in the yield sources.
     *
     * Since the internal pool price (ratio of currency0 to currency1) must be preserved for providing
     * liquidity to the single hook-owned position range, not necessarily all the assets in the yield
     * sources may be utilizable as liquidity if the ratio has diverged from the internal pool price.
     *
     * i.e if the pool price is currently [1:1], but due to divergences in the yield sources the assets
     * are [100, 110], then only [100, 100] is utilizable and will be returned by this function in equivalent
     * liquidity units, as it is the maximum amount of assets utilizable given the current pool price ratio.
     *
     * NOTE: Since liquidity is provided and withdrawn transiently during flash accounting, it can be virtually
     * inflated for performing "leveraged liquidity" strategies, which would give better pricing to swappers at
     * the cost of the profitability of LP's and increased risks.
     */
    function _getLiquidityToUse() internal view virtual returns (uint256) {
        (uint160 currentSqrtPriceX96,,,) = poolManager.getSlot0(_poolKey.toId());

        return LiquidityAmounts.getLiquidityForAmounts(
            currentSqrtPriceX96,
            TickMath.getSqrtPriceAtTick(getTickLower()),
            TickMath.getSqrtPriceAtTick(getTickUpper()),
            _getAmountInYieldSource(_poolKey.currency0),
            _getAmountInYieldSource(_poolKey.currency1)
        );
    }

    // @note this is where we can speifiy the amount of liqudity that should stay in the hook.
    /**
     * @dev Retrieves the current `liquidity` of the hook owned liquidity position in the `_poolKey` pool.
     *
     * NOTE: Given that just-in-time liquidity provisioning is performed, this function will only return non-zero values
     * while the liquidity is briefly inside the pool, which is exclusively between `beforeSwap` and `afterSwap`). It will
     * return zero in any other point in the hook lifecycle. For determining the hook balances in any other point, use
     * {_getAmountInYieldSource}.
     */
    function _getHookPositionLiquidity() internal view virtual returns (uint128 liquidity) {
        bytes32 positionKey = Position.calculatePositionKey(address(this), getTickLower(), getTickUpper(), bytes32(0));
        return poolManager.getPositionLiquidity(_poolKey.toId(), positionKey);
    }

    /**
     * @dev Returns the lower tick boundary for the hook's liquidity position.
     *
     * Can be overridden to customize the tick boundary.
     */
    function getTickLower() public view virtual returns (int24) {
        return TickMath.minUsableTick(_poolKey.tickSpacing);
    }

    /**
     * @dev Returns the upper tick boundary for the hook's liquidity position.
     *
     * Can be overridden to customize the tick boundary.
     */
    function getTickUpper() public view virtual returns (int24) {
        return TickMath.maxUsableTick(_poolKey.tickSpacing);
    }

    /**
     * @dev Modifies the hook's liquidity position in the pool.
     *
     * Positive liquidityDelta adds liquidity, while negative removes it.
     */
    function _modifyLiquidity(int256 liquidityDelta) internal virtual returns (BalanceDelta delta) {
        (delta,) = poolManager.modifyLiquidity(
            _poolKey,
            ModifyLiquidityParams({
                tickLower: getTickLower(),
                tickUpper: getTickUpper(),
                liquidityDelta: liquidityDelta,
                salt: bytes32(0)
            }),
            ""
        );
    }

    /**
     * @dev Transfers an input currency amount from `sender` to this hook.
     *      Supports native ETH (`currency == address(0)`) and refunds excess `msg.value`.
     */
    function _transferFromSenderToHook(Currency currency, uint256 amount, address sender) internal virtual {
        if (!currency.isAddressZero()) {
            IERC20(Currency.unwrap(currency)).safeTransferFrom(sender, address(this), amount);
        } else {
            if (msg.value < amount) revert InvalidMsgValue();
            if (msg.value > amount) {
                // slither-disable-next-line arbitrary-send-eth
                (bool success,) = msg.sender.call{value: msg.value - amount}("");
                if (!success) revert RefundFailed();
            }
        }
    }

    /**
     * @dev Transfers the `amount` of `currency` from the hook to the `sender`.
     */
    function _transferFromHookToSender(Currency currency, uint256 amount, address sender) internal virtual {
        currency.transfer(sender, amount);
    }

    /// @dev Sync stable reward debt and external ETH engine share state after any mint/burn/transfer.
    function _update(address from, address to, uint256 value) internal virtual override {
        if (value > 0 && address(_poolKey.hooks) != address(0)) {
            _checkpointStableYield(_poolKey.currency0);
            _checkpointStableYield(_poolKey.currency1);

            uint256 debtDelta0 = value.mulDiv(_accStablePerShare[_poolKey.currency0], 1e18, Math.Rounding.Floor);
            uint256 debtDelta1 = value.mulDiv(_accStablePerShare[_poolKey.currency1], 1e18, Math.Rounding.Floor);

            if (from != address(0)) {
                uint256 fromDebt0 = _stableRewardDebt[_poolKey.currency0][from];
                uint256 fromDebt1 = _stableRewardDebt[_poolKey.currency1][from];
                _stableRewardDebt[_poolKey.currency0][from] = fromDebt0 > debtDelta0 ? fromDebt0 - debtDelta0 : 0;
                _stableRewardDebt[_poolKey.currency1][from] = fromDebt1 > debtDelta1 ? fromDebt1 - debtDelta1 : 0;
            }
            if (to != address(0)) {
                _stableRewardDebt[_poolKey.currency0][to] += debtDelta0;
                _stableRewardDebt[_poolKey.currency1][to] += debtDelta1;
            }
        }

        super._update(from, to, value);

        _syncEthEngineState(from, to);
    }

    /// @notice Returns the configured yield hub for supported pool currencies.
    function getCurrencyYieldSource(Currency currency) public view virtual returns (address yieldSource) {
        PoolKey memory poolKey = getPoolKey();
        bool supported = poolKey.currency0 == currency || poolKey.currency1 == currency;
        if (!supported) revert("Currency not Supported");
        return _yieldHub;
    }

    /// @dev Deposits stable `amount` into the currency-specific yield hub and increases tracked principal.
    function _depositToYieldSource(Currency currency, uint256 amount) internal virtual {
        address yieldSource = getCurrencyYieldSource(currency);
        if (yieldSource == address(0)) revert("Yield Source not Supported");
        IERC20(Currency.unwrap(currency)).forceApprove(yieldSource, amount);
        IYieldHub(yieldSource).deposit(Currency.unwrap(currency), amount);
        // Track principal for yield calculation
        _principalAmount[currency] += amount;
    }

    /**
     * @dev Withdraws a specified `amount` of `currency` from its corresponding yield source.
     *
     * Yield (delta) = totalBalance - principal. We charge yield fee only on explicit user withdrawals
     * (`collectFeeNow = true`) and only from the yield portion of that withdrawal.
     *
     * During internal swap delta settlement (`collectFeeNow = false`), no yield fee is charged.
     *
     * @return netAmount The amount of currency withdrawn after fee handling.
     */
    function _withdrawFromYieldSource(Currency currency, uint256 amount, bool collectFeeNow)
        internal
        virtual
        returns (uint256 netAmount)
    {
        address yieldSource = getCurrencyYieldSource(currency);
        if (yieldSource == address(0)) revert("Yield Source not Supported");

        uint256 totalBalance = _getAmountInYieldSource(currency);
        uint256 principal = _principalAmount[currency];
        uint256 feeAmount = 0;
        if (collectFeeNow && totalBalance > principal && totalBalance > 0) {
            uint256 delta = totalBalance - principal;
            uint256 yieldInWithdrawal = (delta * amount) / totalBalance;
            feeAmount = yieldInWithdrawal.mulDiv(YIELD_FEE_PPM, FEE_DENOMINATOR, Math.Rounding.Floor);
        }

        uint256 amountToWithdraw = amount;

        IYieldHub(yieldSource).withdraw(address(Currency.unwrap(currency)), amountToWithdraw, address(this));

        if (totalBalance == 0) {
            return amount;
        }

        uint256 chargedFee = 0;
        if (feeAmount > 0 && collectFeeNow) {
            chargedFee = _feeCollector(currency, feeAmount);
            if (chargedFee > amount) chargedFee = amount;
        }

        // Reduce principal proportionally so the next LP's withdrawal does not treat principal as yield
        _principalAmount[currency] = principal * (totalBalance - amountToWithdraw) / totalBalance;
        _lastStableYield[currency] = _currentYieldForCurrency(currency);

        return amount - chargedFee;
    }

    /**
     * @dev Gets the `amount` of `currency` managed in its corresponding yield source.
     */
    function _getAmountInYieldSource(Currency currency) internal view virtual returns (uint256 amount) {
        address hub = getCurrencyYieldSource(currency);
        if (hub == address(0)) revert("Yield Source not Supported");
        return IYieldHub(hub).totalManagedAssets(Currency.unwrap(currency));
    }

    /// @dev Returns pending stable swap fees that were captured but not yet forwarded to ETHEngine.
    function getAccumulatedFees(Currency currency) public view virtual returns (uint256) {
        return _pendingSwapFees[currency];
    }

    /**
     * @dev Forwards pending stable swap fees to ETHEngine using available on-contract balance.
     * If fee balance is not yet materialized this call is a no-op and pending is retained.
     */
    function _forwardPendingSwapFee(Currency currency) internal virtual {
        uint256 pending = _pendingSwapFees[currency];
        if (pending == 0 || ethEngine == address(0)) return;

        IERC20 token = IERC20(Currency.unwrap(currency));
        uint256 available = token.balanceOf(address(this));
        if (available == 0) return;

        uint256 forwardAmount = available < pending ? available : pending;
        _pendingSwapFees[currency] = pending - forwardAmount;
        token.safeTransfer(ethEngine, forwardAmount);
        IETHEngine(ethEngine).harvestFees(Currency.unwrap(currency), forwardAmount);

        emit SwapFeeForwarded(Currency.unwrap(currency), forwardAmount, _pendingSwapFees[currency]);
    }

    /// @dev Syncs LongETH share/accounting snapshots into the external ETH engine, when configured.
    function _syncEthEngineState(address from, address to) internal {
        if (ethEngine == address(0)) return;

        uint256 stableTotal = 0;
        if (address(_poolKey.hooks) != address(0) && _yieldHub != address(0)) {
            stableTotal = _getAmountInYieldSource(_poolKey.currency0) + _getAmountInYieldSource(_poolKey.currency1);
        }

        IETHEngine engine = IETHEngine(ethEngine);
        engine.syncPoolState(stableTotal, totalSupply());
        if (from != address(0)) engine.setUserShares(from, balanceOf(from));
        if (to != address(0) && to != from) engine.setUserShares(to, balanceOf(to));
    }

    /// @dev LongETH no longer uses unlock callbacks; kept for interface compatibility.
    function unlockCallback(bytes calldata data) external override onlyPoolManager returns (bytes memory) {
        data;
        return "";
    }

    /**
     * @dev Claims checkpointed stable yield for a single currency and charges stable-yield fee.
     * @param currency Currency to claim yield from.
     * @param user User claiming yield.
     * @param shares User share balance.
     * @param supply Total share supply.
     * @return netClaimed Net stable amount claimed after fee.
     */
    function _claimStableYieldForCurrency(Currency currency, address user, uint256 shares, uint256 supply)
        internal
        virtual
        returns (uint256 netClaimed)
    {
        _checkpointStableYield(currency);
        if (supply == 0 || shares == 0) {
            _stableRewardDebt[currency][user] = 0;
            return 0;
        }

        uint256 accrued = shares.mulDiv(_accStablePerShare[currency], 1e18, Math.Rounding.Floor);
        uint256 debt = _stableRewardDebt[currency][user];
        if (accrued <= debt) {
            _stableRewardDebt[currency][user] = accrued;
            return 0;
        }

        uint256 claimAmount = accrued - debt;
        if (claimAmount == 0) {
            _stableRewardDebt[currency][user] = accrued;
            return 0;
        }

        address yieldSource = getCurrencyYieldSource(currency);
        IYieldHub(yieldSource).withdraw(address(Currency.unwrap(currency)), claimAmount, address(this));
        uint256 feeAmount = claimAmount.mulDiv(YIELD_FEE_PPM, FEE_DENOMINATOR, Math.Rounding.Floor);
        uint256 chargedFee = feeAmount == 0 ? 0 : _feeCollector(currency, feeAmount);
        if (chargedFee > claimAmount) chargedFee = claimAmount;
        _stableRewardDebt[currency][user] = accrued;
        _lastStableYield[currency] = _currentYieldForCurrency(currency);
        return claimAmount - chargedFee;
    }

    /// @dev Checkpoints newly accrued stable yield into per-share accumulator for `currency`.
    function _checkpointStableYield(Currency currency) internal {
        uint256 currentYield = _currentYieldForCurrency(currency);
        uint256 lastYield = _lastStableYield[currency];
        if (currentYield <= lastYield) {
            _lastStableYield[currency] = currentYield;
            return;
        }

        uint256 newYield = currentYield - lastYield;
        uint256 supply = totalSupply();
        if (supply == 0) {
            // No LPs to distribute to; fold newly accrued yield into principal.
            _principalAmount[currency] += newYield;
            return;
        }

        _accStablePerShare[currency] += newYield.mulDiv(1e18, supply, Math.Rounding.Floor);
        _lastStableYield[currency] = currentYield;
    }

    /// @dev Preview accumulator value including currently uncheckpointed stable yield delta.
    function _previewStableAccPerShare(Currency currency, uint256 supply) internal view returns (uint256 acc) {
        acc = _accStablePerShare[currency];
        if (supply == 0) return acc;

        uint256 currentYield = _currentYieldForCurrency(currency);
        uint256 lastYield = _lastStableYield[currency];
        if (currentYield <= lastYield) return acc;

        uint256 newYield = currentYield - lastYield;
        acc += newYield.mulDiv(1e18, supply, Math.Rounding.Floor);
    }

    /**
     * @dev Removes temporary in-pool hook liquidity and settles any resulting hook currency deltas.
     */
    function _removeLiquidity(uint128 liquidity) internal virtual {
        _modifyLiquidity(-liquidity.toInt256());

        // Take or settle any pending deltas with the PoolManager
        _resolveHookDelta(_poolKey.currency0);
        _resolveHookDelta(_poolKey.currency1);
    }

    /**
     * @notice Returns current underlying amount held in the configured yield source for `currency`.
     */
    function getAmountInYieldSource(Currency currency) public view returns (uint256) {
        return _getAmountInYieldSource(currency);
    }

    /// @notice Returns tracked principal amount for a given currency.
    function principalAmount(Currency currency) public view returns (uint256) {
        return _principalAmount[currency];
    }

    /// @notice Returns current total stable yield in the pool (currency0/currency1), before per-user fee application.
    function currentStableYield() public view returns (uint256 yield0, uint256 yield1) {
        if (address(_poolKey.hooks) == address(0)) return (0, 0);
        yield0 = _currentYieldForCurrency(_poolKey.currency0);
        yield1 = _currentYieldForCurrency(_poolKey.currency1);
    }

    /// @notice Returns current net claimable stable yield for a user (after yield fee).
    function pendingStableYield(address user) public view returns (uint256 amount0, uint256 amount1) {
        if (address(_poolKey.hooks) == address(0)) return (0, 0);
        uint256 shares = balanceOf(user);
        uint256 supply = totalSupply();
        if (shares == 0 || supply == 0) return (0, 0);

        uint256 acc0 = _previewStableAccPerShare(_poolKey.currency0, supply);
        uint256 acc1 = _previewStableAccPerShare(_poolKey.currency1, supply);
        uint256 accrued0 = shares.mulDiv(acc0, 1e18, Math.Rounding.Floor);
        uint256 accrued1 = shares.mulDiv(acc1, 1e18, Math.Rounding.Floor);

        if (accrued0 == 0 || accrued0 <= _stableRewardDebt[_poolKey.currency0][user]) {
            amount0 = 0;
        } else {
            uint256 gross0 = accrued0 - _stableRewardDebt[_poolKey.currency0][user];
            amount0 = gross0 - gross0.mulDiv(YIELD_FEE_PPM, FEE_DENOMINATOR, Math.Rounding.Floor);
        }
        if (accrued1 == 0 || accrued1 <= _stableRewardDebt[_poolKey.currency1][user]) {
            amount1 = 0;
        } else {
            uint256 gross1 = accrued1 - _stableRewardDebt[_poolKey.currency1][user];
            amount1 = gross1 - gross1.mulDiv(YIELD_FEE_PPM, FEE_DENOMINATOR, Math.Rounding.Floor);
        }
    }

    /// @dev Protocol-owned ETH principal reported by the external ETH engine.
    function ethPrincipal() public view returns (uint256) {
        if (ethEngine == address(0)) return 0;
        return IETHEngine(ethEngine).ethPrincipal();
    }

    /// @dev Global ETH-yield accumulator reported by the external ETH engine.
    function accEthPerShare() public view returns (uint256) {
        if (ethEngine == address(0)) return 0;
        return IETHEngine(ethEngine).accEthPerShare();
    }

    /// @dev Total ETH yield already accounted by the external ETH engine.
    function totalAccountedEthYield() public view returns (uint256) {
        if (ethEngine == address(0)) return 0;
        return IETHEngine(ethEngine).totalAccountedEthYield();
    }

    /// @dev Pending ETH yield claimable by `user` as reported by the external ETH engine.
    function pendingEthYield(address user) public view returns (uint256) {
        if (ethEngine == address(0)) return 0;
        return IETHEngine(ethEngine).pendingEthYield(user);
    }

    /// @dev Returns gross yield for a currency: max(underlyingBalance - trackedPrincipal, 0).
    function _currentYieldForCurrency(Currency currency) internal view returns (uint256) {
        uint256 totalBalance = _getAmountInYieldSource(currency);
        uint256 principal = _principalAmount[currency];
        return totalBalance > principal ? totalBalance - principal : 0;
    }

    /// @notice Sets the unified yield hub used for all stable routing.
    function setYieldHub(address yieldHub_) external onlyOwner {
        // Governance/trust assumption: owner can reconfigure external integrations and should be secured/timelocked in production.
        _yieldHub = yieldHub_;
        emit YieldHubSet(yieldHub_);
    }

    /// @notice Sets optional ETH engine integration contract used for v2 accounting/execution.
    function setEthEngine(address engine) external onlyOwner {
        ethEngine = engine;
        emit EthEngineSet(engine);
    }

    /**
     * @notice Returns active source metadata in YieldHub for a supported pool currency.
     * @param currency Pool currency (currency0 or currency1).
     * @return sourceId Active source identifier in YieldHub.
     * @return adapter Active source adapter address in YieldHub.
     */
    function getActiveYieldSourceForCurrency(Currency currency) external view returns (bytes32 sourceId, address adapter) {
        address hub = getCurrencyYieldSource(currency);
        if (hub == address(0)) revert("Yield Source not Supported");
        return IYieldHub(hub).activeSource(Currency.unwrap(currency));
    }

    /// @dev Returns true when `currency` matches one of the stable assets this hook manages.
    function _isStableCurrency(Currency currency) internal view returns (bool) {
        address asset = Currency.unwrap(currency);
        return asset == usdc || asset == usdt;
    }

    /**
     * @dev Charges stable fee and forwards it to the external ETH engine.
     * @param currency Stable currency fee is charged in.
     * @param feeAmount Fee amount to charge in stable token units.
     * @return amountSettled Stable amount charged to user immediately.
     */
    function _feeCollector(Currency currency, uint256 feeAmount) internal virtual returns (uint256 amountSettled) {
        if (feeAmount == 0) return 0;
        if (ethEngine == address(0)) return feeAmount;

        IERC20(Currency.unwrap(currency)).safeTransfer(ethEngine, feeAmount);
        IETHEngine(ethEngine).harvestFees(Currency.unwrap(currency), feeAmount);
        return feeAmount;
    }

    function _settleEthYieldOnWithdraw(address user) internal {
        if (ethEngine == address(0)) return;
        if (IETHEngine(ethEngine).pendingEthYield(user) == 0) return;
        IETHEngine(ethEngine).claimEthYieldFor(user, user);
    }

    // solhint-disable-next-line
    receive() external payable virtual {}
}
