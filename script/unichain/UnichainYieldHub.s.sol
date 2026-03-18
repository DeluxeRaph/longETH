// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {YieldHub} from "../../src/YieldHub.sol";
import {MorphoVaultV2Adapter} from "../../src/MorphoVaultV2Adapter.sol";
import {LongETH} from "../../src/LongETH.sol";
import {ETHEngine} from "../../src/ETHEngine.sol";

// forge script script/unichain/UnichainYieldHub.s.sol:UnichainYieldHubScript --rpc-url "$RPC_URL" --broadcast --optimize --optimizer-runs 0 --verify -vvvv

/// @notice Unichain wiring script for YieldHub + Morpho adapters.
contract UnichainYieldHubScript is Script {
    address internal constant SWAP_ROUTER_02 = 0x73855d06DE49d0fe4A9c42636Ba96c62da12FF9C;
    address internal constant USDC_VAULT = 0x38f4f3B6533de0023b9DCd04b02F93d36ad1F9f9;
    address internal constant USDT0_VAULT = 0x89849B6e57e1c61e447257242bDa97c70FA99b6b;
    address internal constant WETH_VAULT = 0xfA355999c12C63c465c591daf9C462e14ACf470b;
    uint24 internal constant STABLE_WETH_FEE_TIER = 500;

    function run() external {
        address owner = vm.envAddress("OWNER");
        address payable longEthAddr = payable(vm.envAddress("LONGETH"));
        address payable ethEngineAddr = payable(vm.envAddress("ETH_ENGINE"));
        address usdc = vm.envAddress("USDC");
        address usdt0 = vm.envAddress("USDT0");
        address weth = vm.envAddress("WETH");

        vm.startBroadcast(vm.envUint("DEV_PRIVATE_KEY"));

        YieldHub hub = new YieldHub(owner, 1 days);

        MorphoVaultV2Adapter usdcAdapter = new MorphoVaultV2Adapter(address(hub), usdc, USDC_VAULT);
        MorphoVaultV2Adapter usdtAdapter = new MorphoVaultV2Adapter(address(hub), usdt0, USDT0_VAULT);
        MorphoVaultV2Adapter wethAdapter = new MorphoVaultV2Adapter(address(hub), weth, WETH_VAULT);

        bytes32 src = keccak256("MORPHO_PRIMARY");
        hub.setAssetController(usdc, longEthAddr);
        hub.setAssetController(usdt0, longEthAddr);
        hub.setAssetController(weth, ethEngineAddr);

        hub.addSource(usdc, src, address(usdcAdapter), type(uint256).max);
        hub.addSource(usdt0, src, address(usdtAdapter), type(uint256).max);
        hub.addSource(weth, src, address(wethAdapter), type(uint256).max);
        hub.setMigrationToleranceBps(usdc, 10);
        hub.setMigrationToleranceBps(usdt0, 10);
        hub.setMigrationToleranceBps(weth, 10);

        uint64 eta = uint64(block.timestamp + 1 days);
        hub.queueActivation(usdc, src, eta);
        hub.queueActivation(usdt0, src, eta);
        hub.queueActivation(weth, src, eta);

        LongETH(longEthAddr).setYieldHub(address(hub));
        ETHEngine engine = ETHEngine(ethEngineAddr);
        engine.setYieldHub(address(hub), weth);
        engine.setSwapRouter(SWAP_ROUTER_02);
        engine.setSwapFeeTier(usdc, STABLE_WETH_FEE_TIER);
        engine.setSwapFeeTier(usdt0, STABLE_WETH_FEE_TIER);

        vm.stopBroadcast();

        console.log("YieldHub deployed:", address(hub));
        console.log("USDC adapter:", address(usdcAdapter));
        console.log("USDT0 adapter:", address(usdtAdapter));
        console.log("WETH adapter:", address(wethAdapter));
        console.log("SwapRouter02:", SWAP_ROUTER_02);
        console.log("Stable/WETH fee tier:", STABLE_WETH_FEE_TIER);
        console.log("Activation ETA:", eta);
    }
}
