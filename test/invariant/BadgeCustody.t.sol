// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {GuildCaspr12K as Guild} from "src/GuildCaspr12K.sol";
import {SepoliaMockScoreboardHook} from "src/SepoliaMockScoreboardHook.sol";
import {bridgeDid} from "./GuildHandler.sol";

/// @dev Each wallet starts with one bridge badge and can earn one leader mint.
/// Keep the same wallets and a small pool of reusable DIDs throughout the run.
contract BadgeCustodyHandler is Test {
    struct Wallet {
        address account;
        uint256 score;
        bool qualified;
        bool mintedLeader;
        uint256 epoch;
        uint256 successor;
        uint256 readyAt;
    }

    struct Badge {
        uint256 holder;
        uint256 didKey;
        address approved;
        bool locked;
    }

    Guild private immutable guild;
    SepoliaMockScoreboardHook private immutable hook;
    Wallet[4] private wallets;
    address[3] private guardians;
    address private operator = makeAddr("badge operator");
    mapping(uint256 id => Badge) private badges;
    uint256 private supply;
    uint256 private constant DID_COUNT = 6;
    bytes4 private unexpectedResult;

    constructor(Guild collection, SepoliaMockScoreboardHook scoreboard) {
        guild = collection;
        hook = scoreboard;
        guardians = [makeAddr("first"), makeAddr("second"), makeAddr("third")];
        for (uint256 i; i < wallets.length; ++i) {
            address account = makeAddr(string.concat("wallet", vm.toString(i)));
            wallets[i].account = account;
            wallets[i].epoch = 1;
            uint256 id = ++supply;
            vm.startPrank(account);
            guild.setGuardians(guardians);
            assertEq(guild.mintAtprotoBridge(bridgeDid(id)), id);
            vm.stopPrank();
            badges[id].holder = i;
            badges[id].didKey = id;
        }
    }

    // Keep unexpected failures visible to the invariant even if Forge discards
    // reverting handler calls. Match the exact revert data for refused actions.
    function _call(address caller, bytes memory data, bytes memory expectedError) private {
        vm.prank(caller);
        (bool ok, bytes memory result) = address(guild).call(data);
        bool shouldSucceed = expectedError.length == 0;
        if (ok != shouldSucceed || (!ok && keccak256(result) != keccak256(expectedError))) {
            unexpectedResult = bytes4(data);
        }
    }

    function postScore(uint256 who, uint256 score) external {
        Wallet storage wallet = wallets[who % wallets.length];
        vm.prank(wallet.account);
        try hook.postMockScore(score) {
            wallet.qualified = true;
            wallet.score = score;
        } catch {
            unexpectedResult = hook.postMockScore.selector;
        }
    }

    function mintLeader(uint256 who) external {
        uint256 index = who % wallets.length;
        Wallet storage wallet = wallets[index];
        bytes memory errorData;
        if (wallet.mintedLeader) {
            errorData = abi.encodeWithSelector(Guild.AlreadyMintedGameLeader.selector, wallet.account);
        } else if (!wallet.qualified) {
            errorData = abi.encodeWithSelector(Guild.NotQualified.selector, wallet.account);
        }
        _call(wallet.account, abi.encodeCall(guild.mintGameLeader, ()), errorData);
        if (errorData.length == 0) {
            wallet.mintedLeader = true;
            badges[++supply].holder = index;
        }
    }

    function approve(uint256 seed, bool grant) external {
        uint256 id = 1 + seed % supply;
        Badge storage badge = badges[id];
        address spender = grant ? operator : address(0);
        _call(wallets[badge.holder].account, abi.encodeCall(guild.approve, (spender, id)), "");
        badge.approved = spender;
    }

    function toggleLock(uint256 seed) external {
        uint256 id = 1 + seed % supply;
        Badge storage badge = badges[id];
        bytes memory data =
            badge.locked ? abi.encodeCall(guild.unlockFromBadge, (id)) : abi.encodeCall(guild.lockAsBadge, (id));
        _call(wallets[badge.holder].account, data, "");
        badge.locked = !badge.locked;
    }

    function transfer(uint256 seed, uint256 recipient, bool byOperator) external {
        uint256 id = 1 + seed % supply;
        Badge storage badge = badges[id];
        address from = wallets[badge.holder].account;
        uint256 next = recipient % wallets.length;
        bytes memory errorData;
        if (badge.locked) {
            errorData = abi.encodeWithSelector(Guild.BadgeLocked.selector, id);
        } else if (byOperator && badge.approved != operator) {
            errorData = abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, operator, id);
        }
        _call(
            byOperator ? operator : from,
            abi.encodeCall(guild.transferFrom, (from, wallets[next].account, id)),
            errorData
        );
        if (errorData.length != 0) return;
        if (next != badge.holder) badge.didKey = 0;
        badge.holder = next;
        badge.approved = address(0);
    }

    function _boundTo(uint256 key) private view returns (uint256) {
        for (uint256 id = 1; id <= wallets.length; ++id) {
            if (badges[id].didKey == key) return id;
        }
        return 0;
    }

    function rebind(uint256 seed, uint256 didSeed) external {
        uint256 id = 1 + seed % wallets.length;
        Badge storage badge = badges[id];
        uint256 key = 1 + didSeed % DID_COUNT;
        uint256 taken = _boundTo(key);
        bytes memory errorData;
        if (taken != 0) errorData = abi.encodeWithSelector(Guild.DidInUse.selector, taken);
        _call(wallets[badge.holder].account, abi.encodeCall(guild.bindAtDid, (id, bridgeDid(key))), errorData);
        if (taken == 0) badge.didKey = key;
    }

    /// @dev A batch leaves a live recovery across arbitrary intervening actions.
    /// Later batches and the final call use the original destination and deadline.
    function recover(uint256 seed, uint256 recipient, bool batch) external {
        uint256 id = 1 + seed % supply;
        Badge storage badge = badges[id];
        Wallet storage source = wallets[badge.holder];
        if (source.readyAt == 0) {
            source.successor = (badge.holder + 1 + recipient % (wallets.length - 1)) % wallets.length;
            bytes memory approveRecovery =
                abi.encodeCall(guild.initiateOrApproveRecovery, (source.account, wallets[source.successor].account));
            _call(guardians[0], approveRecovery, "");
            _call(guardians[2], approveRecovery, "");
            source.readyAt = vm.getBlockTimestamp() + 2 days;
            vm.warp(source.readyAt);
        }
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        bytes memory data = batch
            ? abi.encodeCall(guild.executeBadgeRecoveryBatch, (source.account, ids))
            : abi.encodeCall(guild.executeBadgeRecovery, (source.account, ids));
        _call(wallets[source.successor].account, data, "");
        badge.holder = source.successor;
        badge.approved = address(0);
        if (!batch) {
            source.readyAt = 0;
            ++source.epoch;
        }
    }

    function cancel(uint256 who) external {
        Wallet storage wallet = wallets[who % wallets.length];
        bytes memory errorData;
        if (wallet.readyAt == 0) errorData = abi.encodeWithSelector(Guild.NoRecovery.selector, wallet.account);
        _call(wallet.account, abi.encodeCall(guild.cancelRecovery, ()), errorData);
        if (wallet.readyAt != 0) {
            wallet.readyAt = 0;
            ++wallet.epoch;
        }
    }

    function _checkBadges() private view returns (uint256[4] memory balances) {
        uint256 locked;
        uint256 unitWeight;
        for (uint256 id = 1; id <= supply; ++id) {
            Badge storage badge = badges[id];
            ++balances[badge.holder];
            assertEq(guild.ownerOf(id), wallets[badge.holder].account);
            assertEq(guild.getApproved(id), badge.approved);
            assertEq(guild.atDidOf(id), badge.didKey == 0 ? "" : bridgeDid(badge.didKey));
            assertEq(guild.locked(id), badge.locked);
            if (badge.locked) {
                uint256 weight = guild.activeWeightWad(id);
                if (locked == 0) unitWeight = weight;
                else assertEq(weight, unitWeight);
                ++locked;
            } else {
                assertEq(guild.activeWeightWad(id), 0);
            }
        }
        // All badges in this model share the core bucket. Equal floor shares
        // can leave less than one unit per active badge undistributed.
        if (locked != 0) {
            uint256 totalWeight = locked * unitWeight;
            assertLe(totalWeight, 98e16);
            assertLt(98e16 - totalWeight, locked);
        }
        for (uint256 key = 1; key <= DID_COUNT; ++key) {
            assertEq(guild.tokenIdOfDid(bridgeDid(key)), _boundTo(key));
        }
    }

    function checkCustody() external view {
        assertEq(unexpectedResult, bytes4(0), "unexpected outcome for selector");
        uint256[4] memory balances = _checkBadges();
        uint256 held;
        uint256 leaders;
        for (uint256 i; i < wallets.length; ++i) {
            Wallet storage wallet = wallets[i];
            uint256 balance = guild.balanceOf(wallet.account);
            assertEq(balance, balances[i]);
            held += balance;
            assertEq(hook.isQualifiedTopScorer(wallet.account), wallet.qualified);
            assertEq(hook.mockScoreOf(wallet.account), wallet.score);
            assertEq(guild.hasMintedGameLeader(wallet.account), wallet.mintedLeader);
            if (wallet.mintedLeader) ++leaders;
            assertEq(guild.epoch(wallet.account), wallet.epoch);
            (address to, uint256 ready) = guild.recoveryOf(wallet.account);
            assertEq(ready, wallet.readyAt);
            assertEq(to, wallet.readyAt == 0 ? address(0) : wallets[wallet.successor].account);
        }
        assertEq(held, supply);
        assertEq(guild.totalSupply(), held);
        assertEq(guild.cohortMinted(Guild.Cohort.GAME_LEADERS), leaders);
        assertEq(guild.cohortMinted(Guild.Cohort.ATPROTO_BRIDGE), wallets.length);
    }
}

contract BadgeCustodyInvariantTest is Test {
    BadgeCustodyHandler private handler;

    function setUp() public {
        vm.chainId(11_155_111);
        SepoliaMockScoreboardHook hook = new SepoliaMockScoreboardHook();
        Guild guild = new Guild(address(hook), 0x293a101C65A367263141E0F354f1c6fCD190CEf3);
        handler = new BadgeCustodyHandler(guild, hook);
        targetContract(address(handler));
    }

    function invariant_balancesApprovalsAndClaimsFollowTheCorrectWallet() public view {
        handler.checkCustody();
    }
}
