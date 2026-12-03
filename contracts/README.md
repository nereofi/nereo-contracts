# NEREO contracts

Solidity 0.8.24 · OpenZeppelin Contracts v5.1 · Foundry

## `NUSD.sol` — the NEREO dollar

ERC-20 with EIP-2612 permit, 18 decimals, two-step ownership.

- Only the address set as `minter` can `mint` or `burnFrom`.
- The owner chooses the minter (`setMinter`). The owner can't mint, burn or move anyone's tokens.

## `NUSDMinter.sol` — USDC ↔ nUSD peg module

- `mint(usdcIn, receiver, minNusdOut)`: pulls USDC, mints nUSD 1:1 minus `mintFeeBps`.
- `redeem(nusdIn, receiver, minUsdcOut)`: burns nUSD, pays USDC 1:1 minus `redeemFeeBps`.
- `previewMint` / `previewRedeem`: exact outputs and fees.
- `reserves()`: USDC held; always covers nUSD supply.
- Owner: `setFees` (each ≤ 100 bps), `setMintCap`, `setFeeRecipient`, `pause`/`unpause` (minting), `setRedeemPaused`, `rescue` (any token except USDC and nUSD).
- `withdrawFees()`: sends accrued USDC fees, and only fees, to the fee recipient.

## `NereoTermStake.sol` — fixed-rate, fixed-term staking

- Terms at deployment: **7 days @ 3.70%** and **30 days @ 5.50%** APY.
- `stake(termId, amount)`: interest = amount × APY × duration ÷ 365 days, moved from the free `rewardReserve` to `totalCommitted` at once. Refused if the reserve can't cover it.
- `withdraw(id)`: after `end`, pays principal + interest to the position owner. Interest stops at maturity. Can't be paused.
- `fund(amount)`: anyone can top up the reserve. `skim()` adds nUSD sent directly to the reserve.
- Views: `terms`, `positions`, `positionsOf`, `quote`, `capacity`.
- Owner: `withdrawReserve` (unallocated part only), `addTerm`, `setTerm` (new stakes only, APY ≤ 50%, term ≤ 365 days), `setStakingPaused`, `rescue` (not nUSD). `renounceOwnership` is disabled.

## `NereoVault.sol` — retired

ERC-4626 vault with linearly vesting rewards and an optional lock. Two instances (Core snUSD, Boost bnUSD) are deployed but retired: new deposits are paused and withdrawals stay open. Known issue: rewards that vest while the vault has no depositors are credited to virtual shares and can't be withdrawn.

## Tests

```bash
forge install foundry-rs/forge-std OpenZeppelin/openzeppelin-contracts@v5.1.0 --no-git
forge test -vv
forge coverage --report summary --ir-minimum
```

| Suite | What it checks |
|---|---|
| `NUSDMinter.t.sol` | Peg, fees, caps, pauses, access control, fuzzed backing |
| `NUSDInvariant.t.sol` | nUSD is always fully backed, fees always covered, no value leaks |
| `NereoTermStake.t.sol` | Interest maths, maturity, reserve limits, rate changes, access control |
| `NereoTermStakeInvariant.t.sol` | Promises always backed; matured positions always withdrawable; totals match positions |
| `NereoVault.t.sol` | Vesting, sniping resistance, locks, inflation attack |
| `NereoVaultInvariant.t.sol` | Solvency, share price never falls, unlocked holders can always exit |

Invariant runs: 256 runs × 60 calls. Static analysis: Slither 0.10.4.

## Deploy scripts

`script/` holds the Foundry scripts used to deploy each contract. Owners are passed in at deploy time, so the deploying key holds no power afterwards.
