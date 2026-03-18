// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IYieldSourceAdapter {
    function asset() external view returns (address);
    function deposit(uint256 amount) external returns (uint256);
    function withdraw(uint256 amount, address to) external returns (uint256);
    function totalAssets() external view returns (uint256);
}

