// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPool} from "aave-v3-origin/src/contracts/interfaces/IPool.sol";

/// @notice Test-only YieldHub mock that routes each asset to an AaveMock pool.
contract YieldHubMock {
    using SafeERC20 for IERC20;

    mapping(address asset => address source) public sourceOf;

    error SourceNotSet();

    function setSource(address asset, address source) external {
        sourceOf[asset] = source;
    }

    function activeSource(address asset) external view returns (bytes32 sourceId, address adapter) {
        adapter = sourceOf[asset];
        if (adapter == address(0)) return (bytes32(0), address(0));
        sourceId = keccak256("MOCK_SOURCE");
    }

    function deposit(address asset, uint256 amount) external returns (uint256) {
        address source = sourceOf[asset];
        if (source == address(0)) revert SourceNotSet();
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        IERC20(asset).forceApprove(source, amount);
        IPool(source).deposit(asset, amount, address(this), 0);
        return amount;
    }

    function withdraw(address asset, uint256 amount, address to) external returns (uint256) {
        address source = sourceOf[asset];
        if (source == address(0)) revert SourceNotSet();
        return IPool(source).withdraw(asset, amount, to);
    }

    function totalManagedAssets(address asset) external view returns (uint256) {
        address source = sourceOf[asset];
        if (source == address(0)) return 0;
        address aToken = IPool(source).getReserveAToken(asset);
        uint256 aTokenBalance = IERC20(aToken).balanceOf(address(this));
        if (aTokenBalance == 0) return 0;

        uint256 aTokenSupply = IERC20(aToken).totalSupply();
        if (aTokenSupply == 0) return aTokenBalance;

        uint256 poolTotal = uint256(IPool(source).getVirtualUnderlyingBalance(asset));
        if (poolTotal == 0) return aTokenBalance;

        uint256 proRata = (aTokenBalance * poolTotal) / aTokenSupply;
        return proRata > aTokenBalance ? proRata : aTokenBalance;
    }
}
