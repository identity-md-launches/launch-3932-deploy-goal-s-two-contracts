// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IScoreboardHook} from "./interfaces/IScoreboardHook.sol";

/// @title SepoliaMockScoreboardHook
/// @notice TESTNET ONLY stand-in for the real scoreboard. Any wallet posts a mock score for itself,
///         whatever its value, and is qualified from then on. No score is verified.
/// @dev No owner, no admin, no way to post for another wallet and no way to lose qualification.
contract SepoliaMockScoreboardHook is IScoreboardHook {
    /// @notice Emitted on every posted score.
    event MockScorePosted(address indexed account, uint256 score);

    /// @notice The last score each wallet posted.
    mapping(address account => uint256 score) public mockScoreOf;

    /// @inheritdoc IScoreboardHook
    mapping(address account => bool qualified) public isQualifiedTopScorer;

    /// @notice Post a mock score for the calling wallet and qualify it permanently.
    function postMockScore(uint256 score) external {
        mockScoreOf[msg.sender] = score;
        isQualifiedTopScorer[msg.sender] = true;
        emit MockScorePosted(msg.sender, score);
    }
}
