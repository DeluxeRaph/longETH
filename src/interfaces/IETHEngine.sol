// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IETHEngine {
    function syncPoolState(uint256 totalStableAssets, uint256 totalShares) external;
    function setUserShares(address user, uint256 newShares) external;
    function harvestFees(address asset, uint256 amount) external;
    function claimEthYieldFor(address user, address to) external returns (uint256 claimedAmount);
    function pendingEthYield(address user) external view returns (uint256);
    function ethPrincipal() external view returns (uint256);
    function accEthPerShare() external view returns (uint256);
    function totalAccountedEthYield() external view returns (uint256);
}
