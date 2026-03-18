// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IEthBuyExecutor {
    function executeEthBuy(address stableIn, uint256 amountIn, uint256 minEthOut, address recipient)
        external
        returns (uint256 ethOut);
}
