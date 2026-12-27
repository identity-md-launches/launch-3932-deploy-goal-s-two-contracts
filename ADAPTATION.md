# Adaptation for the launch

What changed in this project so that it can launch, and why. The launch is a contracts-only
(`evm_contracts`) launch on Sepolia (chain id 11155111): its factory creates the contracts below in one
transaction, sends no ETH and makes no call after creation. This document is the list of changes; the
rules of the contracts are in [docs/DESIGN.md](docs/DESIGN.md).

## What the launch deploys

| Order | Contract | Constructor | Arguments |
|---|---|---|---|
| 1 | `SepoliaMockScoreboardHook` | none | none |
| 2 | `GuildCaspr12K` | `constructor(address scoreboardHook_, address authority_)` | `$contract:SepoliaMockScoreboardHook`, `0x293a101C65A367263141E0F354f1c6fCD190CEf3` |

Nothing else: no ERC-20 or launch token, no pool, no ETH held, no Safe, no proxy, no owner or admin
role. The authority is the address the brief states, written as that static address. It can mint cohort 0
and has no other power. The values the brief asks to keep are untouched: name `CASPr Guild Badges`,
symbol `CASPR`, four cohort caps of 3,000, the 200 and 9,800 basis point buckets, the 2 of 3 quorum, the
2 days timelock and the nine CASPr face coordinates.

## Launch rules: no source change was needed

Checked against the launch kind's reference, and now pinned by `test/deploy/LaunchRehearsal.t.sol`:

- Both constructors are nonpayable, take only `address` words (none and two, under the limit of 16), call
  no other contract and do not require an address to have code. The hook's address is used before it has
  code, as the factory does.
- Neither contract reads `msg.sender` or `tx.origin` in its constructor, and neither has an owner, so the
  factory and IMD end with no power.
- No `DELEGATECALL`, `CALLCODE` or `SELFDESTRUCT` is reachable in either runtime; both are under EIP-170
  (18,533 and 301 bytes). No library function is public or external, so the bytecode needs no linking.
- No mint is removed: this launch has no launch token, and the free mint of badges is the product the
  brief asks to deploy.
- `foundry.toml`, `remappings.txt` and `lib/` are unchanged. `bytecode_hash = "none"` was already set.
- `script/DeploySepolia.s.sol` is kept as the trunk has it. The launch does not run it; it documents the
  same two creations and arguments.

## Changes

| # | File | Change | Required by |
|---|---|---|---|
| 1 | `src/GuildCaspr12K.sol` | New `executeBadgeRecoveryBatch(address wallet, uint256[] tokenIds)` and event `RecoveryBatchExecuted`. The checks and the loop of `executeBadgeRecovery` moved, unchanged, into the private `_requireExecutableRecovery` and `_moveRecovered`, which both entry points use. NatSpec of `RecoveryExecuted`, `initiateOrApproveRecovery` and `executeBadgeRecovery` reworded to match. | Audit finding AUD-1 (reproduced) |
| 2 | `src/GuildCaspr12K.sol`, `src/SepoliaMockScoreboardHook.sol`, `src/lib/CasprFaces.sol`, `src/interfaces/IERC4906.sol`, `IERC5192.sol`, `IExternalBadgeAnchor.sol`, `IScoreboardHook.sol` | `pragma solidity ^0.8.24;` became `pragma solidity 0.8.26;`. | Audit finding AUD-2 (reproduced) |
| 3 | `test/regress/AuditRegress.t.sol` (new) | 15 tests of change 1, one of them a fuzz test, and 1 test of change 2. | Every change is tested |
| 4 | `test/invariant/GuildHandler.sol`, `test/invariant/GuildInvariant.t.sol` | New handler action `recoverBatch`, added to the invariant's selectors: a batch moves a badge, leaves epoch, new wallet and ready time as they were, and the wallet then cancels. | Every change is tested |
| 5 | `test/deploy/LaunchRehearsal.t.sol` (new) | 6 tests that create both contracts from one factory call with the launch's arguments and check the readback of `scoreboardHook()` and `authority()`, the kept numbers, nonpayable constructors, no power or ETH at the factory, and the opcode and size scan of the launch floor. | Launch shape, tested |
| 6 | `docs/DESIGN.md`, `README.md`, `docs/CONFORMANCE.md`, `docs/abi/GuildCaspr12K.json` | The recovery rule, the interface lists, the size, the pinned compiler, a `Launch` and `After launch` section in the README, the source line links and the regenerated ABI. The `tokenURI` gas table was measured again: every call costs 22 gas more, since the contract has one more external function. | Follow changes 1 and 2 |
| 7 | `ADAPTATION.md` (new) | This file. | Acceptance criteria |

No other behaviour changed. Every test that passed on arrival passes unchanged; no existing test was
edited apart from the two invariant files of change 4, which only gained an action. `docs/review/` is
left as the record of the earlier reviews; its figures (18,324 bytes, 230 tests) describe the code before
this adaptation.

## Audit of the code as it arrived

Both findings were reproduced against the unchanged checkout before anything was edited.

### AUD-1, low (id `7a154a26...`): a recovery is spent by its first execution. Reproduced, fixed.

Reproduction on the code as it arrived: one wallet minted 3,000 `PROOF_HOUSE` badges and named three
guardians, two approved a new wallet and 2 days passed. `executeBadgeRecovery` with all 3,000 ids used
about 33.2 million gas when given no limit, and reverted with the 16,777,216 gas a Sepolia transaction may
use (EIP-7825). A list of 1,400 then succeeded, and the call for the remaining 1,600 reverted
`NoRecovery`, because the first call had raised the epoch: those badges had to wait for two guardians
and another 2 days.

Fix: the smallest one that keeps the quorum, the timelock and the only-new-wallet rule.
`executeBadgeRecovery` is unchanged in every respect and still ends the recovery, so every caller and test
written against it sees what it saw before. The new `executeBadgeRecoveryBatch` makes the same checks in
the same order (`NoRecovery`, `NotNewWallet`, `RecoveryNotReady`, `EmptyTokenList`, then ownership of each
badge) and moves the list through the same code, but does not raise the epoch, so the recovery stands for
the next list. The new wallet takes lists of up to 1,000 badges with it and the last list with
`executeBadgeRecovery`.

What the fix does not add:

- No new role and no new way in: only the new wallet that two guardians approved can call it, and only
  after the 2 days.
- No new reach. A scheduled recovery already stood without expiry and already covered badges the wallet
  acquired later (DESIGN.md, POW-7), so a recovery left standing after a batch gives its new wallet
  nothing it could not already take by waiting. The wallet can still cancel or name new guardians
  between lists, and two fresh approvals on another new wallet still replace the recovery with a fresh
  2 days.

The audit notes that this touches the rule DESIGN.md marks **[added]**, "One execution ends the
recovery". That rule is kept for `executeBadgeRecovery`; the batch call is the stated exception, and
DESIGN.md and the README now say so. A requester who wants no batch call can remove
`executeBadgeRecoveryBatch` and its event without touching anything else; the limit of about 1,500
badges per recovery would then have to be stated in DESIGN.md instead.

Tests, all in `test/regress/AuditRegress.t.sol`. They send each call with cold storage and the gas that is
left of 16,777,216 after the 21,000 base and the calldata:

- `test_AUD1_Kept_OneExecutionCannotMoveThreeThousandBadgesUnderTheSepoliaCap`: the finding's input.
- `test_AUD1_Fixed_ThreeListsUnderTheCapMoveThreeThousandBadgesOnOneQuorum`: two batches of 1,000 and
  a final `executeBadgeRecovery` of 1,000 move all 3,000 with no further approval and no further wait.
- `test_AUD1_Kept_ExecuteStillEndsTheRecovery`, `test_AUD1_Fixed_BatchLeavesTheRecoveryStandingAndEmits`.
- `test_AUD1_Batch_*` (10 tests): no recovery or only one approval, every other caller, one second before
  the timelock, an empty list, a badge of another wallet, a repeated id and an unminted id, cancel and new
  guardians between lists, one guardian against two fresh approvals, lock states, anchor, counts,
  weights, DID, label and cleared approvals, and badges acquired later.
- `testFuzz_AUD1_AnySplitMovesEveryBadgeAndRaisesTheEpochOnce`: any split of up to 48 badges into lists.
- The invariant action `recoverBatch` of change 4.

### AUD-2, info (id `ae10ba37...`): no compiler is fixed. Reproduced, fixed.

Reproduction: `forge build` on the checkout as it arrived, with its own `foundry.toml`, picked solc
0.8.30 here (both runtimes ended `...081e000a`), while the documents quote solc 0.8.26 and the launch's
protected tests are written for 0.8.26.

Fix: `pragma solidity 0.8.26;` in the seven sources under `src/`, as the audit proposes, without touching
`foundry.toml`. Forge now builds both contracts with 0.8.26 or not at all. The tests and the script keep
`^0.8.24`; they import the sources, so they compile with 0.8.26 too.
`test_AUD2_Fixed_BothContractsAreBuiltWithSolc0826` reads the compiler version from the end of both
runtimes and both creation codes and fails under any other release.

## Checks run

- `forge build`: passes with the project's configuration, solc 0.8.26.
- `forge test` with `FOUNDRY_FUZZ_SEED=0x0ba975ea40f53550fb618c781901318e6d5d13adf2a2694154e7a6fa35a4c6f4`:
  252 passed, 0 failed (230 on arrival, 16 in `AuditRegress.t.sol`, 6 in `LaunchRehearsal.t.sol`).
- Slither and Mythril were not available and did not run. The patterns the launch rejects were checked by
  reading: `src/` has no assembly, `selfdestruct`, `delegatecall`, `tx.origin`, `abi.encodePacked`,
  initializer or upgrade path.
- The launch's protected tests could not be run here: they need the factory's environment, and
  `Owners.protected.t.sol` imports a file that is not supplied. `LaunchRehearsal.t.sol` ports the size and
  opcode scan of `Contracts.protected.t.sol`.

## Open items after launch

- The launch names both deployed addresses and their deployment transaction; the README section
  `After launch` gives the three reads that show `scoreboardHook()` and `authority()` of the deployed
  `GuildCaspr12K` as the deployed mock hook and `0x293a101C65A367263141E0F354f1c6fCD190CEf3`.
- Explorer verification needs solc 0.8.26 and the repository's settings.
- `0x293a101C65A367263141E0F354f1c6fCD190CEf3` had no code on Sepolia when read on 2026-12-27
  (`eth_getCode`), so the authority is an externally owned account there. Whoever holds its key mints
  cohort 0; nobody can replace it.
- Trust assumptions the brief keeps and DESIGN.md states are unchanged: the mock hook qualifies anyone, a
  DID binding is a claim, an anchor can hold a badge for good, and two colluding guardians can take the
  badges of a wallet that does not cancel within 2 days.
