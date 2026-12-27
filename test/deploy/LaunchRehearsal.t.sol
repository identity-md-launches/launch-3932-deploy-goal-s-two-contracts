// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {GuildCaspr12K} from "../../src/GuildCaspr12K.sol";
import {SepoliaMockScoreboardHook} from "../../src/SepoliaMockScoreboardHook.sol";

/// @dev Stands in for the launch factory: creates every contract in one call, with no ETH and no
///      call after creation.
contract RehearsalFactory {
    function deployAll(bytes[] memory codes, bytes32[] memory salts) external returns (address[] memory deployed) {
        deployed = new address[](codes.length);
        for (uint256 i; i < codes.length; ++i) {
            bytes memory code = codes[i];
            bytes32 salt = salts[i];
            address created;
            assembly ("memory-safe") {
                created := create2(0, add(code, 32), mload(code), salt)
            }
            require(created != address(0), "constructor failed");
            deployed[i] = created;
        }
    }

    function predict(bytes memory code, bytes32 salt) external view returns (address) {
        return
            address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, keccak256(code))))));
    }
}

/// @notice Rehearses the contracts-only launch: the mock hook first, then the collection with the hook
///         by reference and the authority the brief names, both created by a factory in one transaction.
contract LaunchRehearsalTest is Test {
    address internal constant AUTHORITY = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint256 internal constant SEPOLIA_CHAIN_ID = 11_155_111;

    RehearsalFactory internal factory;
    SepoliaMockScoreboardHook internal hook;
    GuildCaspr12K internal guild;

    function setUp() public {
        vm.chainId(SEPOLIA_CHAIN_ID);
        factory = new RehearsalFactory();

        bytes[] memory codes = new bytes[](2);
        bytes32[] memory salts = new bytes32[](2);
        (salts[0], salts[1]) = (keccak256("hook"), keccak256("guild"));
        codes[0] = type(SepoliaMockScoreboardHook).creationCode;
        // The hook's address is known before it exists, as `$contract:SepoliaMockScoreboardHook` is.
        address predictedHook = factory.predict(codes[0], salts[0]);
        assertEq(predictedHook.code.length, 0);
        codes[1] = bytes.concat(type(GuildCaspr12K).creationCode, abi.encode(predictedHook, AUTHORITY));

        address[] memory deployed = factory.deployAll(codes, salts);
        assertEq(deployed[0], predictedHook);
        hook = SepoliaMockScoreboardHook(deployed[0]);
        guild = GuildCaspr12K(deployed[1]);
    }

    function test_CollectionReadsBackTheDeployedHookAndTheNamedAuthority() public view {
        assertEq(address(guild.scoreboardHook()), address(hook));
        assertEq(guild.authority(), AUTHORITY);
        assertEq(guild.name(), "CASPr Guild Badges");
        assertEq(guild.symbol(), "CASPR");
        assertEq(guild.totalSupply(), 0);
    }

    function test_FixedNumbersAreTheTrunks() public view {
        assertEq(guild.COHORT_CAP(), 3000);
        assertEq(guild.IMD_BUCKET_BPS(), 200);
        assertEq(guild.CORE_BUCKET_BPS(), 9800);
        assertEq(guild.RECOVERY_QUORUM(), 2);
        assertEq(guild.RECOVERY_DELAY(), 2 days);
    }

    function test_TheFactoryHoldsNoPowerAndNoEth() public {
        // The factory created both, and it is neither the authority nor qualified for anything.
        assertTrue(guild.authority() != address(factory));
        vm.expectRevert(abi.encodeWithSelector(GuildCaspr12K.NotAuthority.selector, address(factory)));
        vm.prank(address(factory));
        guild.mintImdExclusive(address(this));
        assertFalse(hook.isQualifiedTopScorer(address(factory)));
        assertEq(address(guild).balance, 0);
        assertEq(address(hook).balance, 0);

        // Neither contract has an owner to hand over.
        (bool ok,) = address(guild).staticcall(abi.encodeWithSignature("owner()"));
        assertFalse(ok);
        (ok,) = address(hook).staticcall(abi.encodeWithSignature("owner()"));
        assertFalse(ok);
    }

    function test_BothConstructorsAreNonpayable() public {
        vm.deal(address(this), 2 ether);
        bytes memory hookCode = type(SepoliaMockScoreboardHook).creationCode;
        bytes memory guildCode = bytes.concat(type(GuildCaspr12K).creationCode, abi.encode(address(hook), AUTHORITY));
        address created;
        assembly ("memory-safe") {
            created := create(1, add(hookCode, 32), mload(hookCode))
        }
        assertEq(created, address(0));
        assembly ("memory-safe") {
            created := create(1, add(guildCode, 32), mload(guildCode))
        }
        assertEq(created, address(0));
    }

    function test_DeployedWiringWorksOnFirstUse() public {
        address player = makeAddr("player");
        vm.startPrank(player);
        hook.postMockScore(7);
        assertEq(guild.mintGameLeader(), 1);
        vm.stopPrank();
        vm.prank(AUTHORITY);
        assertEq(guild.mintImdExclusive(player), 2);
        assertEq(guild.balanceOf(player), 2);
    }

    /// @dev The launch floor's scan: runtime present, within EIP-170, and no reachable DELEGATECALL,
    ///      CALLCODE or SELFDESTRUCT.
    function test_RuntimesAreBoundedAndHaveNoForbiddenOpcode() public view {
        address[2] memory applications = [address(hook), address(guild)];
        for (uint256 i; i < applications.length; ++i) {
            bytes memory code = applications[i].code;
            assertGt(code.length, 0);
            assertLe(code.length, 24_576);
            bool reachable = true;
            for (uint256 j; j < code.length; ++j) {
                uint8 op = uint8(code[j]);
                if (op == 0x5b) reachable = true;
                if (op >= 0x60 && op <= 0x7f) {
                    j += op - 0x5f;
                    continue;
                }
                if (reachable) assertTrue(op != 0xf4 && op != 0xf2 && op != 0xff);
                if (op == 0x00 || op == 0x56 || op == 0xf3 || op == 0xfd || op == 0xfe || op == 0xff) {
                    reachable = false;
                }
            }
        }
    }
}
