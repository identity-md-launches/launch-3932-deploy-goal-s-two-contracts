// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {DeploySepolia} from "script/DeploySepolia.s.sol";
import {GuildCaspr12K as Guild} from "src/GuildCaspr12K.sol";
import {SepoliaMockScoreboardHook} from "src/SepoliaMockScoreboardHook.sol";

contract SepoliaBoundaryTest is Test {
    address private constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    string private constant DID = "did:plc:abcdefghijklmnopqrstuvwx";
    address private player = makeAddr("player");
    DeploySepolia private deployer;

    function setUp() public {
        vm.chainId(11_155_111);
        deployer = new DeploySepolia();
    }

    /// @dev Trace the project's own deployment function. Checking only its two
    /// return values would miss additional creations inside either constructor.
    function test_onlyTwoCreationsWithExactInitCodeAndNoFollowUpCalls() public {
        assertEq(deployer.SEPOLIA_CHAIN_ID(), block.chainid);
        uint256 nonce = vm.getNonce(address(deployer));
        vm.startStateDiffRecording();
        (SepoliaMockScoreboardHook hook, Guild guild) = deployer.deploy();
        VmSafe.AccountAccess[] memory trace = vm.stopAndReturnStateDiff();

        assertEq(address(hook), vm.computeCreateAddress(address(deployer), nonce));
        assertEq(address(guild), vm.computeCreateAddress(address(deployer), nonce + 1));
        uint256 created;
        for (uint256 i; i < trace.length; ++i) {
            VmSafe.AccountAccess memory step = trace[i];
            if (step.kind == VmSafe.AccountAccessKind.Resume) continue;
            if (
                step.kind == VmSafe.AccountAccessKind.Call && step.account == address(deployer)
                    && step.accessor == address(this)
            ) continue;
            assertEq(uint8(step.kind), uint8(VmSafe.AccountAccessKind.Create), "unexpected deployment interaction");
            assertEq(step.accessor, address(deployer));
            assertFalse(step.reverted);
            assertEq(step.value, 0);
            assertGt(step.account.code.length, 0);
            assertEq(step.account.balance, 0);
            if (created == 0) {
                assertEq(step.account, address(hook));
                assertEq(step.data, type(SepoliaMockScoreboardHook).creationCode);
            } else {
                assertEq(step.account, address(guild));
                assertEq(step.data, bytes.concat(type(Guild).creationCode, abi.encode(address(hook), AUTHORITY)));
            }
            ++created;
        }
        assertEq(created, 2);
        assertEq(address(guild.scoreboardHook()), address(hook));
        assertEq(guild.authority(), AUTHORITY);
        assertEq(guild.totalSupply(), 0);
    }

    function _rejectWei(address from, address target, bytes memory data) private {
        vm.deal(from, 1 wei);
        vm.prank(from);
        (bool success,) = target.call{value: 1 wei}(data);
        assertFalse(success, "accepted ETH");
        assertEq(from.balance, 1 wei);
        assertEq(target.balance, 0);
    }

    function test_bothRejectEthAndAllFourMintsRequireZeroValue() public {
        (SepoliaMockScoreboardHook hook, Guild guild) = deployer.deploy();
        _rejectWei(player, address(hook), "");
        _rejectWei(player, address(guild), "");
        _rejectWei(player, address(hook), abi.encodeCall(hook.postMockScore, (type(uint256).max)));
        assertFalse(hook.isQualifiedTopScorer(player));
        assertEq(hook.mockScoreOf(player), 0);
        vm.prank(player);
        hook.postMockScore(type(uint256).max);
        assertEq(hook.mockScoreOf(player), type(uint256).max);

        _rejectWei(AUTHORITY, address(guild), abi.encodeCall(guild.mintImdExclusive, (player)));
        _rejectWei(player, address(guild), abi.encodeCall(guild.mintProofHouse, ()));
        _rejectWei(player, address(guild), abi.encodeCall(guild.mintGameLeader, ()));
        _rejectWei(player, address(guild), abi.encodeCall(guild.mintAtprotoBridge, (DID)));
        assertEq(guild.totalSupply(), 0);
        assertFalse(guild.hasMintedGameLeader(player));
        assertEq(guild.tokenIdOfDid(DID), 0);

        vm.prank(AUTHORITY);
        assertEq(guild.mintImdExclusive(player), 1);
        vm.startPrank(player);
        assertEq(guild.mintProofHouse(), 2);
        assertEq(guild.mintGameLeader(), 3);
        assertEq(guild.mintAtprotoBridge(DID), 4);
        vm.stopPrank();
        assertEq(guild.balanceOf(player), 4);
        for (uint256 i; i < 4; ++i) {
            assertEq(guild.cohortMinted(Guild.Cohort(i)), 1);
            assertEq(uint256(guild.cohortOf(i + 1)), i);
        }
        assertEq(address(guild).balance, 0);
        assertEq(address(hook).balance, 0);
    }

    function test_neitherCreatorNorAuthorityCanManageRecipientsBadge() public {
        (SepoliaMockScoreboardHook hook, Guild guild) = deployer.deploy();
        vm.prank(AUTHORITY);
        uint256 id = guild.mintImdExclusive(player);

        address[2] memory callers = [address(deployer), AUTHORITY];
        for (uint256 i; i < callers.length; ++i) {
            address caller = callers[i];
            vm.startPrank(caller);
            vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InvalidApprover.selector, caller));
            guild.approve(caller, id);
            vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, caller, id));
            guild.transferFrom(player, caller, id);
            vm.expectRevert(abi.encodeWithSelector(Guild.NotBadgeOwner.selector, id, caller));
            guild.setSwornTileLabel(id, keccak256("replacement"));
            vm.expectRevert(abi.encodeWithSelector(Guild.NotGuardian.selector, player, caller));
            guild.initiateOrApproveRecovery(player, caller);
            vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, caller));
            guild.mintGameLeader();
            vm.stopPrank();
        }
        assertEq(guild.ownerOf(id), player);
        assertEq(guild.getApproved(id), address(0));
        assertEq(guild.tileLabelOf(id), bytes32(0));
        assertEq(guild.totalSupply(), 1);
        assertEq(address(guild.scoreboardHook()), address(hook));
        assertEq(guild.authority(), AUTHORITY);
    }

    /// @dev The authority is deliberately one of the three guardians here.
    /// Its vote has the same weight as any other guardian's vote.
    function testFuzz_leaderMintHistoryAndScoresStayWithTheMinterAfterRecovery(
        uint256 score,
        uint256 newScore,
        uint256 gap,
        bool batch
    ) public {
        (SepoliaMockScoreboardHook hook, Guild guild) = deployer.deploy();
        address successor = makeAddr("successor");
        address second = makeAddr("second guardian");
        address third = makeAddr("third guardian");
        address operator = makeAddr("player operator");
        uint256[] memory ids = new uint256[](1);
        vm.startPrank(player);
        hook.postMockScore(score);
        ids[0] = guild.mintGameLeader();
        guild.setApprovalForAll(operator, true);
        guild.setGuardians([AUTHORITY, second, third]);
        vm.stopPrank();

        vm.prank(AUTHORITY);
        guild.initiateOrApproveRecovery(player, successor);
        vm.warp(vm.getBlockTimestamp() + bound(gap, 2 days, 365 days));
        vm.expectRevert(abi.encodeWithSelector(Guild.NoRecovery.selector, player));
        vm.prank(successor);
        guild.executeBadgeRecovery(player, ids);

        vm.prank(second);
        guild.initiateOrApproveRecovery(player, successor);
        uint256 readyAt = vm.getBlockTimestamp() + 2 days;
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(Guild.RecoveryNotReady.selector, readyAt));
        vm.prank(successor);
        guild.executeBadgeRecoveryBatch(player, ids);
        vm.warp(readyAt);
        vm.prank(successor);
        if (batch) guild.executeBadgeRecoveryBatch(player, ids);
        else guild.executeBadgeRecovery(player, ids);

        assertEq(guild.ownerOf(ids[0]), successor);
        assertEq(guild.epoch(player), batch ? 1 : 2);
        assertTrue(guild.isApprovedForAll(player, operator));
        assertFalse(guild.isApprovedForAll(successor, operator));
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721InsufficientApproval.selector, operator, ids[0]));
        vm.prank(operator);
        guild.transferFrom(successor, operator, ids[0]);

        assertTrue(hook.isQualifiedTopScorer(player));
        assertTrue(guild.hasMintedGameLeader(player));
        assertEq(hook.mockScoreOf(player), score);
        assertFalse(hook.isQualifiedTopScorer(successor));
        assertFalse(guild.hasMintedGameLeader(successor));
        assertEq(hook.mockScoreOf(successor), 0);
        vm.startPrank(player);
        hook.postMockScore(newScore);
        vm.expectRevert(abi.encodeWithSelector(Guild.AlreadyMintedGameLeader.selector, player));
        guild.mintGameLeader();
        vm.stopPrank();
        vm.startPrank(successor);
        vm.expectRevert(abi.encodeWithSelector(Guild.NotQualified.selector, successor));
        guild.mintGameLeader();
        hook.postMockScore(0);
        assertEq(guild.mintGameLeader(), 2);
        vm.stopPrank();
        assertEq(guild.balanceOf(successor), 2);
        assertEq(guild.balanceOf(player), 0);
        assertEq(guild.cohortMinted(Guild.Cohort.GAME_LEADERS), 2);
    }
}
