// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {SepoliaMockScoreboardHook} from "../../src/SepoliaMockScoreboardHook.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";

contract GuildHandler is Test, IExternalBadgeAnchor {
    struct Badge {
        address owner;
        Guild.Cohort cohort;
        Guild.LockState state;
    }

    Guild internal immutable guild;
    SepoliaMockScoreboardHook internal immutable hook;
    address internal immutable authority;
    address[3] internal guardians;
    address[8] internal actors;
    mapping(address => uint256) internal epochs;
    mapping(uint256 => Badge) internal badges;
    uint256 internal supply;
    address[] internal leaderAccounts;
    uint256 internal permittedId;

    constructor(Guild collection, SepoliaMockScoreboardHook scoreboard, address issuer) {
        guild = collection;
        hook = scoreboard;
        authority = issuer;
        for (uint256 i; i < actors.length; ++i) {
            actors[i] = makeAddr(string.concat("holder", vm.toString(i)));
        }
        guardians = [makeAddr("first"), makeAddr("second"), makeAddr("third")];
    }

    function _other(address owner, uint256 seed) internal view returns (address) {
        uint256 index = seed % actors.length;
        if (actors[index] == owner) index = (index + 1) % actors.length;
        return actors[index];
    }

    function _record(uint256 id, address owner, Guild.Cohort cohort) internal {
        assertEq(id, ++supply);
        badges[id] = Badge(owner, cohort, Guild.LockState.UNLOCKED);
    }

    function mintImd(uint256 seed) external {
        address owner = actors[seed % actors.length];
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotAuthority.selector, owner));
        guild.mintImdExclusive(owner);
        vm.prank(authority);
        _record(guild.mintImdExclusive(owner), owner, Guild.Cohort.IMD_EXCLUSIVE);
    }

    function mintProof(uint256 seed) external {
        address owner = actors[seed % actors.length];
        vm.prank(owner);
        _record(guild.mintProofHouse(), owner, Guild.Cohort.PROOF_HOUSE);
    }

    function mintLeader(uint256 seed) external {
        // Each qualified wallet may mint only once. Keep these owners in the epoch checks too.
        address owner = makeAddr(string.concat("leader", vm.toString(leaderAccounts.length + 1)));
        vm.startPrank(owner);
        hook.postMockScore(seed);
        _record(guild.mintGameLeader(), owner, Guild.Cohort.GAME_LEADERS);
        vm.expectRevert(abi.encodeWithSelector(Guild.AlreadyMintedGameLeader.selector, owner));
        guild.mintGameLeader();
        vm.stopPrank();
        leaderAccounts.push(owner);
    }

    function mintBridge(uint256 seed) external {
        address owner = actors[seed % actors.length];
        vm.prank(owner);
        _record(guild.mintAtprotoBridge(bridgeDid(supply + 1)), owner, Guild.Cohort.ATPROTO_BRIDGE);
    }

    function _id(uint256 seed) internal view returns (uint256) {
        return 1 + seed % supply;
    }

    function _lock(uint256 id, Guild.LockState state) internal {
        Badge storage badge = badges[id];
        vm.prank(badge.owner);
        if (state == Guild.LockState.HOLDER_BADGE) guild.lockAsBadge(id);
        else guild.lockToExternalBadge(id, address(this));
        badge.state = state;
    }

    function _unlock(uint256 id) internal {
        Badge storage badge = badges[id];
        vm.startPrank(badge.owner);
        if (badge.state == Guild.LockState.HOLDER_BADGE) {
            guild.unlockFromBadge(id);
        } else {
            vm.expectRevert(abi.encodeWithSelector(Guild.AnchorRefusedUnlock.selector, id, address(this)));
            guild.unlockFromExternalBadge(id);
            permittedId = id;
            guild.unlockFromExternalBadge(id);
            permittedId = 0;
        }
        vm.stopPrank();
        badge.state = Guild.LockState.UNLOCKED;
    }

    function canUnlock(address collection, uint256 id, address caller) external view returns (bool) {
        return collection == address(guild) && id == permittedId && caller == badges[id].owner;
    }

    function _prepareLock(uint256 id) internal {
        Badge storage badge = badges[id];
        address stranger = _other(badge.owner, id);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotBadgeOwner.selector, id, stranger));
        guild.lockAsBadge(id);
        if (badge.state != Guild.LockState.UNLOCKED) {
            vm.prank(badge.owner);
            vm.expectRevert(abi.encodeWithSelector(Guild.BadgeLocked.selector, id));
            guild.lockAsBadge(id);
            _unlock(id);
        }
    }

    function lockHolder(uint256 seed) external {
        uint256 id = _id(seed);
        _prepareLock(id);
        _lock(id, Guild.LockState.HOLDER_BADGE);
    }

    function lockExternal(uint256 seed) external {
        uint256 id = _id(seed);
        _prepareLock(id);
        _lock(id, Guild.LockState.EXTERNAL_LOCKED);
    }

    function unlock(uint256 seed, bool externalLock) external {
        uint256 id = _id(seed);
        if (badges[id].state == Guild.LockState.UNLOCKED) {
            _lock(id, externalLock ? Guild.LockState.EXTERNAL_LOCKED : Guild.LockState.HOLDER_BADGE);
        }
        _unlock(id);
    }

    function transfer(uint256 seed, uint256 recipient) external {
        uint256 id = _id(seed);
        Badge storage badge = badges[id];
        address from = badge.owner;
        address to = _other(from, recipient);
        if (badge.state != Guild.LockState.UNLOCKED) {
            vm.prank(from);
            vm.expectRevert(abi.encodeWithSelector(Guild.BadgeLocked.selector, id));
            guild.transferFrom(from, to, id);
            _unlock(id);
        }
        vm.prank(from);
        guild.transferFrom(from, to, id);
        badge.owner = to;
    }

    function _set(address wallet) internal {
        vm.prank(wallet);
        guild.setGuardians(guardians);
        assertEq(guild.epoch(wallet), ++epochs[wallet]);
    }

    function setGuardians(uint256 seed) external {
        _set(badges[_id(seed)].owner);
    }

    function _approve(address wallet, address to, bool quorum) internal {
        if (epochs[wallet] == 0) _set(wallet);
        vm.prank(guardians[0]);
        guild.initiateOrApproveRecovery(wallet, to);
        if (quorum) {
            vm.prank(guardians[1]);
            guild.initiateOrApproveRecovery(wallet, to);
        }
        assertEq(guild.epoch(wallet), epochs[wallet]);
    }

    function cancel(uint256 seed, bool quorum) external {
        uint256[] memory ids = new uint256[](1);
        ids[0] = _id(seed);
        address wallet = badges[ids[0]].owner;
        address to = _other(wallet, seed);
        _approve(wallet, to, quorum);
        vm.prank(wallet);
        guild.cancelRecovery();
        ++epochs[wallet];
        vm.warp(vm.getBlockTimestamp() + 2 days);
        vm.prank(to);
        vm.expectRevert(abi.encodeWithSelector(Guild.NoRecovery.selector, wallet));
        guild.executeBadgeRecovery(wallet, ids);
    }

    function recover(uint256 seed, uint256 recipient) external {
        uint256[] memory ids = new uint256[](1);
        ids[0] = _id(seed);
        Badge storage badge = badges[ids[0]];
        address wallet = badge.owner;
        address to = _other(wallet, recipient);
        _approve(wallet, to, true);
        uint256 ready = vm.getBlockTimestamp() + 2 days;
        vm.warp(ready - 1);
        vm.prank(to);
        vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryNotReady.selector, ready));
        guild.executeBadgeRecovery(wallet, ids);
        vm.warp(vm.getBlockTimestamp() + 1);
        vm.prank(to);
        guild.executeBadgeRecovery(wallet, ids);
        ++epochs[wallet];
        // Only recovery can write a new ghost owner while the token remains locked.
        badge.owner = to;
    }

    /// @dev One list taken with the recovery left standing, which the wallet then cancels.
    function recoverBatch(uint256 seed, uint256 recipient) external {
        uint256[] memory ids = new uint256[](1);
        ids[0] = _id(seed);
        Badge storage badge = badges[ids[0]];
        address wallet = badge.owner;
        address to = _other(wallet, recipient);
        _approve(wallet, to, true);
        uint256 ready = vm.getBlockTimestamp() + 2 days;
        vm.warp(ready - 1);
        vm.prank(to);
        vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryNotReady.selector, ready));
        guild.executeBadgeRecoveryBatch(wallet, ids);
        vm.warp(vm.getBlockTimestamp() + 1);
        vm.prank(to);
        guild.executeBadgeRecoveryBatch(wallet, ids);
        badge.owner = to;
        // A batch does not spend the recovery: same epoch, same new wallet, same ready time.
        assertEq(guild.epoch(wallet), epochs[wallet]);
        (address standing, uint256 readyAt) = guild.recoveryOf(wallet);
        assertEq(standing, to);
        assertEq(readyAt, ready);
        vm.prank(wallet);
        guild.cancelRecovery();
        ++epochs[wallet];
        vm.prank(to);
        vm.expectRevert(abi.encodeWithSelector(Guild.NoRecovery.selector, wallet));
        guild.executeBadgeRecoveryBatch(wallet, ids);
    }

    function checkModel() external view {
        uint256[4] memory minted;
        uint256[4] memory locked;
        uint256[2] memory weights;
        for (uint256 id = 1; id <= supply; ++id) {
            Badge storage badge = badges[id];
            uint256 c = uint256(badge.cohort);
            ++minted[c];
            assertEq(guild.ownerOf(id), badge.owner);
            assertEq(uint256(guild.cohortOf(id)), c);
            assertEq(uint256(guild.lockStateOf(id)), uint256(badge.state));
            assertEq(
                guild.externalAnchorOf(id), badge.state == Guild.LockState.EXTERNAL_LOCKED ? address(this) : address(0)
            );
            bool active = badge.state != Guild.LockState.UNLOCKED;
            assertEq(guild.locked(id), active);
            uint256 weight = guild.activeWeightWad(id);
            if (active) {
                ++locked[c];
                weights[c == 0 ? 0 : 1] += weight;
            } else {
                assertEq(weight, 0);
            }
        }
        uint256 total;
        for (uint256 c; c < 4; ++c) {
            uint256 count = guild.cohortMinted(Guild.Cohort(c));
            assertEq(count, minted[c]);
            assertLe(count, 3000);
            total += count;
            assertEq(guild.cohortLockedCount(Guild.Cohort(c)), locked[c]);
        }
        assertEq(guild.totalSupply(), total);
        assertLe(total, 12000);
        assertLe(weights[0], 2e16);
        assertLe(weights[1], 98e16);
        // Also catch missing weight even when the upper bounds still hold.
        uint256 core = locked[1] + locked[2] + locked[3];
        if (locked[0] != 0) assertEq(weights[0], (2e16 / locked[0]) * locked[0]);
        if (core != 0) assertEq(weights[1], (98e16 / core) * core);
        for (uint256 i; i < guardians.length; ++i) {
            assertEq(guild.epoch(guardians[i]), 0);
        }
        assertEq(guild.epoch(authority), 0);
        assertEq(address(guild).balance, 0);
        for (uint256 i; i < actors.length; ++i) {
            assertEq(guild.epoch(actors[i]), epochs[actors[i]]);
        }
        for (uint256 i; i < leaderAccounts.length; ++i) {
            address wallet = leaderAccounts[i];
            assertEq(guild.epoch(wallet), epochs[wallet]);
        }
    }
}

function bridgeDid(uint256 serial) pure returns (string memory) {
    bytes memory did = "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa";
    for (uint256 i = did.length; serial != 0; serial /= 26) {
        did[--i] = bytes1(uint8(97 + serial % 26));
    }
    return string(did);
}
