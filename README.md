# Swarmvent (SWARMVENT)

Swarmvent is a fixed-supply ERC-20 for Ethereum mainnet (chain ID 1). Its constructor mints the entire supply to the address creating the contract and emits one `Transfer` from the zero address.

| Deployment parameter | Value |
| --- | --- |
| Contract | `src/Swarmvent.sol:Swarmvent` |
| Constructor arguments | None |
| ETH sent at creation | 0 |
| Name and symbol | `Swarmvent` and `SWARMVENT` |
| Decimals | 18 |
| Supply | 1,000,000,000 SWARMVENT |
| Supply in base units | `1000000000000000000000000000` |

## Launch responsibilities

The IMD launch process prepares the manifest, verifies the build and deploys through `ProjectFactory.launchCustom`. The factory is the constructor's `msg.sender`. A direct deployment from a wallet would give that wallet the whole supply.

The factory handles distribution after creation. The token treats every address equally and transfers the exact amount requested.

| Allocation | SWARMVENT | Destination |
| --- | ---: | --- |
| Swarm (10%) | 100,000,000 | Launch MerkleDistributor for claims |
| Liquidity (80%) | 800,000,000 | Uniswap v4 pool paired with IMD |
| Remainder (10%) | 100,000,000 | `0xb978a2ebea607db5544e7243d629eabc08a860e2` |

The launch service derives the opening price from the 5,126 IMD market cap. The pool uses a 1.25% fee and tick spacing of 60. The token charges no transfer fee. These allocations and pool settings belong to the launch process and are independent of the token bytecode.

## After launch

The launch operator should verify the deployed code, constructor mint and distribution against the launch record. There are no initialization calls, owner settings or maintenance tasks. No account can mint again, burn, freeze balances, pause transfers or upgrade the token.

Holders manage transfers and spending approvals. A finite allowance decreases on `transferFrom`. An allowance of `type(uint256).max` persists until replaced or revoked. Approve only the required amount and use `approve(spender, 0)` to revoke. The contract has no recovery function for tokens sent to its own address.

## Build and test

Use Foundry with Solidity 0.8.26 installed. The build targets Cancun, enables the optimizer with 200 runs and sets `bytecode_hash = "none"`. The five required Solidity files from `@openzeppelin/contracts` 5.4.0 and their [MIT license](lib/openzeppelin-contracts/LICENSE) are vendored under `lib/openzeppelin-contracts/`. No package install, network connection or wallet is needed.

```sh
forge build
FOUNDRY_FUZZ_SEED=0xe80b499fed68dfdb4001a8d51bfc2841926c8eaaae12b5c64cef75cba952b861 forge test
forge fmt --check
```

The local suite checks metadata, issuance via CREATE2, allocation and claim transfers, supply conservation, allowances and failure rollback. It models the token movements with local accounts. The launch verifier exercises the actual pool integration separately. Independent review remains a pre-release step.
