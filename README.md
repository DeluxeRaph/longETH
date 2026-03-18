# LongETH LP Vault

Built for the UHI8 Hookathon.

LongETH is a Uniswap v4 hook vault for a USDC/USDT pool.

It accepts stablecoin deposits, mints transferable receipt shares, routes idle assets through `YieldHub` adapters, and captures protocol fees from:
- swaps (stable-only) via Uniswap v4 `afterSwap` return deltas
- realized stable yield on withdrawals/claims

Captured stable fees are routed to `ETHEngine`, which buys ETH in batches, wraps to WETH, and deposits through the configured WETH yield source.

## Protocol goals

- Keep LP capital productive between AMM activity and lending yield.
- Maintain share-based accounting for USDC/USDT deposits and withdrawals.
- Convert part of stablecoin yield into protocol-owned ETH.
- Distribute ETH yield (not ETH principal) to LPs over time.

## How it works

```mermaid
flowchart LR
    User([User]) --> LongETH[LongETH Vault]
    LongETH --> ActiveOrIdle{Active or Idle}
    ActiveOrIdle -->|Active| AMM[Active liquidity funds AMM]
    ActiveOrIdle -->|Idle| YieldHub((YieldHub))

    YieldHub --> Morpho[Morpho Adapter]
    YieldHub --> Aave[Aave Adapter]
    YieldHub --> Restaking[ETH Restaking Adapter]

    AMM -->|Protocol swap fee captured| BuyETH[Stable fees used to buy ETH]
    BuyETH -->|Buy WETH / route ETH side| YieldHub

    YieldHub -->|Stables/ETH yield| User
```

1. LP deposits USDC and USDT and receives receipt shares.
2. Stablecoins are deposited into configured `YieldHub` sources.
3. On swaps, hook liquidity is added/removed just-in-time in the Uniswap v4 pool.
4. On swap, a 0.005% protocol fee is captured only when unspecified output currency is USDC/USDT.
5. On stable-yield realization (withdraw/claim), a 0.005% fee on the yield portion is captured.
6. Captured stable fees are forwarded to `ETHEngine` (`pendingStableYield`) and allocated by dynamic split policy.
7. ETH buy flow is handled by `ETHEngine`, then wrapped to WETH and deposited via `YieldHub`.
8. ETH yield is checkpointed and distributed per share via an accumulator (paid out in WETH).

## Proper usage

### 1) Deployment and initialization

- Deploy `LongETH` with:
  - Uniswap v4 `PoolManager`
  - owner address
  - USDC and USDT token addresses
- Initialize exactly one pool key through `PoolManager.initialize(...)`.  
  The hook stores that pool key and reverts on re-initialize.

### 2) Owner configuration (required before production use)

The owner must set external integrations with:

- `setYieldHub(yieldHub)`
- `setEthEngine(engine)` (optional, for ETH fee/yield routing)

Expected wiring:

- `yieldHub`: hub that manages active sources for USDC/USDT0/WETH routing
- `engine`: deployed `ETHEngine` controller if ETH fee conversion/distribution is enabled

### 3) Liquidity providers

Deposit flow:

1. Call `previewDeposit(amountUSDC, amountUSDT)` to estimate shares.
2. Approve USDC/USDT to the hook.
3. Call `addLiquidity(shares)`.
4. Hook internally uses `previewMint(shares)` and pulls only required token amounts.

Withdraw flow:

1. Call `previewRedeem(shares)` to estimate returned stablecoin amounts.
2. Call `removeLiquidity(shares)`.
3. Hook withdraws from yield sources and transfers net stablecoin amounts after stable-yield fee (fee applies only to yield portion).
4. If ETH yield is accrued, claim is tracked in `ETHEngine` and paid in WETH.

### 4) Share and reward behavior

- Receipt shares are transferable.
- ETH reward debt is updated on mint/transfer/burn paths so transferred shares carry the correct reward state.
- `pendingEthYield(user)` reports claimable ETH yield derived from the global accumulator.

## Share math

- If `totalSupply == 0`: shares/amounts are derived from Uniswap price and the configured tick range.
- Otherwise:
  - deposit shares are proportional to current per-asset vault balances
  - minted shares are constrained by the limiting asset (`min(shares0, shares1)`)
  - rounding favors existing LPs (`previewMint` rounds up costs; `previewRedeem` rounds down outputs)

## Risk and trust assumptions

- Owner can reconfigure the yield hub via `setYieldHub`.  
  In production, owner controls should be secured (multisig + timelock recommended).
- Swap-fee extraction is economically observable and potentially MEV-targeted, but ETH buy execution is bounded by ETHEngine controls.
- Integration risk remains for external protocols (YieldHub adapter config, Morpho/Uniswap dependencies, and controller permissions).

## Development

### Build

```shell
forge build
```

### Test

```shell
forge test
```

### Format

```shell
forge fmt
```

### Deploy

```shell
forge script script/unichain/DeployUnichainCore.s.sol:DeployUnichainCore --rpc-url <unichain_rpc_url> --broadcast
forge script script/unichain/UnichainYieldHub.s.sol:UnichainYieldHubScript --rpc-url <unichain_rpc_url> --broadcast
```

## Documentation

- [Foundry Book](https://book.getfoundry.sh/)
