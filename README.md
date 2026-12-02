# Milestone Escrow

An Ethereum smart contract for holding ETH against an ordered list of project milestones. The client funds the escrow once, and the contractor submits work one milestone at a time. Payments and refunds become withdrawable credits; approval and cancellation do not send ETH to external accounts.

> **Security status:** This project has not been audited. Do not use it to hold real funds without an independent security review.

## How it works

At deployment, the escrow permanently records the client, contractor, dispute resolver, review period, and milestone amounts. Milestone amounts are denominated in wei, must be greater than zero, and are limited to 32 milestones.

For each milestone, the flow is:

1. The client deposits the exact sum of all milestone amounts by calling `fund()`.
2. The contractor submits the next milestone with a `bytes32` work reference.
3. The client can approve the submission immediately, or dispute it before its review deadline.
4. If the deadline passes without a dispute, anyone can call `finalizeWork()` to release the full milestone amount.
5. The resolver decides a disputed milestone by assigning the contractor an award from zero to the full milestone amount. The remainder is credited to the client.
6. The contractor and client each call `withdraw()` to claim their own accumulated credits.

The client may call `cancelRemaining()` to refund all unreleased milestones that are still pending. Cancellation is unavailable while work is submitted or disputed.

`workHash` is only an off-chain reference. The contract does not inspect or verify submitted work.

## Roles and trust assumptions

- **Client:** Funds the escrow, approves or disputes work, and may cancel pending milestones.
- **Contractor:** Submits milestone work and withdraws earned credits.
- **Resolver:** Has final authority over the split for disputed milestones. The resolver address is fixed at deployment. If it becomes unavailable, disputed funds remain locked; there is no replacement or timeout mechanism.
- **Anyone:** May finalize undisputed submitted work after its review deadline.

The client must dispute before `submittedAt + reviewPeriod`. At the deadline itself, dispute is no longer available and permissionless finalization is allowed.

Withdrawals pay the caller's own address. If a recipient contract rejects ETH, its withdrawal fails and its credit remains available to retry after it can accept ETH. Credits cannot be redirected to a different address by this contract.

## Repository

- `src/MilestoneEscrow.sol` — escrow contract.
- `script/DeployMilestoneEscrow.s.sol` — Foundry deployment script.
- `test/MilestoneEscrow.t.sol` — lifecycle, access control, deadlines, payout, and receiver tests.
- `test/EscrowInvariant.t.sol` — handler-based invariant tests.
- `Makefile` — common Foundry commands.

## Requirements and configuration

Install [Foundry](https://book.getfoundry.sh/). For deployment, you also need an RPC endpoint and an account with enough native currency to pay gas.

Copy the sample configuration and fill in the values:

```sh
cp .env.example .env
```

Required settings:

| Variable | Meaning |
| --- | --- |
| `CLIENT_ADDRESS` | Address that funds and manages the escrow. |
| `CONTRACTOR_ADDRESS` | Address authorized to submit work and receive contractor credits. |
| `RESOLVER_ADDRESS` | Address authorized to settle disputes. Choose one that can remain available for the life of the escrow. |
| `REVIEW_PERIOD` | Review window in seconds; `604800` is seven days. |
| `MILESTONE_AMOUNTS` | Comma-separated positive decimal amounts in wei, from 1 to 32 entries. |
| `PRIVATE_KEY` | Private key used to deploy. Keep it secret and out of version control. |
| `RPC_URL` | Target chain's RPC endpoint. |

Example values (replace the addresses and RPC URL before use):

```dotenv
CLIENT_ADDRESS=0x...
CONTRACTOR_ADDRESS=0x...
RESOLVER_ADDRESS=0x...
REVIEW_PERIOD=604800
MILESTONE_AMOUNTS=1000000000000000000,250000000000000000
PRIVATE_KEY=
RPC_URL=http://127.0.0.1:8545
```

`.env` is excluded by `.gitignore`; never put a real private key in `.env.example` or commit it.

## Build and tests

```sh
make install
make build
make test
```

Or run the core checks directly:

```sh
forge build
forge test
forge fmt --check
```

## Deploy locally

In one terminal, start a local chain:

```sh
anvil
```

In another terminal, configure `.env` with a local funded test account and deploy:

```sh
set -a; source .env; set +a
make deploy-local
```

To simulate the deployment without broadcasting:

```sh
make deploy-dry-run
```

## Deploy to a network

Set `RPC_URL` and `PRIVATE_KEY` for the intended network, then load `.env` and run:

```sh
set -a; source .env; set +a
forge script script/DeployMilestoneEscrow.s.sol:DeployMilestoneEscrow \
  --rpc-url "$RPC_URL" \
  --private-key "$PRIVATE_KEY" \
  --broadcast
```

Review the chain, addresses, review period, and milestone amounts before broadcasting. Never commit `.env` or share deployment keys.

## Use a deployed escrow

Set these shell variables to the deployed contract, RPC endpoint, and relevant account keys:

```sh
export ESCROW_ADDRESS=0x...
export RPC_URL=http://127.0.0.1:8545
```

The client funds the exact sum of milestone amounts:

```sh
cast send "$ESCROW_ADDRESS" "fund()" --value "$TOTAL_AMOUNT" \
  --rpc-url "$RPC_URL" --private-key "$CLIENT_PRIVATE_KEY"
```

The contractor submits work for the next milestone:

```sh
cast send "$ESCROW_ADDRESS" "submitWork(uint256,bytes32)" 0 "$WORK_HASH" \
  --rpc-url "$RPC_URL" --private-key "$CONTRACTOR_PRIVATE_KEY"
```

The client can approve or dispute that submission during the review window:

```sh
cast send "$ESCROW_ADDRESS" "approveWork(uint256)" 0 \
  --rpc-url "$RPC_URL" --private-key "$CLIENT_PRIVATE_KEY"

cast send "$ESCROW_ADDRESS" "disputeWork(uint256)" 0 \
  --rpc-url "$RPC_URL" --private-key "$CLIENT_PRIVATE_KEY"
```

After the review deadline, anyone can finalize a milestone that was not disputed:

```sh
cast send "$ESCROW_ADDRESS" "finalizeWork(uint256)" 0 \
  --rpc-url "$RPC_URL" --private-key "$CALLER_PRIVATE_KEY"
```

The resolver settles a dispute with the contractor's award in wei, no greater than the milestone amount:

```sh
cast send "$ESCROW_ADDRESS" "settleDispute(uint256,uint128)" 0 "$CONTRACTOR_AWARD" \
  --rpc-url "$RPC_URL" --private-key "$RESOLVER_PRIVATE_KEY"
```

The client may refund remaining pending milestones when no work is awaiting review:

```sh
cast send "$ESCROW_ADDRESS" "cancelRemaining()" \
  --rpc-url "$RPC_URL" --private-key "$CLIENT_PRIVATE_KEY"
```

Both parties withdraw their own available credits by calling `withdraw()` from their credited address:

```sh
cast send "$ESCROW_ADDRESS" "withdraw()" \
  --rpc-url "$RPC_URL" --private-key "$CLIENT_PRIVATE_KEY"

cast send "$ESCROW_ADDRESS" "withdraw()" \
  --rpc-url "$RPC_URL" --private-key "$CONTRACTOR_PRIVATE_KEY"
```
