# GuildCaspr12K: design

`CASPr Guild Badges` (`CASPR`), a 12,000-supply ERC-721 for Sepolia (chain id 11155111). The rules come
from section 4 of the public spec and the build brief. Rules marked **[added]** fill a gap in both.

## Construction and powers

- `constructor(address scoreboardHook_, address authority_)` fixes both immutably, refuses zero (`ZeroAddress`) and calls nothing.
- `authority` can call `mintImdExclusive` and has no other power. It cannot be changed.
- There is no owner, pause, burn, proxy, upgrade, withdrawal, ERC-20, `receive` or payable function.
- The contract uses no assembly, delegatecall or selfdestruct. (OpenZeppelin's `Base64` and `Strings` use assembly inside `lib/`.)
- External calls: `isQualifiedTopScorer` and `canUnlock`, both STATICCALL, and OpenZeppelin's receiver check in `safeTransferFrom`.

## Supply, ids and faces

- Four cohorts of at most `COHORT_CAP` = 3,000: 0 `IMD_EXCLUSIVE`, 1 `PROOF_HOUSE`, 2 `GAME_LEADERS`, 3 `ATPROTO_BRIDGE`. A full cohort reverts `CohortSoldOut`.
- Every mint is free, makes one badge and returns its id.
- **[added]** Ids are 1, 2, 3... in mint order across all cohorts, so an id does not tell the cohort; `cohortOf` does.
- The face is `(tokenId - 1) % 9`: the nine in turn across the collection, fixed at mint. 0..8 are Gamma, Delta, Theta, Lambda, Xi, Pi, Sigma, Phi, Psi.
- **[added]** Mints use `_mint`, so a receiving contract is not called or checked.
- **[added]** A mint emits `Transfer`, `BadgeMinted`, `Unlocked`, and `AtDidBound` for cohort 3.

## Mints

- `mintImdExclusive(to)`: authority only (`NotAuthority`), to any nonzero address.
- `mintProofHouse()`: open, no limit per wallet. One wallet can take the whole cohort, so weights do not count people.
- `mintGameLeader()`: the hook must qualify the caller at that moment (`NotQualified`), once a wallet ever (`AlreadyMintedGameLeader`), even after the badge is transferred or recovered. The Sepolia mock hook qualifies anyone, so there this cohort proves nothing, and the hook cannot be changed.
- `mintAtprotoBridge(did)`: binds the badge to `did`, no limit per wallet beyond one DID each.

## DIDs and labels

- A DID is exactly `did:plc:` and 24 characters of `a-z2-7`, else `InvalidDid`.
- A DID is bound to at most one badge at a time, else `DidInUse`. `tokenIdOfDid` gives the badge, or 0.
- `bindAtDid(tokenId, did)`: the owner binds a cohort 3 badge (`NotAtprotoBadge`) to an unused DID, locked or not.
- **[added]** The old DID becomes unused again, so one badge can hold only one DID out of others' reach. Binding to the DID it already has reverts.
- **[added]** Nothing on chain proves control of a DID. A binding is the holder's claim, and the first to claim a DID keeps it, so anyone can take a DID that is not theirs. A consumer must accept `atDidOf` only when the DID's own document names `ownerOf(tokenId)`.
- `setSwornTileLabel(tokenId, labelHash)`: the owner sets the label of a badge of any cohort, locked or not. **[added]** Zero clears it.
- **[added]** A transfer to another wallet ends the DID binding: `atDidOf` becomes empty, the DID becomes unused, and `AtDidBound` with an empty DID and `MetadataUpdate` are emitted. The new owner may bind their own. This is the only way a cohort 3 badge comes to have no DID.
- **[added]** The label stays with the badge when it is transferred. DID and label both stay when it is recovered.
- **[added]** `stackedAvatarHash(tokenIds)` = `keccak256(abi.encode(uint256[] tokenIds, uint8[] faces, bytes32[] labels))`. Order matters, repeats are allowed, an empty list reverts `EmptyTokenList`, and an unminted id reverts.

## Locks

- A badge is `UNLOCKED` (0) by default, and then trades as any ERC-721.
- `lockAsBadge` makes it `HOLDER_BADGE` (1). `unlockFromBadge` undoes it at any time: no fee, delay or condition.
- `lockToExternalBadge(tokenId, anchor)` makes it `EXTERNAL_LOCKED` (2). `unlockFromExternalBadge` needs `canUnlock(address(this), tokenId, msg.sender)` to be true, else `AnchorRefusedUnlock`.
- The four calls are the owner's alone (`NotBadgeOwner`). Approved operators cannot lock or unlock.
- Both locked states refuse every transfer, to anyone, by anyone (`BadgeLocked`).
- **[added]** Only an unlocked badge can be locked, so changing the kind of lock means unlocking first (`BadgeLocked`, `WrongLockState`).
- **[added]** An anchor without code is refused (`InvalidAnchor`), since it could never permit an unlock.
- An anchor that never permits the unlock, or reverts, holds the badge for good. No one can override it. This is the holder's risk on opting in.
- An `EXTERNAL_LOCKED` badge stays locked but can still change owner by recovery, without the anchor being asked. A holder can name their own addresses as guardians, so an anchor must read `ownerOf` and never assume that the wallet that locked a badge still holds it.
- **[added]** Approvals can be given while locked and outlive the lock. They act again once the badge is unlocked.
- Each lock and unlock emits `Locked` or `Unlocked` (ERC-5192). An external lock also emits `ExternalAnchorSet`.

## Weights

- `cohortLockedCount` counts a cohort's badges in both locked states.
- `activeWeightWad` is 0 while unlocked.
- Locked, cohort 0: `2e16 / cohortLockedCount(0)` (`IMD_BUCKET_BPS` = 200). The cohort can never exceed 2%.
- Locked, cohorts 1 to 3: `98e16 / (their combined locked count)` (`CORE_BUCKET_BPS` = 9,800).
- Division rounds down, so the weights of a bucket sum to at most the bucket.
- The value is the present one: anyone can lock or unlock in any block, so a consumer that votes or ranks with it should choose its own snapshot.

## Recovery

- Recovery is per wallet. `setGuardians` names three distinct, nonzero guardians, none of them the wallet (`InvalidGuardian`). They can be replaced, not removed.
- `initiateOrApproveRecovery(wallet, newWallet)`: guardians only (`NotGuardian`), `newWallet` neither zero nor `wallet` (`InvalidNewWallet`).
- Two approvals (`RECOVERY_QUORUM`) on one `newWallet` start the 2 days (`RECOVERY_DELAY`). A third does not restart them.
- **[added]** A guardian has one standing approval. A later one for another wallet replaces it; the same again reverts `AlreadyApproved`.
- **[added]** Scheduling a recovery uses up every approval given so far, and `recoveryApprovalOf` then reads zero. A guardian may approve again.
- **[added]** A scheduled recovery stands if one guardian then changes its approval. Two approvals given after it was scheduled, on another new wallet, replace it and start a fresh 2 days, so guardians can correct a wrong address when the old wallet is lost.
- **[added]** A scheduled recovery does not expire, and covers badges the wallet acquires later. The wallet can cancel it at any time.
- `executeBadgeRecovery(wallet, tokenIds)` works from exactly 2 days after the quorum (`RecoveryNotReady`).
- **[added]** Only the approved new wallet can execute (`NotNewWallet`). So nobody can spend the recovery on a partial list, and nothing moves to an address no one controls.
- It moves the listed badges, locked or not, and keeps lock state, anchor and counts. Token approvals are cleared. The list must not be empty (`EmptyTokenList`), and every badge must be the wallet's, or all of it reverts.
- **[added]** One `executeBadgeRecovery` ends the recovery. What is left out after it needs a new quorum and 2 days.
- **[added at launch, audit AUD-1]** `executeBadgeRecoveryBatch(wallet, tokenIds)` checks and moves its list exactly as `executeBadgeRecovery` does, but leaves the recovery standing: the epoch, the new wallet and the ready time do not change, and it emits `RecoveryBatchExecuted`. Moving a badge costs about 11,000 gas and Sepolia caps a transaction at 16,777,216 gas (EIP-7825), so one call cannot move more than about 1,500 badges, while nothing limits how many a wallet holds. The new wallet takes lists of up to 1,000 badges with the batch call and the last list with `executeBadgeRecovery`, all on one quorum and one 2 days.
- **[added at launch]** Between lists nothing else changes: the wallet can still cancel or name new guardians, which ends the recovery, and two fresh approvals on another new wallet still replace it and start a fresh 2 days. A recovery left standing after a batch covers badges the wallet acquires later, as every scheduled recovery does, until one of these or `executeBadgeRecovery` ends it.
- `cancelRecovery()` is the wallet's alone, before or after the quorum. **[added]** With no approval standing and nothing scheduled it reverts `NoRecovery`.
- `epoch(wallet)` rises by one on new guardians, cancel and `executeBadgeRecovery`, never falls, and voids every earlier approval. A batch does not raise it.
- An approval does not name an epoch, so one sent before a cancel but mined after it counts in the new epoch. It is still one approval of two.
- Recovery answers a lost key, not a stolen one: whoever holds the old key can still cancel, transfer or rename the guardians.
- Two colluding guardians can take the badges of a wallet that does not cancel within 2 days. That is the trust a holder gives by naming them.

## Metadata

- `tokenURI` is `data:application/json;base64,`, with `CasprFaces.svg(face)` as a base64 SVG image.
- Attributes: `Cohort`, `Face`, `Lock State`, then `AT DID` and `Tile Label` when set.
- `MetadataUpdate` (ERC-4906) is emitted on each lock, unlock, DID change (a transfer that ends a binding included) and label change. Mint and recovery change nothing it shows. `BatchMetadataUpdate` is never emitted.
- Weight is not shown, because other holders' locks change it.
- `supportsInterface` is true for ERC-165, ERC-721, ERC-721 Metadata, `0x49064906` and `0xb45a3c0e`.
- Every view of one badge reverts `ERC721NonexistentToken` for an unminted id.

## Interface

Functions that write:
`mintImdExclusive(address)`, `mintProofHouse()`, `mintGameLeader()`, `mintAtprotoBridge(string)`,
`bindAtDid(uint256,string)`, `setSwornTileLabel(uint256,bytes32)`, `lockAsBadge(uint256)`,
`unlockFromBadge(uint256)`, `lockToExternalBadge(uint256,address)`, `unlockFromExternalBadge(uint256)`,
`setGuardians(address[3])`, `initiateOrApproveRecovery(address,address)`, `cancelRecovery()`,
`executeBadgeRecovery(address,uint256[])`, `executeBadgeRecoveryBatch(address,uint256[])`, and ERC-721's `approve`, `setApprovalForAll`, `transferFrom` and
both `safeTransferFrom`.

Views in the spec:
`COHORT_CAP`, `IMD_BUCKET_BPS`, `CORE_BUCKET_BPS`, `totalSupply`, `cohortMinted`, `cohortLockedCount`,
`ownerOf`, `cohortOf`, `casprFaceOf`, `lockStateOf`, `locked`, `activeWeightWad`, `atDidOf`, `tileLabelOf`,
`stackedAvatarHash`, and from the standards `name`, `symbol`, `balanceOf`, `getApproved`,
`isApprovedForAll`, `tokenURI`, `supportsInterface`.

Views **[added]**:
`scoreboardHook`, `authority`, `RECOVERY_QUORUM`, `RECOVERY_DELAY`, `hasMintedGameLeader(address)`,
`tokenIdOfDid(string)`, `externalAnchorOf(uint256)`, `epoch(address)`, `guardiansOf(address)`,
`recoveryApprovalOf(address wallet, address guardian)`, `recoveryOf(address)` (`newWallet`, `readyAt`).

Events: `BadgeMinted`, `ExternalAnchorSet`, `AtDidBound`, `TileLabelSet`, `GuardiansSet`,
`RecoveryApproved`, `RecoveryScheduled`, `RecoveryCancelled`, `RecoveryExecuted`, `RecoveryBatchExecuted`; ERC-5192 `Locked`,
`Unlocked`; ERC-4906 `MetadataUpdate`, `BatchMetadataUpdate`; ERC-721 `Transfer`, `Approval`, `ApprovalForAll`.

Errors: `ZeroAddress`, `NotAuthority`, `CohortSoldOut`, `NotQualified`, `AlreadyMintedGameLeader`,
`InvalidDid`, `DidInUse`, `NotAtprotoBadge`, `NotBadgeOwner`, `BadgeLocked`, `WrongLockState`,
`InvalidAnchor`, `AnchorRefusedUnlock`, `InvalidGuardian`, `NotGuardian`, `InvalidNewWallet`,
`AlreadyApproved`, `NoRecovery`, `NotNewWallet`, `RecoveryNotReady`, `EmptyTokenList`; OpenZeppelin's
`ERC721*` errors. `InvalidFace` and `StringsInsufficientHexLength` are in the ABI but cannot be reached.

## Measured

The sources fix `pragma solidity 0.8.26`, so forge builds them with that release and no other (audit AUD-2).
With it and the repository's `foundry.toml`: runtime size 18,533 bytes (limit 24,576; 18,324 before
`executeBadgeRecoveryBatch`), and about 195,000 gas for the dearest `tokenURI` call among the nine faces of
plain badges, before a DID or label.
