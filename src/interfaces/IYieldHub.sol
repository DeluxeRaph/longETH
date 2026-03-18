// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IYieldHub {
    function deposit(address asset, uint256 amount) external returns (uint256 credited);
    function withdraw(address asset, uint256 amount, address to) external returns (uint256 debited);
    function totalManagedAssets(address asset) external view returns (uint256);
    function activeSource(address asset) external view returns (bytes32 sourceId, address adapter);
    function previewMigrate(address asset, bytes32 fromId, bytes32 toId, uint256 amount)
        external
        view
        returns (uint256 expectedOut);
    function isAssetPaused(address asset) external view returns (bool);
    function assetController(address asset) external view returns (address);
}

