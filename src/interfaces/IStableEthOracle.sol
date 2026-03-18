// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IStableEthOracle {
    function quoteStableToEth(address stable, uint256 stableAmount) external view returns (uint256 ethOut);
}
