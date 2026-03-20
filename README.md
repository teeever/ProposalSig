# ProposalSig

ProposalSig is a Clarity smart contract deployed on the Stacks blockchain that tracks and rates governance-proposal authors across three quality dimensions: drafting quality, community reception, and execution success. Scores are accumulated per author as proposals move through a defined lifecycle, producing individual dimension averages and a weighted composite reputation score.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Proposal Lifecycle](#proposal-lifecycle)
- [Scoring Model](#scoring-model)
- [Contract Reference](#contract-reference)
  - [Reviewer Management](#reviewer-management)
  - [Proposal Lifecycle Functions](#proposal-lifecycle-functions)
  - [Rating Functions](#rating-functions)
  - [Read-Only Functions](#read-only-functions)
- [Error Codes](#error-codes)
- [Data Structures](#data-structures)
- [Installation](#installation)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [Security Considerations](#security-considerations)

---

## Overview

ProposalSig builds a persistent, on-chain reputation layer for governance participants. Any principal may submit proposals. An approved set of reviewers evaluates those proposals at each lifecycle stage. The contract enforces access controls, prevents self-rating, and guards rating windows so that each dimension can only be scored when the proposal is in the appropriate state.

All reputation data is stored on-chain and is publicly queryable. Average scores are returned as integers scaled by 100 to preserve two decimal places of precision without requiring floating-point arithmetic.

---

## Features

- Open proposal submission for any Stacks principal
- Six-state proposal lifecycle: Draft, Active, Passed, Rejected, Executed, Failed
- Three independent rating dimensions: drafting quality, community reception, and execution success
- One rating per reviewer per proposal per dimension, enforced on-chain
- Self-rating prevention
- Accumulated per-author reputation with running totals enabling off-chain or read-only average calculation
- Weighted composite reputation score (30% drafting, 40% reception, 30% execution)
- Execution success rate expressed as an integer percentage
- Approve and revoke reviewers without removing historical data
- All scores constrained to the range 1 through 10
- Comment hashes (SHA-256 of off-chain commentary) stored alongside every rating for auditability

---

## Proposal Lifecycle

```
DRAFT (0) --> ACTIVE (1) --> PASSED (2) --> EXECUTED (4)
                         \               \-> FAILED  (5)
                          \-> REJECTED (3)
```

| State | Value | Description |
|---|---|---|
| DRAFT | 0 | Proposal submitted, awaiting activation |
| ACTIVE | 1 | Open for voting |
| PASSED | 2 | Voting closed with affirmative outcome |
| REJECTED | 3 | Voting closed with negative outcome |
| EXECUTED | 4 | Execution attempt recorded as successful |
| FAILED | 5 | Execution attempt recorded as failed |

Transitions are enforced by the contract. No state can be skipped or reversed.

---

## Scoring Model

Scores are integers in the range **1 to 10** inclusive.

### Per-Dimension Averages

Averages are returned scaled by 100. A true average of 7.50 is returned as `u750`. This allows two decimal places of precision using only unsigned integer arithmetic.

```
average = (total_score * 100) / rating_count
```

If no ratings exist for a dimension, the function returns `u0`.

### Composite Score

The composite score is a weighted average of the three dimension averages:

```
composite = (drafting_avg * 30 + reception_avg * 40 + execution_avg * 30) / 100
```

Weights reflect the relative importance of each dimension: community reception carries the most weight at 40%, while drafting quality and execution success each carry 30%. The composite result is also scaled by 100.

### Execution Success Rate

```
success_rate = (proposals_executed * 100) / (proposals_executed + proposals_failed)
```

Returned as an integer percentage in the range 0 to 100.

---

## Contract Reference

### Reviewer Management

Only the contract owner (the principal that deployed the contract) may manage reviewers.

---

#### `add-reviewer`

Registers a new approved reviewer.

| Parameter | Type | Description |
|---|---|---|
| `reviewer` | `principal` | Address to grant reviewer status |

Returns `(ok true)` on success.

Fails with `ERR-NOT-OWNER` if the caller is not the contract owner. Fails with `ERR-ALREADY-EXISTS` if the address is already registered (active or inactive reviewers cannot be re-added; use `remove-reviewer` and re-add if needed).

---

#### `remove-reviewer`

Deactivates an existing reviewer. The reviewer record is retained but its `active` flag is set to `false`. Historical ratings submitted by the reviewer are preserved.

| Parameter | Type | Description |
|---|---|---|
| `reviewer` | `principal` | Address to revoke reviewer status from |

Returns `(ok true)` on success.

Fails with `ERR-NOT-OWNER` if the caller is not the contract owner. Fails with `ERR-NOT-FOUND` if the address has never been registered.

---

### Proposal Lifecycle Functions

---

#### `submit-proposal`

Submits a new governance proposal. Any principal may call this function. The proposal is created in the DRAFT state and assigned a unique incremental ID.

| Parameter | Type | Description |
|---|---|---|
| `title` | `(string-ascii 128)` | Human-readable proposal title, maximum 128 ASCII characters |
| `description-hash` | `(buff 32)` | SHA-256 hash of the full off-chain proposal description |

Returns `(ok uint)` where the `uint` is the newly assigned proposal ID.

An author reputation record is initialized automatically on first submission if one does not already exist.

---

#### `activate-proposal`

Advances a proposal from DRAFT to ACTIVE state, opening it for voting. Callable by the contract owner or any active reviewer.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to activate |

Returns `(ok true)` on success.

Fails with `ERR-NOT-FOUND` if the proposal does not exist. Fails with `ERR-UNAUTHORIZED` if the caller is neither the owner nor an active reviewer. Fails with `ERR-INVALID-STATE` if the proposal is not currently in DRAFT state.

---

#### `cast-vote`

Records a vote on an ACTIVE proposal. Each principal may vote at most once per proposal.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to vote on |
| `support` | `bool` | `true` to vote in favor, `false` to vote against |

Returns `(ok true)` on success.

Fails with `ERR-NOT-FOUND` if the proposal does not exist. Fails with `ERR-INVALID-STATE` if the proposal is not in ACTIVE state. Fails with `ERR-ALREADY-RATED` if the caller has already cast a vote on this proposal.

---

#### `close-voting`

Closes the voting period and records the outcome as either PASSED or REJECTED. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to close |
| `passed` | `bool` | `true` sets state to PASSED, `false` sets state to REJECTED |

Returns `(ok true)` on success.

Fails with `ERR-NOT-OWNER` if the caller is not the contract owner. Fails with `ERR-NOT-FOUND` if the proposal does not exist. Fails with `ERR-INVALID-STATE` if the proposal is not in ACTIVE state.

The `closed-at` block height is recorded, and the author's `proposals-passed` counter is incremented if the outcome is PASSED.

---

#### `record-execution`

Records the result of an execution attempt on a PASSED proposal. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal whose execution result is being recorded |
| `success` | `bool` | `true` sets state to EXECUTED, `false` sets state to FAILED |

Returns `(ok true)` on success.

Fails with `ERR-NOT-OWNER` if the caller is not the contract owner. Fails with `ERR-NOT-FOUND` if the proposal does not exist. Fails with `ERR-INVALID-STATE` if the proposal is not in PASSED state.

The `execution-block` and `closed-at` fields are set to the current block height. The author's `proposals-executed` or `proposals-failed` counter is incremented accordingly.

---

### Rating Functions

All rating functions require the caller to be an active reviewer and prohibit rating one's own proposal. Each reviewer may submit at most one rating per dimension per proposal. Each function accepts a `comment-hash` so that detailed commentary can be stored off-chain (e.g., on IPFS or Gaia) and referenced on-chain by its SHA-256 digest.

---

#### `rate-drafting`

Rates the drafting quality of a proposal. Available while the proposal is in DRAFT or ACTIVE state.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to rate |
| `score` | `uint` | Integer score between 1 and 10 inclusive |
| `comment-hash` | `(buff 32)` | SHA-256 hash of the off-chain review comment |

Returns `(ok true)` on success.

Fails with `ERR-NOT-REVIEWER` if the caller is not an active reviewer. Fails with `ERR-SELF-RATE` if the caller is the proposal author. Fails with `ERR-INVALID-SCORE` if the score is outside the range 1-10. Fails with `ERR-PROPOSAL-CLOSED` if the proposal is not in DRAFT or ACTIVE state. Fails with `ERR-ALREADY-RATED` if the caller has already submitted a drafting rating for this proposal.

---

#### `rate-reception`

Rates the community reception of a proposal based on voting engagement and sentiment. Available once voting has closed (PASSED or REJECTED state).

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to rate |
| `score` | `uint` | Integer score between 1 and 10 inclusive |
| `comment-hash` | `(buff 32)` | SHA-256 hash of the off-chain review comment |

Returns `(ok true)` on success.

Fails with `ERR-NOT-REVIEWER` if the caller is not an active reviewer. Fails with `ERR-SELF-RATE` if the caller is the proposal author. Fails with `ERR-INVALID-SCORE` if the score is outside the range 1-10. Fails with `ERR-INVALID-STATE` if the proposal is not in PASSED or REJECTED state. Fails with `ERR-ALREADY-RATED` if the caller has already submitted a reception rating for this proposal.

---

#### `rate-execution`

Rates the execution success of a proposal after an execution attempt has been recorded. Available once the proposal is in EXECUTED or FAILED state.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal to rate |
| `score` | `uint` | Integer score between 1 and 10 inclusive |
| `comment-hash` | `(buff 32)` | SHA-256 hash of the off-chain review comment |

Returns `(ok true)` on success.

Fails with `ERR-NOT-REVIEWER` if the caller is not an active reviewer. Fails with `ERR-SELF-RATE` if the caller is the proposal author. Fails with `ERR-INVALID-SCORE` if the score is outside the range 1-10. Fails with `ERR-INVALID-STATE` if the proposal is not in EXECUTED or FAILED state. Fails with `ERR-ALREADY-RATED` if the caller has already submitted an execution rating for this proposal.

---

### Read-Only Functions

Read-only functions do not modify state and can be called without a transaction.

---

#### `get-proposal`

Returns the full proposal record for a given ID, or `none` if it does not exist.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal |

Returns `(optional { author, title, description-hash, state, created-at, closed-at, votes-for, votes-against, execution-block })`.

---

#### `get-author-reputation`

Returns the raw reputation record for an author, or `none` if no proposals have been submitted.

| Parameter | Type | Description |
|---|---|---|
| `author` | `principal` | Address of the proposal author |

Returns the full reputation tuple including all counters and score accumulators.

---

#### `get-avg-drafting-score`

Returns the author's average drafting score scaled by 100. Returns `u0` if no drafting ratings have been submitted.

| Parameter | Type | Description |
|---|---|---|
| `author` | `principal` | Address of the proposal author |

---

#### `get-avg-reception-score`

Returns the author's average community reception score scaled by 100. Returns `u0` if no reception ratings have been submitted.

| Parameter | Type | Description |
|---|---|---|
| `author` | `principal` | Address of the proposal author |

---

#### `get-avg-execution-score`

Returns the author's average execution score scaled by 100. Returns `u0` if no execution ratings have been submitted.

| Parameter | Type | Description |
|---|---|---|
| `author` | `principal` | Address of the proposal author |

---

#### `get-execution-success-rate`

Returns the author's execution success rate as an integer percentage (0-100). Returns `u0` if no execution attempts have been recorded.

| Parameter | Type | Description |
|---|---|---|
| `author` | `principal` | Address of the proposal author |

---

#### `get-composite-score`

Returns the weighted composite reputation score scaled by 100. The weighting is 30% drafting, 40% reception, 30% execution. Dimensions with no ratings contribute `u0` to the weighted sum.

| Parameter | Type | Description |
|---|---|---|
| `author` | `principal` | Address of the proposal author |

---

#### `get-drafting-rating`

Returns a specific reviewer's drafting rating for a proposal, or `none` if not yet submitted.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal |
| `reviewer` | `principal` | Address of the reviewer |

---

#### `get-reception-rating`

Returns a specific reviewer's reception rating for a proposal, or `none` if not yet submitted.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal |
| `reviewer` | `principal` | Address of the reviewer |

---

#### `get-execution-rating`

Returns a specific reviewer's execution rating for a proposal, or `none` if not yet submitted.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal |
| `reviewer` | `principal` | Address of the reviewer |

---

#### `get-vote`

Returns the vote cast by a specific principal on a proposal, or `none` if no vote has been cast.

| Parameter | Type | Description |
|---|---|---|
| `proposal-id` | `uint` | ID of the proposal |
| `voter` | `principal` | Address of the voter |

---

#### `is-active-reviewer`

Returns `true` if the given address is a currently active reviewer, `false` otherwise.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | Address to check |

---

#### `get-total-proposals`

Returns the total number of proposals ever submitted (equal to the current nonce value).

No parameters.

---

#### `get-reviewer-count`

Returns the total number of reviewer addresses that have ever been registered (including deactivated reviewers).

No parameters.

---

#### `get-contract-owner`

Returns the principal that deployed the contract.

No parameters.

---

## Error Codes

| Constant | Code | Trigger Condition |
|---|---|---|
| `ERR-NOT-OWNER` | `u100` | Caller is not the contract owner |
| `ERR-NOT-FOUND` | `u101` | Proposal or reviewer record does not exist |
| `ERR-ALREADY-EXISTS` | `u102` | Reviewer is already registered |
| `ERR-UNAUTHORIZED` | `u103` | Caller lacks permission to perform the action |
| `ERR-INVALID-SCORE` | `u104` | Score is outside the range 1-10 |
| `ERR-INVALID-STATE` | `u105` | Proposal is not in the required state for the operation |
| `ERR-ALREADY-RATED` | `u106` | Caller has already submitted this rating or vote |
| `ERR-PROPOSAL-CLOSED` | `u107` | Drafting rating attempted on a proposal that is no longer in DRAFT or ACTIVE state |
| `ERR-NOT-REVIEWER` | `u108` | Caller is not an active reviewer |
| `ERR-SELF-RATE` | `u109` | Reviewer attempted to rate their own proposal |

---

## Data Structures

### proposals map

Key: `{ proposal-id: uint }`

| Field | Type | Description |
|---|---|---|
| `author` | `principal` | Address of the proposal submitter |
| `title` | `(string-ascii 128)` | Proposal title |
| `description-hash` | `(buff 32)` | SHA-256 hash of the off-chain description |
| `state` | `uint` | Current lifecycle state (0-5) |
| `created-at` | `uint` | Block height at submission |
| `closed-at` | `uint` | Block height when the state became terminal (0 while open) |
| `votes-for` | `uint` | Cumulative count of affirmative votes |
| `votes-against` | `uint` | Cumulative count of negative votes |
| `execution-block` | `uint` | Block height when execution was recorded (0 if not yet attempted) |

### author-reputation map

Key: `{ author: principal }`

| Field | Type | Description |
|---|---|---|
| `proposals-submitted` | `uint` | Total proposals submitted |
| `proposals-passed` | `uint` | Total proposals that reached PASSED state |
| `proposals-executed` | `uint` | Total proposals that reached EXECUTED state |
| `proposals-failed` | `uint` | Total proposals that reached FAILED state |
| `total-drafting-score` | `uint` | Running sum of all drafting scores received |
| `drafting-ratings` | `uint` | Count of drafting ratings received |
| `total-reception-score` | `uint` | Running sum of all reception scores received |
| `reception-ratings` | `uint` | Count of reception ratings received |
| `total-execution-score` | `uint` | Running sum of all execution scores received |
| `execution-ratings` | `uint` | Count of execution ratings received |

### Rating maps (drafting-ratings, reception-ratings, execution-ratings)

Key: `{ proposal-id: uint, reviewer: principal }`

| Field | Type | Description |
|---|---|---|
| `score` | `uint` | Rating score (1-10) |
| `comment-hash` | `(buff 32)` | SHA-256 hash of the off-chain review comment |
| `rated-at` | `uint` | Block height when the rating was submitted |

### votes map

Key: `{ proposal-id: uint, voter: principal }`

| Field | Type | Description |
|---|---|---|
| `support` | `bool` | `true` for a vote in favor, `false` for a vote against |
| `cast-at` | `uint` | Block height when the vote was cast |

### reviewers map

Key: `{ reviewer: principal }`

| Field | Type | Description |
|---|---|---|
| `active` | `bool` | Whether the reviewer is currently active |
| `added-at` | `uint` | Block height when the reviewer was last registered or deactivated |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) version 2.0.0 or later
- [Node.js](https://nodejs.org/) 18 or later (required for Clarinet's JavaScript testing layer)
- Git

### Install Clarinet

On macOS using Homebrew:

```bash
brew install clarinet
```

On Linux or Windows (via Cargo):

```bash
cargo install clarinet
```

Verify the installation:

```bash
clarinet --version
```

### Clone the Repository

```bash
git clone <repository-url>
cd proposal-sig
```

### Initialize a Clarinet Project

If starting from scratch, initialize a new Clarinet project and add the contract:

```bash
clarinet new proposal-sig
cd proposal-sig
```

Place the contract source in `contracts/proposal-sig.clar`.

Register the contract in `Clarinet.toml`:

```toml
[contracts.proposal-sig]
path = "contracts/proposal-sig.clar"
clarity_version = 2
epoch = "2.5"
```

### Verify the Contract

```bash
clarinet check
```

A successful check produces no errors and confirms the contract syntax is valid.

---

## Deployment

### Local Development Console

Launch an interactive Clarinet console with the contract pre-loaded:

```bash
clarinet console
```

All public and read-only functions are immediately callable. The deployer address is available as `tx-sender` in the console environment.

### Running Tests

Place test files in the `tests/` directory. Run the full test suite with:

```bash
clarinet test
```

### Testnet Deployment

1. Install the [Stacks CLI](https://docs.hiro.so/stacks-cli) or use [Hiro Platform](https://platform.hiro.so).

2. Configure your testnet account. Export your mnemonic and generate an account:

   ```bash
   stacks make_keychain -t
   ```

3. Fund the testnet account using the [Stacks testnet faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

4. Deploy the contract using Clarinet deployments:

   ```bash
   clarinet deployments generate --testnet
   clarinet deployments apply -p deployments/default.testnet-plan.yaml
   ```

   Alternatively, deploy directly with the Stacks CLI:

   ```bash
   stacks deploy_contract \
     --contract_name proposal-sig \
     --contract_file contracts/proposal-sig.clar \
     --fee 2000 \
     --nonce <nonce> \
     --network testnet \
     --key <private_key>
   ```

5. Confirm deployment by searching for the contract address on the [Stacks Testnet Explorer](https://explorer.hiro.so/?chain=testnet).

### Mainnet Deployment

Repeat the testnet steps using mainnet network flags and a mainnet-funded account. Replace `--testnet` with `--mainnet` in all CLI commands. Ensure sufficient STX balance to cover transaction fees before deploying.

```bash
clarinet deployments generate --mainnet
clarinet deployments apply -p deployments/default.mainnet-plan.yaml
```

---

## Usage Examples

The following examples illustrate a complete end-to-end flow using the Clarinet console.

### Add a Reviewer

```clarity
(contract-call? .proposal-sig add-reviewer 'ST1REVIEWER000000000000000000000ADDR)
```

### Submit a Proposal

```clarity
(contract-call? .proposal-sig submit-proposal
  "Increase block reward distribution to stakers"
  0x9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08)
```

Returns the new proposal ID, for example `(ok u1)`.

### Activate the Proposal

```clarity
(contract-call? .proposal-sig activate-proposal u1)
```

### Cast a Vote

```clarity
(contract-call? .proposal-sig cast-vote u1 true)
```

### Rate Drafting Quality (as a reviewer)

```clarity
(contract-call? .proposal-sig rate-drafting
  u1
  u8
  0xabcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890ab)
```

### Close Voting

```clarity
(contract-call? .proposal-sig close-voting u1 true)
```

### Rate Community Reception (after voting closes)

```clarity
(contract-call? .proposal-sig rate-reception
  u1
  u9
  0x1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef12)
```

### Record Execution

```clarity
(contract-call? .proposal-sig record-execution u1 true)
```

### Rate Execution (after execution is recorded)

```clarity
(contract-call? .proposal-sig rate-execution
  u1
  u7
  0xdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef)
```

### Query Reputation

```clarity
;; Raw reputation record
(contract-call? .proposal-sig get-author-reputation 'ST1AUTHOR0000000000000000000000ADDR)

;; Average scores (divide result by 100 for true decimal value)
(contract-call? .proposal-sig get-avg-drafting-score   'ST1AUTHOR0000000000000000000000ADDR)
(contract-call? .proposal-sig get-avg-reception-score  'ST1AUTHOR0000000000000000000000ADDR)
(contract-call? .proposal-sig get-avg-execution-score  'ST1AUTHOR0000000000000000000000ADDR)

;; Composite weighted score (divide by 100 for decimal value)
(contract-call? .proposal-sig get-composite-score 'ST1AUTHOR0000000000000000000000ADDR)

;; Execution success rate as integer percentage
(contract-call? .proposal-sig get-execution-success-rate 'ST1AUTHOR0000000000000000000000ADDR)
```

---

## Security Considerations

**Contract owner privilege.** The deploying principal is permanently set as the contract owner at deployment time via `tx-sender`. There is no owner transfer mechanism. The owner controls reviewer registration, proposal state transitions (activation, vote closing, execution recording), and all terminal state changes. Choose the deploying account carefully and secure its private key.

**Reviewer trust.** Reviewers are trusted actors. A compromised reviewer key can submit manipulated scores. Implement off-chain governance processes for reviewer selection to maintain the integrity of reputation data.

**Self-rating prevention.** The contract prevents authors from rating their own proposals at the smart contract level, but does not prevent collusion between an author and a reviewer they control. Social governance processes should supplement the on-chain enforcement.

**Score window enforcement.** Rating windows are tied to on-chain proposal state, not to block height timestamps. The contract owner controls all state transitions, which means the owner also indirectly controls when rating windows open and close. A decentralized or time-locked owner mechanism is recommended for production deployments.

**No score modification.** Ratings are write-once. Once a reviewer submits a score for a given dimension on a given proposal, the score cannot be updated or retracted. Ensure reviewers understand this constraint before submitting.

**Integer arithmetic.** All scores use integer division, which truncates fractional parts. The scale-by-100 pattern mitigates precision loss for averages but does not eliminate it entirely. Consumers of read-only score functions should be aware of this truncation when comparing scores.

**No STX transfers.** This contract does not handle or transfer STX or any SIP-010 tokens. There is no value at risk from reentrancy or token drain attacks. Upgrade paths should still be evaluated carefully because reputation data accumulated in this contract cannot be migrated automatically.