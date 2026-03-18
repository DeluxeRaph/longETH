// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IYieldSourceAdapter} from "./interfaces/IYieldSourceAdapter.sol";

/// @notice Morpho vault adapter used by YieldHub for a single underlying asset.
contract MorphoVaultV2Adapter is IYieldSourceAdapter {
    using SafeERC20 for IERC20;

    error OnlyHub();
    error WrongAsset();

    address public immutable hub;
    address public immutable override asset;
    IERC4626 public immutable vault;

    constructor(address hub_, address asset_, address vault_) {
        hub = hub_;
        asset = asset_;
        vault = IERC4626(vault_);

        if (vault.asset() != asset_) revert WrongAsset();
    }

    modifier onlyHub() {
        if (msg.sender != hub) revert OnlyHub();
        _;
    }

    function deposit(uint256 amount) external override onlyHub returns (uint256) {
        if (amount == 0) return 0;
        IERC20(asset).safeTransferFrom(msg.sender, address(this), amount);
        IERC20(asset).forceApprove(address(vault), amount);
        vault.deposit(amount, address(this));
        return amount;
    }

    function withdraw(uint256 amount, address to) external override onlyHub returns (uint256) {
        if (amount == 0) return 0;
        uint256 withdrawn = vault.withdraw(amount, address(this), address(this));
        IERC20(asset).safeTransfer(to, withdrawn);
        return withdrawn;
    }

    function totalAssets() external view override returns (uint256) {
        uint256 idle = IERC20(asset).balanceOf(address(this));
        uint256 shares = IERC20(address(vault)).balanceOf(address(this));
        if (shares == 0) return idle;
        return idle + vault.convertToAssets(shares);
    }
}

