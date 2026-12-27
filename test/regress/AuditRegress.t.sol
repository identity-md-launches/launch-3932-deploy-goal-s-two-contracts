// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {SepoliaMockScoreboardHook} from "../../src/SepoliaMockScoreboardHook.sol";
import {IExternalBadgeAnchor} from "../../src/interfaces/IExternalBadgeAnchor.sol";

/// @dev An anchor that never permits an unlock.
contract ClosedAnchor is IExternalBadgeAnchor {
    function canUnlock(address, uint256, address) external pure returns (bool) {
        return false;
    }
}

/// @notice Tests for the two findings of the audit of the imported code (see ADAPTATION.md).
///         AUD-1 (low, id 7a154a26...): a recovery was spent by its first execution, so a wallet with more
///         badges than one transaction can move needed a new quorum and 2 days for each further list.
///         AUD-2 (info, id ae10ba37...): no compiler was fixed, so the deployed bytes followed the machine.
///         `Fixed` tests fail on the source as it arrived; `Kept` tests pin what the fix left alone.
contract AuditRegressTest is Test {
    /// @dev EIP-7825: the most gas one Sepolia transaction may use.
    uint256 internal constant TX_GAS_CAP = 16_777_216;
    string internal constant DID_A = "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa";

    GuildCaspr12K internal guild;
    SepoliaMockScoreboardHook internal hook;
    address internal alice = makeAddr("alice");
    address internal mallory = makeAddr("mallory");
    address internal x = makeAddr("x");
    address internal y = makeAddr("y");
    address[3] internal gs = [makeAddr("g1"), makeAddr("g2"), makeAddr("g3")];

    function setUp() public {
        hook = new SepoliaMockScoreboardHook();
        guild = new GuildCaspr12K(address(hook), makeAddr("authority"));
    }

    // Helpers -------------------------------------------------------------------------------------

    function _approve(uint256 guardian, address to) internal {
        vm.prank(gs[guardian - 1]);
        guild.initiateOrApproveRecovery(alice, to);
    }

    /// @dev Alice mints `count` PROOF_HOUSE badges, ids `first` to `first + count - 1`.
    function _mint(uint256 count) internal returns (uint256 first) {
        first = guild.totalSupply() + 1;
        vm.startPrank(alice);
        for (uint256 i; i < count; ++i) {
            guild.mintProofHouse();
        }
        vm.stopPrank();
    }

    /// @dev Alice names the guardians, g1 and g2 approve `to`, and the 2 days pass.
    function _readyRecovery(address to) internal returns (uint256 readyAt) {
        vm.prank(alice);
        guild.setGuardians(gs);
        _approve(1, to);
        _approve(2, to);
        (, readyAt) = guild.recoveryOf(alice);
        vm.warp(readyAt);
    }

    function _range(uint256 from, uint256 to) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](to - from + 1);
        for (uint256 i; i < ids.length; ++i) {
            ids[i] = from + i;
        }
    }

    function _batch(address by, uint256[] memory ids) internal {
        vm.prank(by);
        guild.executeBadgeRecoveryBatch(alice, ids);
    }

    function _execute(address by, uint256[] memory ids) internal {
        vm.prank(by);
        guild.executeBadgeRecovery(alice, ids);
    }

    /// @dev What is left of the Sepolia cap for execution once the 21,000 base and the calldata are paid.
    function _executionGasUnderCap(bytes memory data) internal pure returns (uint256) {
        uint256 intrinsic = 21_000;
        for (uint256 i; i < data.length; ++i) {
            intrinsic += data[i] == 0 ? 4 : 16;
        }
        return TX_GAS_CAP - intrinsic;
    }

    /// @dev Sends `data` from `by` as one Sepolia transaction would: cold storage, capped gas.
    function _sendUnderCap(address by, bytes memory data) internal returns (bool ok) {
        uint256 gasLimit = _executionGasUnderCap(data);
        vm.cool(address(guild));
        vm.prank(by);
        (ok,) = address(guild).call{gas: gasLimit}(data);
    }

    // AUD-1 ---------------------------------------------------------------------------------------

    function test_AUD1_Kept_OneExecutionCannotMoveThreeThousandBadgesUnderTheSepoliaCap() public {
        _mint(3000);
        _readyRecovery(x);

        bytes memory all = abi.encodeCall(guild.executeBadgeRecovery, (alice, _range(1, 3000)));
        assertFalse(_sendUnderCap(x, all));
        assertFalse(_sendUnderCap(x, abi.encodeCall(guild.executeBadgeRecoveryBatch, (alice, _range(1, 3000)))));

        // Nothing moved and the recovery is not spent.
        assertEq(guild.balanceOf(alice), 3000);
        assertEq(guild.epoch(alice), 1);
        (address to,) = guild.recoveryOf(alice);
        assertEq(to, x);
    }

    function test_AUD1_Fixed_ThreeListsUnderTheCapMoveThreeThousandBadgesOnOneQuorum() public {
        _mint(3000);
        uint256 readyAt = _readyRecovery(x);

        assertTrue(_sendUnderCap(x, abi.encodeCall(guild.executeBadgeRecoveryBatch, (alice, _range(1, 1000)))));
        assertEq(guild.balanceOf(alice), 2000);
        assertEq(guild.epoch(alice), 1);

        assertTrue(_sendUnderCap(x, abi.encodeCall(guild.executeBadgeRecoveryBatch, (alice, _range(1001, 2000)))));
        assertEq(guild.balanceOf(alice), 1000);
        (address to, uint256 ready) = guild.recoveryOf(alice);
        assertEq(to, x);
        assertEq(ready, readyAt);

        // No guardian acted again and no further 2 days passed.
        assertEq(vm.getBlockTimestamp(), readyAt);
        assertTrue(_sendUnderCap(x, abi.encodeCall(guild.executeBadgeRecovery, (alice, _range(2001, 3000)))));

        assertEq(guild.balanceOf(alice), 0);
        assertEq(guild.balanceOf(x), 3000);
        assertEq(guild.ownerOf(1), x);
        assertEq(guild.ownerOf(3000), x);
        assertEq(guild.epoch(alice), 2);
        (to, ready) = guild.recoveryOf(alice);
        assertEq(to, address(0));
        assertEq(ready, 0);
    }

    function test_AUD1_Kept_ExecuteStillEndsTheRecovery() public {
        _mint(3);
        _readyRecovery(x);

        vm.expectEmit(true, true, true, true, address(guild));
        emit GuildCaspr12K.RecoveryExecuted(alice, x, 2, _range(1, 1));
        _execute(x, _range(1, 1));
        assertEq(guild.epoch(alice), 2);

        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        _execute(x, _range(2, 3));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        _batch(x, _range(2, 3));
        assertEq(guild.balanceOf(alice), 2);
    }

    function test_AUD1_Fixed_BatchLeavesTheRecoveryStandingAndEmits() public {
        _mint(3);
        uint256 readyAt = _readyRecovery(x);

        vm.expectEmit(true, true, true, true, address(guild));
        emit GuildCaspr12K.RecoveryBatchExecuted(alice, x, 1, _range(1, 2));
        _batch(x, _range(1, 2));

        assertEq(guild.ownerOf(1), x);
        assertEq(guild.ownerOf(2), x);
        assertEq(guild.ownerOf(3), alice);
        assertEq(guild.epoch(alice), 1);
        (address to, uint256 ready) = guild.recoveryOf(alice);
        assertEq(to, x);
        assertEq(ready, readyAt);

        // The final call takes the rest and ends it: the epoch rises once for the whole recovery.
        vm.expectEmit(true, true, true, true, address(guild));
        emit GuildCaspr12K.RecoveryExecuted(alice, x, 2, _range(3, 3));
        _execute(x, _range(3, 3));
        assertEq(guild.balanceOf(x), 3);
        assertEq(guild.epoch(alice), 2);
    }

    function test_AUD1_Batch_NeedsAScheduledRecovery() public {
        _mint(1);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        _batch(x, _range(1, 1));

        // One approval of two is no recovery either.
        vm.prank(alice);
        guild.setGuardians(gs);
        _approve(1, x);
        vm.warp(vm.getBlockTimestamp() + 30 days);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        _batch(x, _range(1, 1));
        assertEq(guild.ownerOf(1), alice);
    }

    function test_AUD1_Batch_OnlyTheApprovedNewWallet() public {
        _mint(1);
        _readyRecovery(x);

        address[5] memory others = [alice, mallory, gs[0], gs[1], y];
        for (uint256 i; i < others.length; ++i) {
            vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, others[i], x));
            _batch(others[i], _range(1, 1));
        }
        assertEq(guild.ownerOf(1), alice);
    }

    function test_AUD1_Batch_OneSecondBeforeTheTimelockReverts_AtTwoDaysMoves() public {
        _mint(1);
        uint256 readyAt = _readyRecovery(x);
        assertEq(readyAt, vm.getBlockTimestamp());

        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, readyAt));
        _batch(x, _range(1, 1));

        vm.warp(readyAt);
        _batch(x, _range(1, 1));
        assertEq(guild.ownerOf(1), x);
    }

    function test_AUD1_Batch_EmptyListReverts() public {
        _mint(1);
        _readyRecovery(x);
        vm.expectRevert(GuildCaspr12K.EmptyTokenList.selector);
        _batch(x, new uint256[](0));
    }

    function test_AUD1_Batch_BadgeThatIsNotTheWalletsRevertsTheWholeList() public {
        _mint(2);
        vm.prank(mallory);
        uint256 foreign = guild.mintProofHouse();
        _readyRecovery(x);

        uint256[] memory ids = new uint256[](3);
        (ids[0], ids[1], ids[2]) = (1, foreign, 2);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, alice, foreign, mallory));
        _batch(x, ids);

        // A repeated id is no longer the wallet's the second time.
        (ids[0], ids[1], ids[2]) = (1, 2, 1);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, alice, 1, x));
        _batch(x, ids);

        ids[2] = 4;
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 4));
        _batch(x, ids);

        assertEq(guild.balanceOf(alice), 2);
        assertEq(guild.ownerOf(foreign), mallory);
    }

    function test_AUD1_Batch_TheWalletCanCancelBetweenLists() public {
        _mint(3);
        _readyRecovery(x);
        _batch(x, _range(1, 1));

        vm.prank(alice);
        guild.cancelRecovery();
        assertEq(guild.epoch(alice), 2);

        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        _batch(x, _range(2, 2));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        _execute(x, _range(2, 3));
        assertEq(guild.balanceOf(alice), 2);
    }

    function test_AUD1_Batch_NewGuardiansEndTheStandingRecovery() public {
        _mint(2);
        _readyRecovery(x);
        _batch(x, _range(1, 1));

        vm.prank(alice);
        guild.setGuardians([makeAddr("h1"), makeAddr("h2"), makeAddr("h3")]);

        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        _batch(x, _range(2, 2));
        assertEq(guild.ownerOf(2), alice);
    }

    function test_AUD1_Batch_OneGuardianCannotRedirectTwoFreshApprovalsCanWithAFreshTimelock() public {
        _mint(3);
        uint256 readyAt = _readyRecovery(x);
        _batch(x, _range(1, 1));

        // One guardian alone changes nothing.
        _approve(3, y);
        (address to, uint256 ready) = guild.recoveryOf(alice);
        assertEq(to, x);
        assertEq(ready, readyAt);
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, y, x));
        _batch(y, _range(2, 2));

        // A second fresh approval replaces the standing recovery, as it does before any execution.
        _approve(1, y);
        (to, ready) = guild.recoveryOf(alice);
        assertEq(to, y);
        assertEq(ready, vm.getBlockTimestamp() + 2 days);
        assertEq(guild.epoch(alice), 1);

        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotNewWallet.selector, x, y));
        _batch(x, _range(2, 2));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.RecoveryNotReady.selector, ready));
        _batch(y, _range(2, 2));

        vm.warp(ready);
        _batch(y, _range(2, 2));
        _execute(y, _range(3, 3));
        assertEq(guild.ownerOf(1), x);
        assertEq(guild.ownerOf(2), y);
        assertEq(guild.ownerOf(3), y);
        assertEq(guild.epoch(alice), 2);
    }

    function test_AUD1_Batch_KeepsLocksAnchorCountsWeightsDidAndLabel_ClearsTokenApprovals() public {
        ClosedAnchor anchor = new ClosedAnchor();
        vm.startPrank(alice);
        uint256 plain = guild.mintProofHouse();
        uint256 badge = guild.mintProofHouse();
        uint256 bridge = guild.mintAtprotoBridge(DID_A);
        guild.approve(mallory, plain);
        guild.lockAsBadge(badge);
        guild.lockToExternalBadge(bridge, address(anchor));
        guild.setSwornTileLabel(bridge, keccak256("label"));
        vm.stopPrank();
        uint256 weight = guild.activeWeightWad(badge);
        _readyRecovery(x);

        uint256[] memory ids = new uint256[](3);
        (ids[0], ids[1], ids[2]) = (plain, badge, bridge);
        _batch(x, ids);

        assertEq(guild.balanceOf(x), 3);
        assertEq(guild.balanceOf(alice), 0);
        assertEq(uint8(guild.lockStateOf(plain)), uint8(GuildCaspr12K.LockState.UNLOCKED));
        assertEq(uint8(guild.lockStateOf(badge)), uint8(GuildCaspr12K.LockState.HOLDER_BADGE));
        assertEq(uint8(guild.lockStateOf(bridge)), uint8(GuildCaspr12K.LockState.EXTERNAL_LOCKED));
        assertEq(guild.externalAnchorOf(bridge), address(anchor));
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), 1);
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.ATPROTO_BRIDGE), 1);
        assertEq(guild.activeWeightWad(badge), weight);
        assertEq(guild.activeWeightWad(bridge), weight);
        assertEq(guild.atDidOf(bridge), DID_A);
        assertEq(guild.tokenIdOfDid(DID_A), bridge);
        assertEq(guild.tileLabelOf(bridge), keccak256("label"));
        assertEq(guild.getApproved(plain), address(0));

        // Locked badges stay locked for their new owner, and the old approval moves nothing.
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.BadgeLocked.selector, badge));
        vm.prank(x);
        guild.transferFrom(x, y, badge);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, mallory, plain));
        vm.prank(mallory);
        guild.transferFrom(x, mallory, plain);
    }

    function test_AUD1_Batch_StandingRecoveryCoversBadgesAcquiredLater_UntilTheWalletCancels() public {
        _mint(1);
        _readyRecovery(x);
        _batch(x, _range(1, 1));

        uint256 later = _mint(1);
        _batch(x, _range(later, later));
        assertEq(guild.ownerOf(later), x);

        uint256 afterCancel = _mint(1);
        vm.prank(alice);
        guild.cancelRecovery();
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NoRecovery.selector, alice));
        _batch(x, _range(afterCancel, afterCancel));
        assertEq(guild.ownerOf(afterCancel), alice);
    }

    /// forge-config: default.fuzz.runs = 128
    function testFuzz_AUD1_AnySplitMovesEveryBadgeAndRaisesTheEpochOnce(uint8 countSeed, uint8 sizeSeed) public {
        uint256 count = bound(countSeed, 1, 48);
        uint256 size = bound(sizeSeed, 1, count);
        _mint(count);
        vm.startPrank(alice);
        for (uint256 id = 1; id <= count; id += 3) {
            guild.lockAsBadge(id);
        }
        vm.stopPrank();
        uint256 lockedCount = guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE);
        _readyRecovery(x);

        uint256 next = 1;
        while (count - next + 1 > size) {
            _batch(x, _range(next, next + size - 1));
            next += size;
            assertEq(guild.epoch(alice), 1);
            assertEq(guild.balanceOf(alice), count - next + 1);
        }
        _execute(x, _range(next, count));

        assertEq(guild.epoch(alice), 2);
        assertEq(guild.balanceOf(alice), 0);
        assertEq(guild.balanceOf(x), count);
        assertEq(guild.cohortLockedCount(GuildCaspr12K.Cohort.PROOF_HOUSE), lockedCount);
        for (uint256 id = 1; id <= count; ++id) {
            assertEq(guild.ownerOf(id), x);
            assertEq(guild.locked(id), id % 3 == 1);
        }
        (address to, uint256 ready) = guild.recoveryOf(alice);
        assertEq(to, address(0));
        assertEq(ready, 0);
    }

    // AUD-2 ---------------------------------------------------------------------------------------

    /// @dev With `bytecode_hash = "none"` solc ends the code with a164 "solc" 43 and its three version bytes.
    function test_AUD2_Fixed_BothContractsAreBuiltWithSolc0826() public view {
        bytes12 solc0826 = hex"a164736f6c634300081a000a";
        assertEq(_last12(address(guild).code), solc0826);
        assertEq(_last12(address(hook).code), solc0826);
        assertEq(_last12(type(GuildCaspr12K).creationCode), solc0826);
        assertEq(_last12(type(SepoliaMockScoreboardHook).creationCode), solc0826);
    }

    function _last12(bytes memory code) internal pure returns (bytes12 tail) {
        assertGe(code.length, 12);
        for (uint256 i; i < 12; ++i) {
            tail |= bytes12(code[code.length - 12 + i]) >> (8 * i);
        }
    }
}
