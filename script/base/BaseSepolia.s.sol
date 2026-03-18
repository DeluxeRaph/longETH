// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {LongETH} from "../../src/LongETH.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {HookMiner} from "v4-periphery/src/utils/HookMiner.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";

contract BaseSepoliaDeployment is Script {
    LongETH public longEth;

    // Addresses
    address internal constant POOL_MANAGER = 0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408; // Base Sepolia PoolManager
    address internal constant AAVE_V3_POOL = 0x8bAB6d1b75f19e9eD9fCe8b9BD338844fF79aE27;
    address internal constant MANAGER = 0x0CD090fb4bb72Fa55189e540Fa815a0612FDf09b;
    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    IERC20 internal constant USDT = IERC20(0x0a215D8ba66387DCA84B284D18c3B4ec3de6E54a);
    IERC20 internal constant USDC = IERC20(0xba50Cd2A20f6DA35D788639E581bca8d0B5d4D5f);

    /// @dev Uniswap v4 pool fee (hundredths of a bip). 1000 = 0.1%
    uint24 internal constant POOL_FEE = 1000;

    // This was the sqrt price of Mainnet USDT/USDC pool at the time of deployment
    uint160 internal constant SQRT_PRICE_1_1 = 79267718175635248400898042726;

    // forge script script/BaseSepolia.s.sol:BaseSepoliaDeployment --rpc-url "https://base-sepolia.g.alchemy.com/v2/Qhkyzs-TjGLfjAGvdkr0K" --broadcast --optimize --optimizer-runs 0 --verify -vvvv

    function run() public {
        // Mine a salt that will produce a hook address with the correct flags
        bytes memory constructorArgs = abi.encode(IPoolManager(POOL_MANAGER), MANAGER, address(USDC), address(USDT));

        uint160 flags = uint160(
            Hooks.BEFORE_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG | Hooks.AFTER_SWAP_FLAG
                | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        );
        (address hookAddress, bytes32 salt) =
            HookMiner.find(CREATE2_DEPLOYER, flags, type(LongETH).creationCode, constructorArgs);

        console.log("====================");
        console.log("Deployment Configuration");
        console.log("====================");
        console.log("Expected Hook Address:", hookAddress);
        console.log("Salt:", uint256(salt));
        console.log("====================");

        vm.startBroadcast(vm.envUint("DEV_PRIVATE_KEY"));

        // Deploy the hook
        console.log("Deploying LongETH hook...");
        longEth = new LongETH{salt: salt}(IPoolManager(POOL_MANAGER), MANAGER, address(USDC), address(USDT));

        // Verify the deployed address matches the expected address
        require(address(longEth) == hookAddress, "Hook address mismatch!");
        console.log("Hook deployed at:", address(longEth));
        console.log("Address matches expected:", address(longEth) == hookAddress);

        // Ensure currencies are sorted (currency0 < currency1)
        Currency currency0 = Currency.wrap(address(USDT)) < Currency.wrap(address(USDC))
            ? Currency.wrap(address(USDT))
            : Currency.wrap(address(USDC));
        Currency currency1 = Currency.wrap(address(USDT)) < Currency.wrap(address(USDC))
            ? Currency.wrap(address(USDC))
            : Currency.wrap(address(USDT));

        PoolKey memory key = PoolKey({
            currency0: currency0,
            currency1: currency1,
            fee: POOL_FEE,
            tickSpacing: 60,
            hooks: IHooks(address(longEth))
        });

        // Initialize the pool
        console.log("Initializing pool...");
        IPoolManager(POOL_MANAGER).initialize(key, SQRT_PRICE_1_1);
        console.log("Pool initialized successfully");

        // Set vaults
        console.log("Setting vaults...");
        longEth.setYieldHub(AAVE_V3_POOL);
        console.log("Vaults set successfully");

        // Optional ETH engine wiring (v2 path). If not provided, hook runs with stable-only flow.
        address ethEngine = vm.envOr("ETH_ENGINE", address(0));
        if (ethEngine != address(0)) {
            console.log("Setting ETH engine...");
            longEth.setEthEngine(ethEngine);
            console.log("ETH engine set:", ethEngine);
        }

        console.log("====================");
        console.log("Deployment Complete");
        console.log("====================");
        console.log("LongETH Hook:", address(longEth));
        console.log("Pool Key - Currency0:", Currency.unwrap(key.currency0));
        console.log("Pool Key - Currency1:", Currency.unwrap(key.currency1));
        console.log("Pool Key - Fee:", key.fee);
        console.log("Pool Key - Tick Spacing:", key.tickSpacing);
        console.log("====================");

        // _saveDeployment();

        vm.stopBroadcast();
    }
}
