# PharmaTrace

A Stacks smart contract that issues one SIP-009-style NFT per pharmaceutical batch, providing irrefutable on-chain anti-counterfeiting proof and full lifecycle traceability from manufacture through final dispensing or destruction.

---

## Overview

PharmaTrace mints a unique non-fungible token for every pharmaceutical batch. Each token stores rich on-chain metadata — drug name, lot number, expiry date, dosage form, storage conditions, and more — alongside a tamper-proof audit trail of every supply-chain event. Multi-role access control restricts sensitive operations to verified participants, while a comprehensive authenticity query lets any party instantly confirm whether a batch is genuine, QA-approved, and unexpired.

---

## Features

- **Batch NFT minting** — one token per pharmaceutical batch with full on-chain metadata
- **Multi-role access control** — manufacturer, QA inspector, distributor, pharmacy, regulator, and auditor roles
- **Enforced status transitions** — a deterministic state machine prevents illegal lifecycle jumps
- **QA and regulatory approval** — separate sign-off flows, each recorded immutably on-chain
- **Lifecycle event log** — up to 32 supply-chain events per batch (location, actor, temperature, humidity)
- **Cold-chain breach reporting** — up to 16 temperature excursions logged per batch
- **Recall management** — three-class recall system with resolution and destruction workflow
- **Transfer locking** — recalled or flagged batches can be frozen against NFT transfer
- **Authenticity verification** — single read-only call confirms genuine, QA-approved, non-recalled, non-expired status
- **Emergency pause** — contract owner can halt all state-changing operations instantly

---

## Roles

| Role ID | Name | Permissions |
|---------|------|-------------|
| 1 | Manufacturer | Mint batches, recall batches, update metadata URI |
| 2 | QA Inspector | Approve batches for QA |
| 3 | Distributor | Update batch status, log events, report temperature breaches |
| 4 | Pharmacy | Update batch status, log events, report temperature breaches |
| 5 | Regulator | Regulatory approval, recall, resolve recall, lock/unlock transfer |
| 6 | Auditor | Read access (no write operations) |

Roles are granted and revoked exclusively by the contract owner.

---

## Batch Status State Machine

```
MANUFACTURED --> QA-APPROVED --> IN-TRANSIT --> AT-WAREHOUSE --> AT-PHARMACY --> DISPENSED
     |               |               |               |               |
     +---------------+---------------+---------------+---------------+--> RECALLED --> DESTROYED
                                     |               |               |
                                     +---------------+---------------+--> EXPIRED
```

---

## Contract Functions

### Role Management

#### `grant-role`
```
(grant-role (account principal) (role uint))
```
Grants a role to the specified principal. Only the contract owner may call this. Roles are integers 1 through 6.

#### `revoke-role`
```
(revoke-role (account principal) (role uint))
```
Revokes an existing role from the specified principal. Only the contract owner may call this.

---

### Batch Operations

#### `mint-batch`
```
(mint-batch
  (batch-id          (string-ascii 64))
  (drug-name         (string-ascii 128))
  (drug-code         (string-ascii 32))
  (expiry-date       uint)
  (quantity          uint)
  (dosage-form       (string-ascii 64))
  (strength          (string-ascii 32))
  (storage-condition (string-ascii 64))
  (country-of-origin (string-ascii 32))
  (lot-number        (string-ascii 32))
  (serial-number     (string-ascii 64))
  (metadata-uri      (string-ascii 256))
)
```
Mints a new pharma-batch NFT to the caller. Requires the manufacturer role or contract owner. `batch-id` must be globally unique. `expiry-date` is expressed as a future Stacks block height. Returns the new token ID on success.

#### `approve-batch-qa`
```
(approve-batch-qa (token-id uint) (notes (string-ascii 256)))
```
Records QA approval for a batch currently in `MANUFACTURED` status. Requires the QA inspector role or contract owner. Can only be called once per batch.

#### `regulatory-approve`
```
(regulatory-approve
  (token-id       uint)
  (regulatory-ref (string-ascii 64))
  (notes          (string-ascii 256))
)
```
Records regulatory sign-off for a batch. Requires the regulator role or contract owner. Stores a reference number (e.g., a regulatory submission ID) on-chain alongside the approving principal.

#### `update-batch-status`
```
(update-batch-status
  (token-id    uint)
  (new-status  uint)
  (location    (string-ascii 128))
  (notes       (string-ascii 256))
  (temperature (optional int))
  (humidity    (optional uint))
)
```
Advances a batch to a new status. The transition must be valid according to the state machine. Requires any authorized actor role. Temperature is expressed in tenths of a degree Celsius (e.g., `250` = 25.0 C). Humidity is expressed as an integer percentage.

#### `recall-batch`
```
(recall-batch
  (token-id     uint)
  (reason       (string-ascii 256))
  (recall-class uint)
)
```
Initiates a recall and locks the NFT against transfer. `recall-class` must be 1 (life-threatening), 2, or 3. Callable by the contract owner, manufacturer, or regulator.

#### `resolve-recall`
```
(resolve-recall (token-id uint) (notes (string-ascii 256)))
```
Marks a recalled batch as resolved and transitions its status to `DESTROYED`. Callable by the contract owner or regulator.

#### `report-temperature-breach`
```
(report-temperature-breach
  (token-id uint)
  (min-temp int)
  (max-temp int)
  (duration uint)
  (location (string-ascii 128))
)
```
Logs a cold-chain temperature excursion. Up to 16 breaches can be recorded per batch. Temperatures are in tenths of a degree Celsius. `duration` is expressed in blocks. Returns the breach index on success.

#### `log-supply-chain-event`
```
(log-supply-chain-event
  (token-id    uint)
  (action      (string-ascii 64))
  (location    (string-ascii 128))
  (notes       (string-ascii 256))
  (temperature (optional int))
  (humidity    (optional uint))
)
```
Appends a custom supply-chain event to the batch audit trail. Up to 32 events can be recorded per batch. Requires any authorized actor role.

---

### NFT Operations

#### `transfer`
```
(transfer (token-id uint) (sender principal) (recipient principal))
```
Transfers the pharma-batch NFT from sender to recipient. The caller must be the sender. The batch must not be transfer-locked and must not be in a terminal state.

#### `set-transfer-lock`
```
(set-transfer-lock (token-id uint) (locked bool))
```
Sets or clears the transfer lock on a batch NFT. Callable by the contract owner or regulator.

#### `update-metadata-uri`
```
(update-metadata-uri (token-id uint) (new-uri (string-ascii 256)))
```
Updates the off-chain metadata URI (IPFS or HTTPS) for a batch. Callable by the contract owner or the original manufacturer of the batch.

---

### Contract Administration

#### `pause-contract`
```
(pause-contract)
```
Pauses all state-changing operations. Contract owner only.

#### `unpause-contract`
```
(unpause-contract)
```
Resumes normal operation. Contract owner only.

---

### Read-Only Functions

| Function | Parameters | Returns |
|----------|------------|---------|
| `get-last-token-id` | — | Last minted token ID |
| `get-total-supply` | — | Total number of minted batches |
| `get-token-uri` | `token-id uint` | Metadata URI for the token |
| `get-owner` | `token-id uint` | Current NFT owner |
| `get-batch-metadata` | `token-id uint` | Full on-chain metadata tuple |
| `get-batch-verifications` | `token-id uint` | QA and regulatory approval records |
| `get-lifecycle-event` | `token-id uint`, `event-index uint` | Single lifecycle event entry |
| `get-event-count` | `token-id uint` | Number of lifecycle events logged |
| `get-recall-info` | `token-id uint` | Recall details if applicable |
| `get-temperature-breach` | `token-id uint`, `breach-index uint` | Single breach record |
| `get-breach-count` | `token-id uint` | Number of temperature breaches logged |
| `get-token-by-batch-id` | `batch-id (string-ascii 64)` | Token ID for a given batch string |
| `is-batch-recalled` | `token-id uint` | Boolean recall status |
| `is-batch-qa-approved` | `token-id uint` | Boolean QA approval status |
| `is-batch-expired-at-height` | `token-id uint`, `check-height uint` | Whether batch is expired at a given block |
| `check-role` | `account principal`, `role uint` | Whether an account holds a role |
| `is-paused` | — | Whether the contract is paused |
| `get-contract-owner` | — | Contract owner principal |
| `verify-batch-authenticity` | `token-id uint` | Composite authenticity report |

#### `verify-batch-authenticity` response shape

```clarity
{
  authentic:         bool,       ;; true only if QA-approved, not recalled, not expired, not destroyed
  batch-id:          string,
  drug-name:         string,
  status:            uint,
  qa-approved:       bool,
  regulatory-passed: bool,
  expiry-date:       uint,
  current-height:    uint,
  manufacturer:      principal
}
```

---

## Error Codes

| Code | Constant | Meaning |
|------|----------|---------|
| u100 | ERR-NOT-AUTHORIZED | Caller lacks permission |
| u101 | ERR-NOT-FOUND | Token or record does not exist |
| u102 | ERR-ALREADY-EXISTS | Batch ID is already registered |
| u103 | ERR-INVALID-STATUS | Status transition is not permitted |
| u104 | ERR-BATCH-RECALLED | Batch is recalled or otherwise inactive |
| u105 | ERR-BATCH-EXPIRED | Batch has passed its expiry date |
| u106 | ERR-INVALID-PARAM | A parameter failed validation |
| u107 | ERR-NOT-TOKEN-OWNER | Caller does not own the NFT |
| u108 | ERR-ROLE-EXISTS | Role already granted to account |
| u109 | ERR-ROLE-NOT-FOUND | Role not found on account |
| u110 | ERR-TRANSFER-LOCKED | NFT transfer is locked |
| u111 | ERR-ALREADY-VERIFIED | QA or regulatory approval already recorded |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) 2.x or later
- [Node.js](https://nodejs.org) 18+ (for Clarinet JS SDK tests, optional)
- [Git](https://git-scm.com)

### Setup

```bash
# Install Clarinet via Homebrew (macOS/Linux)
brew install clarinet

# Or via cargo
cargo install clarinet

# Clone the repository
git clone https://github.com/your-org/pharmatrace
cd pharmatrace

# Verify the project structure
clarinet check
```

### Project Structure

```
pharmatrace/
  Clarinet.toml
  contracts/
    pharma-trace.clar
  tests/
    pharma-trace.test.ts
  settings/
    Devnet.toml
    Testnet.toml
    Mainnet.toml
```

---

## Running Tests

```bash
# Run all tests
clarinet test

# Run with coverage
clarinet test --coverage

# Open the interactive REPL for manual testing
clarinet console
```

### Example REPL session

```clarity
;; Grant manufacturer role to an address
(contract-call? .pharma-trace grant-role 'ST1SJ3DTE5DN7X54YDH5D64R3BCB6A2AG2ZQ8YPD5 u1)

;; Mint a batch
(contract-call? .pharma-trace mint-batch
  "BATCH-2026-00123"
  "Amoxicillin 500mg"
  "NDC-0069-0020-01"
  u200000
  u10000
  "Capsule"
  "500mg"
  "Store below 25C"
  "US"
  "LOT-A1B2C3"
  "SN-000123456"
  "ipfs://QmXyz..."
)

;; Verify authenticity
(contract-call? .pharma-trace verify-batch-authenticity u1)
```

---

## Deployment

### Devnet (local)

```bash
# Start a local Stacks devnet
clarinet devnet start

# The contract deploys automatically per Clarinet.toml configuration
```

### Testnet

1. Configure your deployer wallet in `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase here ..."
```

2. Deploy using the Stacks CLI:

```bash
npm install -g @stacks/cli

stx deploy_contract pharma-trace contracts/pharma-trace.clar \
  --network testnet \
  --fee 2000
```

3. Confirm the transaction on the [Stacks Explorer (Testnet)](https://explorer.stacks.co/?chain=testnet).

### Mainnet

1. Audit the contract thoroughly before mainnet deployment.

2. Configure your deployer wallet in `settings/Mainnet.toml`.

3. Deploy:

```bash
stx deploy_contract pharma-trace contracts/pharma-trace.clar \
  --network mainnet \
  --fee 10000
```

4. After deployment, grant roles to your authorized participants:

```bash
# Example: grant the manufacturer role
stx call_contract_func \
  <deployer-address> pharma-trace \
  grant-role \
  --args "'<manufacturer-principal>" "u1" \
  --network mainnet
```

5. Verify the deployment on the [Stacks Explorer (Mainnet)](https://explorer.stacks.co).

---

## Security Considerations

- **Block height as time** — expiry dates and timestamps are expressed in Stacks block heights, not wall-clock time. Factor in average block times (~10 minutes on mainnet) when computing expiry values.
- **Contract owner key** — the deployer address becomes `CONTRACT-OWNER` permanently at deploy time. Protect this key with a hardware wallet.
- **Event and breach limits** — the lifecycle event log is capped at 32 entries and temperature breaches at 16 entries per batch. Plan off-chain archival for high-volume batches.
- **Transfer lock on recall** — recalled batches are automatically transfer-locked. Transfers attempted against locked batches will return `ERR-TRANSFER-LOCKED (u110)`.
- **Pause mechanism** — the emergency pause blocks all state-changing calls. Read-only queries remain available while paused.

---

## License

MIT