// SPDX-License-Identifier: MIT

pragma solidity ^0.8.10;

import {ERC20Mock} from "./ERC20Mock.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPool, DataTypes} from "aave-v3-origin/src/contracts/interfaces/IPool.sol";
import {IPoolAddressesProvider} from "aave-v3-origin/src/contracts/interfaces/IPoolAddressesProvider.sol";

contract AaveMock is IPool {
    IERC20 public token;
    ERC20Mock public aToken;

    /// @dev Total underlying balance in the pool (deposits + yield). aTokens represent pro-rata shares.
    uint256 public totalUnderlyingBalance;
    mapping(address => uint256) public borrowAmounts;

    error AaveWrongAddress();
    error AaveInsufficientBalance();
    error NotImplemented();

    constructor(address _token, address _aToken) {
        token = IERC20(_token);
        aToken = ERC20Mock(_aToken);
    }

    /// @notice Underlying value of a user's aToken balance (pro-rata share of total pool).
    function balanceOfUnderlying(address user) public view returns (uint256) {
        uint256 aTokenSupply = aToken.totalSupply();
        if (aTokenSupply == 0) return 0;
        return (aToken.balanceOf(user) * totalUnderlyingBalance) / aTokenSupply;
    }

    /// @notice Simulate yield: pull `amount` of underlying from the caller and add to the pool's total balance.
    ///         Caller must have approved this contract for at least `amount`.
    function addYield(uint256 amount) external {
        if (amount == 0) return;
        if (token.balanceOf(msg.sender) < amount) revert AaveInsufficientBalance();
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transferFrom(msg.sender, address(this), amount);
        totalUnderlyingBalance += amount;
    }

    /// @dev Test helper: override pool-level underlying accounting to simulate reserve/account mismatches.
    function setTotalUnderlyingBalance(uint256 amount) external {
        totalUnderlyingBalance = amount;
    }

    /// @notice Supply: pull asset from msg.sender, mint aTokens to onBehalfOf (matches Aave: caller supplies, onBehalfOf receives aTokens).
    function supply(address asset, uint256 amount, address onBehalfOf, uint16) public {
        if (asset != address(token)) {
            revert AaveWrongAddress();
        }

        if (token.balanceOf(msg.sender) < amount) {
            revert AaveInsufficientBalance();
        }

        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transferFrom(msg.sender, address(this), amount);

        uint256 aTokenSupply = aToken.totalSupply();
        uint256 sharesToMint = (aTokenSupply == 0 || totalUnderlyingBalance == 0)
            ? amount
            : (amount * aTokenSupply) / totalUnderlyingBalance;
        totalUnderlyingBalance += amount;

        aToken.mint(onBehalfOf, sharesToMint);
    }

    function withdraw(address asset, uint256 amount, address to) public returns (uint256) {
        if (asset != address(token)) {
            revert AaveWrongAddress();
        }

        if (token.balanceOf(address(this)) < amount) {
            revert AaveInsufficientBalance();
        }
        if (amount > totalUnderlyingBalance) revert AaveInsufficientBalance();

        uint256 aTokenSupply = aToken.totalSupply();
        if (aTokenSupply == 0) revert AaveInsufficientBalance();
        // Round up so we don't over-give
        uint256 sharesToBurn = (amount * aTokenSupply + totalUnderlyingBalance - 1) / totalUnderlyingBalance;
        if (aToken.balanceOf(msg.sender) < sharesToBurn) revert AaveInsufficientBalance();

        totalUnderlyingBalance -= amount;
        aToken.burn(msg.sender, sharesToBurn);

        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transfer(to, amount);

        return amount;
    }

    function borrow(address asset, uint256 amount, uint256, uint16, address onBehalfOf) public {
        if (asset == address(token)) {
            borrowAmounts[onBehalfOf] += amount;
            // forge-lint: disable-next-line(erc20-unchecked-transfer)
            token.transferFrom(onBehalfOf, address(this), amount);
            aToken.mint(onBehalfOf, amount);
        }
    }

    function repay(address asset, uint256 amount, uint256, address onBehalfOf) public returns (uint256) {
        if (asset != address(token)) {
            revert AaveWrongAddress();
        }

        if (borrowAmounts[onBehalfOf] < amount) {
            revert AaveInsufficientBalance();
        }

        if (token.balanceOf(msg.sender) < amount) {
            revert AaveInsufficientBalance();
        }

        borrowAmounts[onBehalfOf] -= amount;
        // forge-lint: disable-next-line(erc20-unchecked-transfer)
        token.transferFrom(msg.sender, address(this), amount);
        aToken.burn(onBehalfOf, amount);

        return amount;
    }

    function repayWithATokens(address asset, uint256 amount, uint256) public returns (uint256) {
        if (asset != address(token)) {
            revert AaveWrongAddress();
        }

        if (borrowAmounts[msg.sender] < amount) {
            revert AaveInsufficientBalance();
        }

        uint256 aTokenSupply = aToken.totalSupply();
        if (aTokenSupply == 0) revert AaveInsufficientBalance();
        uint256 sharesToBurn = (amount * aTokenSupply + totalUnderlyingBalance - 1) / totalUnderlyingBalance;
        if (aToken.balanceOf(msg.sender) < sharesToBurn) revert AaveInsufficientBalance();

        aToken.burn(msg.sender, sharesToBurn);
        borrowAmounts[msg.sender] -= amount;

        return amount;
    }

    function getReserveData(address) public view returns (DataTypes.ReserveDataLegacy memory) {
        DataTypes.ReserveConfigurationMap memory config;

        DataTypes.ReserveDataLegacy memory params = DataTypes.ReserveDataLegacy({
            configuration: config,
            liquidityIndex: 0,
            currentLiquidityRate: 0,
            variableBorrowIndex: 0,
            currentVariableBorrowRate: 0,
            currentStableBorrowRate: 0,
            lastUpdateTimestamp: 0,
            id: 0,
            aTokenAddress: address(aToken),
            stableDebtTokenAddress: address(0),
            variableDebtTokenAddress: address(0),
            interestRateStrategyAddress: address(0),
            accruedToTreasury: 0,
            unbacked: 0,
            isolationModeTotalDebt: 0
        });

        return params;
    }

    function getUserAccountData(address user)
        public
        view
        returns (
            uint256 totalCollateralBase,
            uint256 totalDebtBase,
            uint256 availableBorrowsBase,
            uint256 currentLiquidationThreshold,
            uint256 ltv,
            uint256 healthFactor
        )
    {
        totalCollateralBase = balanceOfUnderlying(user);
        totalDebtBase = borrowAmounts[user];
        availableBorrowsBase = totalCollateralBase > totalDebtBase ? totalCollateralBase - totalDebtBase : 0;
        currentLiquidationThreshold = 1;
        ltv = 1;
        healthFactor =
            totalDebtBase == 0 ? type(uint256).max : (totalCollateralBase * currentLiquidationThreshold) / totalDebtBase;

        return
            (totalCollateralBase, totalDebtBase, availableBorrowsBase, currentLiquidationThreshold, ltv, healthFactor);
    }

    function claimAllRewardsToSelf(address[] calldata)
        public
        returns (address[] memory rewardsList, uint256[] memory claimedAmounts)
    {
        uint256 rewardAmount = 10;
        totalUnderlyingBalance += rewardAmount;
        uint256 aTokenSupply = aToken.totalSupply();
        uint256 sharesToMint =
            aTokenSupply == 0 ? rewardAmount : (rewardAmount * aTokenSupply) / (totalUnderlyingBalance - rewardAmount);
        aToken.mint(msg.sender, sharesToMint);

        rewardsList = new address[](2);
        rewardsList[0] = address(aToken);
        rewardsList[1] = address(0);

        claimedAmounts = new uint256[](2);
        claimedAmounts[0] = 10;
        claimedAmounts[1] = 0;

        return (rewardsList, claimedAmounts);
    }

    // ============ Stub implementations for IPool interface ============

    function supplyWithPermit(
        address asset,
        uint256 amount,
        address onBehalfOf,
        uint16 referralCode,
        uint256,
        uint8,
        bytes32,
        bytes32
    ) external {
        supply(asset, amount, onBehalfOf, referralCode);
    }

    function repayWithPermit(
        address asset,
        uint256 amount,
        uint256 interestRateMode,
        address onBehalfOf,
        uint256,
        uint8,
        bytes32,
        bytes32
    ) external returns (uint256) {
        return repay(asset, amount, interestRateMode, onBehalfOf);
    }

    function setUserUseReserveAsCollateral(address, bool) external {}

    function liquidationCall(address, address, address, uint256, bool) external {}

    function flashLoan(
        address,
        address[] calldata,
        uint256[] calldata,
        uint256[] calldata,
        address,
        bytes calldata,
        uint16
    ) external {}

    function flashLoanSimple(address, address, uint256, bytes calldata, uint16) external {}

    function initReserve(address, address, address) external {}

    function dropReserve(address) external {}

    function syncIndexesState(address) external {}

    function syncRatesState(address) external {}

    function setConfiguration(address, DataTypes.ReserveConfigurationMap calldata) external {}

    function getConfiguration(address) external pure returns (DataTypes.ReserveConfigurationMap memory) {
        return DataTypes.ReserveConfigurationMap({data: 0});
    }

    function getUserConfiguration(address) external pure returns (DataTypes.UserConfigurationMap memory) {
        return DataTypes.UserConfigurationMap({data: 0});
    }

    function getReserveNormalizedIncome(address) external pure returns (uint256) {
        return 1e27; // RAY
    }

    function getReserveNormalizedVariableDebt(address) external pure returns (uint256) {
        return 1e27; // RAY
    }

    function getVirtualUnderlyingBalance(address) external view returns (uint128) {
        return uint128(totalUnderlyingBalance);
    }

    function finalizeTransfer(address, address, address, uint256, uint256, uint256) external {}

    function getReservesList() external view returns (address[] memory) {
        address[] memory reserves = new address[](1);
        reserves[0] = address(token);
        return reserves;
    }

    function getReservesCount() external pure returns (uint256) {
        return 1;
    }

    function getReserveAddressById(uint16) external view returns (address) {
        return address(token);
    }

    function ADDRESSES_PROVIDER() external pure returns (IPoolAddressesProvider) {
        return IPoolAddressesProvider(address(0));
    }

    function RESERVE_INTEREST_RATE_STRATEGY() external pure returns (address) {
        return address(0);
    }

    function updateFlashloanPremium(uint128) external {}

    function configureEModeCategory(uint8, DataTypes.EModeCategoryBaseConfiguration memory) external {}

    function configureEModeCategoryCollateralBitmap(uint8, uint128) external {}

    function configureEModeCategoryBorrowableBitmap(uint8, uint128) external {}

    function getEModeCategoryData(uint8) external pure returns (DataTypes.EModeCategoryLegacy memory) {
        return DataTypes.EModeCategoryLegacy({
            ltv: 0,
            liquidationThreshold: 0,
            liquidationBonus: 0,
            priceSource: address(0),
            label: ""
        });
    }

    function getEModeCategoryLabel(uint8) external pure returns (string memory) {
        return "";
    }

    function getEModeCategoryCollateralConfig(uint8) external pure returns (DataTypes.CollateralConfig memory) {
        return DataTypes.CollateralConfig({ltv: 0, liquidationThreshold: 0, liquidationBonus: 0});
    }

    function getEModeCategoryCollateralBitmap(uint8) external pure returns (uint128) {
        return 0;
    }

    function getEModeCategoryBorrowableBitmap(uint8) external pure returns (uint128) {
        return 0;
    }

    function setUserEMode(uint8) external {}

    function getUserEMode(address) external pure returns (uint256) {
        return 0;
    }

    function resetIsolationModeTotalDebt(address) external {}

    function setLiquidationGracePeriod(address, uint40) external {}

    function getLiquidationGracePeriod(address) external pure returns (uint40) {
        return 0;
    }

    function FLASHLOAN_PREMIUM_TOTAL() external pure returns (uint128) {
        return 0;
    }

    function FLASHLOAN_PREMIUM_TO_PROTOCOL() external pure returns (uint128) {
        return 10000; // 100%
    }

    function MAX_NUMBER_RESERVES() external pure returns (uint16) {
        return 128;
    }

    function mintToTreasury(address[] calldata) external {}

    function rescueTokens(address, address, uint256) external {}

    function deposit(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external {
        supply(asset, amount, onBehalfOf, referralCode);
    }

    // YieldHub-compatible overload used by LongETH after refactor.
    function deposit(address asset, uint256 amount) external returns (uint256) {
        supply(asset, amount, msg.sender, 0);
        return amount;
    }

    // YieldHub-compatible getter used by LongETH after refactor.
    function totalManagedAssets(address asset) external view returns (uint256) {
        if (asset != address(token)) revert AaveWrongAddress();
        return totalUnderlyingBalance;
    }

    function eliminateReserveDeficit(address, uint256) external {}

    function approvePositionManager(address, bool) external {}

    function renouncePositionManagerRole(address) external {}

    function setUserUseReserveAsCollateralOnBehalfOf(address, bool, address) external {}

    function setUserEModeOnBehalfOf(uint8, address) external {}

    function isApprovedPositionManager(address, address) external pure returns (bool) {
        return false;
    }

    function getReserveDeficit(address) external pure returns (uint256) {
        return 0;
    }

    function getReserveAToken(address) external view returns (address) {
        return address(aToken);
    }

    function getReserveVariableDebtToken(address) external pure returns (address) {
        return address(0);
    }

    function getFlashLoanLogic() external pure returns (address) {
        return address(0);
    }

    function getBorrowLogic() external pure returns (address) {
        return address(0);
    }

    function getEModeLogic() external pure returns (address) {
        return address(0);
    }

    function getLiquidationLogic() external pure returns (address) {
        return address(0);
    }

    function getPoolLogic() external pure returns (address) {
        return address(0);
    }

    function getSupplyLogic() external pure returns (address) {
        return address(0);
    }
}
