# Security Policy

## Reporting a vulnerability

Please **do not** open a public issue for security problems.

Report privately through GitHub: open the **Security** tab of this repository and click **Report a vulnerability**. You can also send a direct message to [@nereofi on X](https://x.com/nereofi) asking for a private channel. Never post details publicly.

Please include:

- the contract and function affected,
- a description of the issue and its impact,
- steps or a proof of concept to reproduce it.

We aim to acknowledge reports within 72 hours and will keep you updated until the issue is resolved.

## Scope

| Contract | Address (Elysium, chain 99901) |
|---|---|
| nUSD | `0xb3F9C2Ee8387Aee6046a32F8d46770135bb85B13` |
| NUSDMinter | `0xBA1EF12A530B674E42bA09df99524Ee66bD916F5` |
| NereoTermStake | `0x5e23f6D488fa7703D0eC7eA4304a5Ff669E3D541` |
| NereoVault (Core, retired) | `0xCA31F3D2C775d092bB236A0E36EdB25Bf3791F65` |
| NereoVault (Boost, retired) | `0x9C7BA64b4fFF03162dbA0dEba3a79a285d155F67` |

Out of scope: the website, third-party tokens and networks, and issues that need the owner key to be compromised.

## Known issues

These are documented and accepted; please don't report them as new:

- The owner can pause minting and redeeming on NUSDMinter, and choose the minter on nUSD (single-owner key until a multisig is in place).
- NereoTermStake `stake()` has no minimum-rate argument; rates are only changed while new stakes are paused.
- NereoVault: rewards that vest while the vault has no depositors are lost. Both vaults are retired.
- No early exit from staking positions, by design.
