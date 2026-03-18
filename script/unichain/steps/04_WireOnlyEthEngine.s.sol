// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LongETH} from "../../../src/LongETH.sol";
import {ETHEngine} from "../../../src/ETHEngine.sol";

/**
 * @notice Wires an already-deployed ETHEngine into an existing Unichain LongETH deployment.
 *
 * Usage:
 * forge script script/unichain/steps/04_WireOnlyEthEngine.s.sol:WireOnlyEthEngine --rpc-url $RPC_URL --broadcast -vvvv
 *
 * Required env vars:
 * - MANAGER
 * - LONGETH
 * - ETH_ENGINE
 * - DEV_PRIVATE_KEY
 *
 * Notes:
 * - This script assumes the broadcaster currently owns the ETHEngine.
 * - If `MANAGER != broadcaster`, ownership is transferred to `MANAGER` after wiring succeeds.
 */

/**
cast send <LONGETH> \
  "setEthEngine(address)" <ETH_ENGINE> \
  --private-key YOUR_PRIVATE_KEY \
  --rpc-url "$RPC_URL"

 **/
contract WireOnlyEthEngine is Script {
    function run() external {
        address manager = vm.envAddress("MANAGER");
        address payable longEthAddr = payable(vm.envAddress("LONGETH"));
        address payable ethEngineAddr = payable(vm.envAddress("ETH_ENGINE"));
        uint256 deployerPrivateKey = vm.envUint("DEV_PRIVATE_KEY");
        address broadcaster = vm.addr(deployerPrivateKey);

        vm.startBroadcast(deployerPrivateKey);

        LongETH hook = LongETH(longEthAddr);
        ETHEngine engine = ETHEngine(ethEngineAddr);

        engine.setController(address(hook));
        hook.setEthEngine(address(engine));

        if (manager != broadcaster) {
            engine.transferOwnership(manager);
        }

        vm.stopBroadcast();

        console.log("LongETH:", address(hook));
        console.log("ETHEngine:", address(engine));
        console.log("Controller set to:", address(hook));
        console.log("Final owner:", manager == broadcaster ? broadcaster : manager);
    }
}
