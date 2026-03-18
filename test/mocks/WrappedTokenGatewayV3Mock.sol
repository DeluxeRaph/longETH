// SPDX-License-Identifier: MIT

pragma solidity ^0.8.10;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {WETH} from "solmate/src/tokens/WETH.sol";
import {IPool} from "aave-v3-origin/src/contracts/interfaces/IPool.sol";

/// @dev Minimal interface matching Aave WrappedTokenGatewayV3 for deposit/withdraw ETH
interface IWrappedTokenGatewayV3 {
    function depositETH(address, address onBehalfOf, uint16 referralCode) external payable;
    function withdrawETH(address, uint256 amount, address to) external;
    function getAToken() external view returns (address);
}

contract WrappedTokenGatewayV3Mock is IWrappedTokenGatewayV3 {
    WETH public immutable WETH_TOKEN;
    IPool public immutable POOL;
    IERC20 public immutable aToken;

    error TransferFailed();

    constructor(address _weth, IPool pool, address _aToken) {
        WETH_TOKEN = WETH(payable(_weth));
        POOL = pool;
        aToken = IERC20(_aToken);
    }

    /**
     * @dev Deposits WETH into the reserve using native ETH. Wraps ETH then supplies WETH to the pool.
     */
    function depositETH(address, address onBehalfOf, uint16 referralCode) external payable override {
        WETH_TOKEN.deposit{value: msg.value}();
        IERC20(address(WETH_TOKEN)).approve(address(POOL), msg.value);
        POOL.supply(address(WETH_TOKEN), msg.value, onBehalfOf, referralCode);
    }

    /**
     * @dev Withdraws `amount` of aTokens from msg.sender, withdraws underlying from pool, unwraps, sends ETH to `to`.
     *      Amount is in aToken terms (matches real Aave gateway). Converts to underlying when calling pool.
     */
    function withdrawETH(address, uint256 amount, address to) external override {
        if (amount == 0) return;
        uint256 poolTotal = uint256(POOL.getVirtualUnderlyingBalance(address(WETH_TOKEN)));
        uint256 aTokenSupply = aToken.totalSupply();
        if (aTokenSupply == 0 || poolTotal == 0) return;
        uint256 underlyingAmount = (amount * poolTotal) / aTokenSupply;
        aToken.transferFrom(msg.sender, address(this), amount);
        POOL.withdraw(address(WETH_TOKEN), underlyingAmount, address(this));
        WETH_TOKEN.withdraw(underlyingAmount);
        _safeTransferETH(to, underlyingAmount);
    }

    function getAToken() external view override returns (address) {
        return address(aToken);
    }

    function _safeTransferETH(address to, uint256 amount) internal {
        (bool ok,) = payable(to).call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    receive() external payable {}
}
