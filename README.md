# NEREO

**Stablecoin staking on Elysium.** Swap USDC 1:1 into nUSD, the NEREO dollar, and stake it at a fixed rate for 7 or 30 days.

[Website](https://nereofi.com) · [App](https://nereofi.com/app) · [Docs](https://nereofi.com/docs) · [X @nereofi](https://x.com/nereofi)

This repository holds the NEREO smart contracts, their tests and deploy scripts.

---

## How it works

1. **Mint nUSD.** Send USDC to the nUSD minter and get the same dollar amount of nUSD. The USDC stays in the minter as the reserve.
2. **Stake.** Lock nUSD for 7 days (3.70% APY) or 30 days (5.50% APY). The full interest for your term is set aside from a treasury-funded reward reserve the moment you stake.
3. **Withdraw.** When the term ends, principal and interest come back together.
4. **Redeem.** Swap nUSD back to USDC 1:1 whenever redeeming is not paused.

## Contracts (Elysium, chain 99901)

| Contract | Address | Role |
|---|---|---|
| nUSD | `0xb3F9C2Ee8387Aee6046a32F8d46770135bb85B13` | The NEREO dollar (ERC-20, 18 decimals) |
| NUSDMinter | `0xBA1EF12A530B674E42bA09df99524Ee66bD916F5` | USDC ↔ nUSD 1:1, holds the USDC reserve |
| NereoTermStake | `0x5e23f6D488fa7703D0eC7eA4304a5Ff669E3D541` | Fixed-rate staking, 7 and 30 days |
| USDC (Elysium) | `0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65` | Collateral behind nUSD |
| NereoVault Core (snUSD) | `0xCA31F3D2C775d092bB236A0E36EdB25Bf3791F65` | Retired, withdraw only |
| NereoVault Boost (bnUSD) | `0x9C7BA64b4fFF03162dbA0dEba3a79a285d155F67` | Retired, withdraw only |

Owner: `0x323f50fa12ef80C44Da74854BB3e53617d664620`. Ownership is planned to move to a multisig.

## Key guarantees

- **Fully backed.** nUSD is minted only against USDC; the minter's USDC reserve always covers nUSD supply. Fees are capped at 1%.
- **Interest is pre-funded.** A stake is refused unless the reward reserve can cover its full interest, so the staking contract can never promise more than it holds.
- **Matured withdrawals can't be blocked.** The owner can pause *new* stakes but not withdrawals of matured positions.
- **No custody of user funds by the owner.** The owner can't move users' nUSD, staked principal, promised interest or the USDC reserve.

## Security

- Built on OpenZeppelin Contracts v5.1, Solidity 0.8.24.
- Unit, fuzz and invariant tests on every change (tens of thousands of random calls per run), plus Slither static analysis.
- Internal security review completed. **Not independently audited yet**; the nUSD supply is capped at 10,000 until it is.

Found a vulnerability? Please report it privately; see [SECURITY.md](SECURITY.md).

## Development

Requires [Foundry](https://book.getfoundry.sh/).

```bash
cd contracts
forge install foundry-rs/forge-std OpenZeppelin/openzeppelin-contracts@v5.1.0 --no-git
forge build
forge test -vv
```

See [contracts/README.md](contracts/README.md) for details on each contract.

## Disclaimer

DeFi carries smart-contract, stablecoin and market risk. Nothing here is financial advice. Only use funds you can afford to lose.

## License

[MIT](LICENSE)
