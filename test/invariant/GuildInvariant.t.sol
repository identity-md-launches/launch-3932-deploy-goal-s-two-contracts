// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GuildCaspr12K as Guild} from "../../src/GuildCaspr12K.sol";
import {SepoliaMockScoreboardHook} from "../../src/SepoliaMockScoreboardHook.sol";
import {GuildHandler, bridgeDid} from "./GuildHandler.sol";

contract GuildInvariantTest is Test {
    address internal constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    Guild internal guild;
    SepoliaMockScoreboardHook internal hook;
    GuildHandler internal handler;

    function setUp() public {
        hook = new SepoliaMockScoreboardHook();
        guild = new Guild(address(hook), AUTHORITY);
        handler = new GuildHandler(guild, hook, AUTHORITY);
        handler.checkModel();
        handler.mintProof(0);
        handler.checkModel();

        bytes4[] memory actions = new bytes4[](12);
        actions[0] = handler.mintImd.selector;
        actions[1] = handler.mintProof.selector;
        actions[2] = handler.mintLeader.selector;
        actions[3] = handler.mintBridge.selector;
        actions[4] = handler.lockHolder.selector;
        actions[5] = handler.lockExternal.selector;
        actions[6] = handler.unlock.selector;
        actions[7] = handler.transfer.selector;
        actions[8] = handler.setGuardians.selector;
        actions[9] = handler.recover.selector;
        actions[10] = handler.cancel.selector;
        actions[11] = handler.recoverBatch.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector(address(handler), actions));
    }

    // Check the same history for every property. Forge reports calls and reverts per selector.
    /// forge-config: default.invariant.fail-on-revert = true
    function invariant_collectionMatchesGhost() public view {
        handler.checkModel();
    }

    // A depth-64 run cannot reach the caps with single mints.
    function test_allCohortsAtCapacity() public {
        for (uint256 i = 1; i <= 3000; ++i) {
            // These independent mints span many transactions in production.
            if (i % 500 == 0) vm.resetGasMetering();
            address player = address(uint160(0x10000 + i));
            vm.prank(AUTHORITY);
            guild.mintImdExclusive(player);
            vm.startPrank(player);
            if (i > 1) guild.mintProofHouse(); // setUp minted the first one
            hook.postMockScore(i);
            guild.mintGameLeader();
            guild.mintAtprotoBridge(bridgeDid(i));
            vm.stopPrank();
        }
        address next = makeAddr("next qualified player");
        vm.prank(AUTHORITY);
        _soldOut(Guild.Cohort.IMD_EXCLUSIVE);
        guild.mintImdExclusive(next);
        vm.startPrank(next);
        _soldOut(Guild.Cohort.PROOF_HOUSE);
        guild.mintProofHouse();
        hook.postMockScore(3001);
        _soldOut(Guild.Cohort.GAME_LEADERS);
        guild.mintGameLeader();
        _soldOut(Guild.Cohort.ATPROTO_BRIDGE);
        guild.mintAtprotoBridge(bridgeDid(3001));
        vm.stopPrank();

        for (uint256 c; c < 4; ++c) {
            assertEq(guild.cohortMinted(Guild.Cohort(c)), 3000);
        }
        assertEq(guild.totalSupply(), 12000);
        assertEq(address(guild).balance, 0);
    }

    function _soldOut(Guild.Cohort cohort) internal {
        vm.expectRevert(abi.encodeWithSelector(Guild.CohortSoldOut.selector, cohort));
    }
}
