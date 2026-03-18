// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ISwapRouter02} from "../../src/interfaces/ISwapRouter02.sol";

contract SwapRouterMock is ISwapRouter02 {
    using SafeERC20 for IERC20;

    uint256 public amountOut;
    bool public payNative;

    function setAmountOut(uint256 amountOut_) external {
        amountOut = amountOut_;
    }

    function setPayNative(bool payNative_) external {
        payNative = payNative_;
    }

    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256 output) {
        IERC20(params.tokenIn).safeTransferFrom(msg.sender, address(this), params.amountIn);
        if (amountOut < params.amountOutMinimum) revert("too little received");

        output = amountOut;
        if (payNative) {
            (bool ok,) = payable(params.recipient).call{value: output}("");
            require(ok, "native transfer failed");
        } else {
            IERC20(params.tokenOut).safeTransfer(params.recipient, output);
        }
    }

    receive() external payable {}
}
