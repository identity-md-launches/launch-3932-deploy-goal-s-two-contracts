# CASPr Guild Badges (CASPR)

[GuildCaspr12K](src/GuildCaspr12K.sol) is a free-mint ERC-721 collection for Sepolia (chain ID 11155111). A standard EVM wallet can collect, transfer and optionally lock badges. The collection starts empty and caps supply at 12,000. Calls cost network gas. Send no ETH.

The scope is [section 4, Deliverable C](https://pds.ein.place/drop/launch-20261223/game-board-scoring-hook-spec.md). See the [rule and test matrix with gas measurements](docs/CONFORMANCE.md), [design](docs/DESIGN.md) and [review resolutions](docs/review/RESOLUTION.md).

**Sepolia uses a permanent test scoreboard.** Any account can qualify itself. A GAME_LEADERS badge here proves no competitive ranking. A DID binding is also a self-asserted claim. Anyone can claim an unused DID first. Check that the DID document names the current owner before trusting the link.

## Minting

Each call returns one token ID. Each cohort stops at 3,000, even if another cohort has space.

| Cohort | Call | Eligibility and recipient |
|---|---|---|
| 0 IMD_EXCLUSIVE | `mintImdExclusive(address to)` | Only the immutable authority can mint to a nonzero recipient. |
| 1 PROOF_HOUSE | `mintProofHouse()` | Open to the caller, repeatable. |
| 2 GAME_LEADERS | `mintGameLeader()` | The hook must return true for `isQualifiedTopScorer(msg.sender)`. One mint per address for life, even after transfer or recovery. |
| 3 ATPROTO_BRIDGE | `mintAtprotoBridge(string did)` | Caller supplies an unused `did:plc:` followed by exactly 24 characters from `a-z2-7`. Repeatable with distinct DIDs. |

On the [mock hook](src/SepoliaMockScoreboardHook.sol), call `postMockScore(uint256 score)` from the minting wallet. Even zero qualifies permanently. Read `mockScoreOf(address)` for the latest score and `isQualifiedTopScorer(address)` for eligibility.

The authority has only the cohort 0 mint permission. There is no collection owner, Safe, upgrade proxy, pause, burn, ERC-20, liquidity pool, payable entry point or withdrawal mechanism.

## Wallet and indexer interface

Full signatures, return types, events and errors are in the [collection ABI](docs/abi/GuildCaspr12K.json) and [mock ABI](docs/abi/SepoliaMockScoreboardHook.json). Cohort and lock enums use `uint8` in the ABI. Below, `id` is a `uint256`.

- **ERC-721** supports `name`, `symbol`, `balanceOf`, `ownerOf`, `approve`, `getApproved`, `setApprovalForAll`, `isApprovedForAll`, `transferFrom`, both forms of `safeTransferFrom` and `tokenURI`. Check interfaces with `supportsInterface`, including ERC-4906 and ERC-5192.
- **Supply and wiring** are available through `totalSupply()`, `COHORT_CAP()`, `cohortMinted(cohort)`, `cohortOf(id)`, `scoreboardHook()`, `authority()` and `hasMintedGameLeader(address)`.
- **Locks** are owner-only. Read `lockStateOf(id)`, `locked(id)` and `externalAnchorOf(id)`. A new token is tradable and UNLOCKED (0). Call `lockAsBadge(id)` for HOLDER_BADGE (1) and `unlockFromBadge(id)` anytime for free. Alternatively, `lockToExternalBadge(id,address anchor)` selects EXTERNAL_LOCKED (2). Then `unlockFromExternalBadge(id)` requires the anchor's `canUnlock(collection,id,caller)` to return true. A failing anchor can leave the token locked forever. Both locks prevent ordinary transfers and emit `Locked`. Unlocking emits `Unlocked`.
- **Weights** are live. `activeWeightWad(id)` is zero while unlocked. Both locks count in `cohortLockedCount(cohort)`. Each locked IMD badge gets `2e16 / lockedIMD` (200 bps, `IMD_BUCKET_BPS()`). Each other locked badge gets `98e16 / lockedCore` (9,800 bps, `CORE_BUCKET_BPS()`), counting cohorts 1–3 together. Division rounds down with 1e18 representing 100%. Choose a snapshot block when comparing weights.
- **Identity and art** use `bindAtDid(id,string did)` for owner rebinding in cohort 3 and `setSwornTileLabel(id,bytes32 labelHash)` for owners in any cohort, including while locked. Read `atDidOf(id)`, `tokenIdOfDid(string)`, `tileLabelOf(id)`, `casprFaceOf(id)` and `stackedAvatarHash(uint256[] tokenIds)`. Refresh metadata on `MetadataUpdate` after lock, DID or label changes.

### Social recovery

1. Call `setGuardians(address[3])` with three distinct nonzero addresses other than yourself. Read `guardiansOf(wallet)` and `epoch(wallet)`.
2. Two guardians call `initiateOrApproveRecovery(address wallet,address newWallet)` for the same nonzero destination distinct from the original wallet. Quorum starts the two-day delay. Read `RECOVERY_QUORUM()`, `RECOVERY_DELAY()`, `recoveryApprovalOf(wallet,guardian)` and `recoveryOf(wallet)` (destination and ready time).
3. The original wallet can call `cancelRecovery()` even after the delay. From the ready time, the destination can call `executeBadgeRecovery(address wallet,uint256[] tokenIds)`, which ends the recovery: include every remaining badge in it. Ownership moves with lock states, anchors, weights and counts intact. Token approvals clear. Guardian replacement, cancellation and `executeBadgeRecovery` each increment the epoch and invalidate earlier recorded approvals.
4. A wallet with more badges than one transaction can move (about 11,000 gas each under Sepolia's 16,777,216 gas cap) is emptied in several calls. The destination first calls `executeBadgeRecoveryBatch(address wallet,uint256[] tokenIds)` with lists of up to 1,000 badges. It follows the same rules and moves badges the same way, emits `RecoveryBatchExecuted` and leaves the recovery, its ready time and the epoch as they are. The last list goes through `executeBadgeRecovery`. The original wallet can cancel between lists.

Two colluding guardians can recover badges if the holder fails to cancel. A compromised old key can still cancel or replace guardians. A pending vote mined after cancellation counts in the new epoch. Recovery can move even externally locked badges without anchor consent, so anchors should check current ownership.

### Artwork

`tokenURI` returns base64 JSON containing a base64 SVG of one hexagon. Face indices 0–8 are Gamma, Delta, Theta, Lambda, Xi, Pi, Sigma, Phi and Psi. Each polygon preserves the six exact integer tuples in `data-tuples`. Only the screen projection rounds, using 1,000 SVG units per lattice unit, inverted y and ties away from zero.

The [fixture](test/fixtures/CASPr.shape.json) mirrors [CASPr.shape.json](https://pds.ein.place/drop/monotile-scaffold/assets/CASPr.shape.json). Tests check SHA-256 `39255b810b98a6aeeefaf98e51615009606ddd8eaf4fb006da6aa4370b0d38c6` and compare every vertex.

## Builder choices

[DESIGN.md](docs/DESIGN.md) marks additions with **[added]**. These conventions matter to clients.

- IDs start at 1 across all cohorts in mint order. Face is `(id - 1) % 9`. Mints use `_mint` without a receiver callback. Watch for `Transfer`, `BadgeMinted`, `Unlocked` and, for bridge mints, `AtDidBound`.
- Rebinding frees the previous DID. Reusing the current DID reverts. Transfer to a different wallet frees the DID and emits `AtDidBound` with an empty string. Self-transfer and recovery retain it. Labels follow the token and zero clears a label.
- The avatar hash is `keccak256(abi.encode(tokenIds, faces, labels))` using ordered `uint256[]`, `uint8[]`, `bytes32[]`. Repeats work. Empty lists and nonexistent tokens revert.
- Unlock before switching lock types. Anchors must have code. Approvals can be granted while locked and become usable on unlock.
- Guardians can be replaced as a set. Each holds one standing vote, replaceable by changing destination. Scheduling consumes all votes. Only two fresh votes for another destination replace a schedule and restart the delay. Schedules never expire and cover later acquisitions. Cancellation needs a vote or schedule. Only the destination can execute, on a nonempty list of owned tokens. `executeBadgeRecovery` ends the recovery, and tokens omitted by then require another quorum and delay. `executeBadgeRecoveryBatch` moves a list and leaves the recovery standing for the next one.
- Extra views expose wiring, game mint history, reverse DID lookup, anchors and recovery state. See the [interface list](docs/DESIGN.md#interface).

## Build and test offline

This report used Forge 1.9.0 and **solc 0.8.26**, Cancun, via IR, optimizer 200 runs and no bytecode metadata hash. Install solc 0.8.26 locally before working offline. Every source under `src/` fixes `pragma solidity 0.8.26`, so forge builds the deployed contracts with that release only. Use it for verification as well.

```sh
forge fmt --check
forge build
forge test
forge test --match-test test_EachFaceUnderTheGasBound -vvvv
forge inspect GuildCaspr12K abi --json > docs/abi/GuildCaspr12K.json
forge inspect SepoliaMockScoreboardHook abi --json > docs/abi/SepoliaMockScoreboardHook.json
```

The full suite includes unit, regression, fuzz and invariant tests. The repository vendors forge-std v1.18.0 and OpenZeppelin Contracts v5.7.0 as plain files.

## Launch

The launch is contracts only. Its factory creates two contracts in one transaction, in this order, sends no ETH and makes no call after creation:

| Contract | Constructor arguments |
|---|---|
| `SepoliaMockScoreboardHook` | none |
| `GuildCaspr12K` | `scoreboardHook_` = the `SepoliaMockScoreboardHook` created just before it, `authority_` = `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |

Nothing else is deployed: no ERC-20, pool, Safe or proxy, and neither contract has an owner or admin. [LaunchRehearsal.t.sol](test/deploy/LaunchRehearsal.t.sol) rehearses this. [ADAPTATION.md](ADAPTATION.md) lists what changed for the launch and why.

### After launch

The deployment handoff gives both addresses and their deployment transaction. Read the wiring back from any Sepolia RPC:

```sh
cast call "$GUILD" "scoreboardHook()(address)" --rpc-url "$SEPOLIA_RPC_URL"   # the deployed SepoliaMockScoreboardHook
cast call "$GUILD" "authority()(address)" --rpc-url "$SEPOLIA_RPC_URL"        # 0x293a101C65A367263141E0F354f1c6fCD190CEf3
cast call "$GUILD" "totalSupply()(uint256)" --rpc-url "$SEPOLIA_RPC_URL"      # 0
```

Verify both sources on the explorer with solc 0.8.26, Cancun, via IR, optimizer 200 runs and `bytecode_hash = "none"`.

## Deploy on Sepolia yourself

Use a funded Sepolia EOA with an existing Foundry keystore account. Set `SEPOLIA_RPC_URL`, `DEPLOYER_ACCOUNT` (keystore name) and `DEPLOYER_ADDRESS` (matching public address). Simulate first by omitting `--broadcast`. To submit both deployments, run

```sh
forge script script/DeploySepolia.s.sol:DeploySepolia \
  --use 0.8.26 --rpc-url "$SEPOLIA_RPC_URL" \
  --account "$DEPLOYER_ACCOUNT" --sender "$DEPLOYER_ADDRESS" --broadcast
```

The [script](script/DeploySepolia.s.sol) checks the chain ID in `run()`, creates SepoliaMockScoreboardHook and passes its address and `0x293a101C65A367263141E0F354f1c6fCD190CEf3` to GuildCaspr12K. Record both deployed addresses and transaction hashes. Confirm `scoreboardHook()` points to the new mock, `authority()` matches that fixed address and initial `totalSupply()` is zero.
