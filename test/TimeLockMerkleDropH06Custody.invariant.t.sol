// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TimeLockMerkleDropH06} from "../src/TimeLockMerkleDropH06.sol";
import {DropFixture} from "./utils/DropFixture.sol";

uint256 constant ACTOR_COUNT = 3;
uint256 constant INDEX_COUNT = 6;

/// @dev Each account starts with a fixed budget and can deposit again after
/// receiving a sweep. No new ETH is introduced during a sequence.
contract CustodyHandler is DropFixture {
    uint256 public constant STARTING_BALANCE = 10 ether;
    address payable[ACTOR_COUNT] public actors;
    mapping(address => uint256) public expectedBalance;
    uint256 public expectedVault;

    // Sample both sides of word boundaries, including the last bitmap word.
    uint256[INDEX_COUNT] public indexes = [0, 1, 255, 256, type(uint256).max - 1, type(uint256).max];
    mapping(uint256 => address) public firstCaller;
    mapping(uint256 => bytes32) public firstLeaf;
    mapping(uint256 => uint256) public firstTime;

    constructor(TimeLockMerkleDropH06 vault, bytes32[] memory tree) {
        drop = vault;
        leaves = tree;
        for (uint256 i; i < actors.length; ++i) {
            actors[i] = payable(_account(i));
            expectedBalance[actors[i]] = STARTING_BALANCE;
            vm.deal(actors[i], STARTING_BALANCE);
        }
    }

    /// @dev Move forward through both edges, always visiting the last claim second.
    function advance(uint256 step) external {
        uint256 time = block.timestamp;
        if (time == UNLOCK_AT - 1 || time == EXPIRES_AT - 1) {
            vm.warp(time + 1);
        } else {
            uint256 next = time + bound(step, 3 hours, 9 hours);
            vm.warp(time < EXPIRES_AT && next >= EXPIRES_AT ? EXPIRES_AT - 1 : next);
        }
    }

    function fund(uint8 who, uint256 amount) external {
        address sender = actors[who % actors.length];
        amount = bound(amount, 0, expectedBalance[sender]);
        vm.prank(sender);
        (bool ok,) = address(drop).call{value: amount}("");
        assertTrue(ok, "funding failed");
        expectedBalance[sender] -= amount;
        expectedVault += amount;
    }

    /// @dev Three kinds of claim: a leaf with its proof, a leaf that is not in the tree, and the public root with
    /// no proof, which verifies in the view and must still be refused.
    function claim(uint8 who, uint8 position, uint8 leafPosition, uint8 kind) external {
        address sender = actors[who % actors.length];
        uint256 index = indexes[position % indexes.length];
        bytes32 leaf = leaves[leafPosition % LEAF_COUNT];
        bytes32[] memory proof = _proof(leafPosition % LEAF_COUNT);
        kind %= 3;
        if (kind == 1) leaf = ~leaf;
        if (kind == 2) (leaf, proof) = (drop.MERKLE_ROOT(), new bytes32[](0));
        bytes4 failure;
        if (block.timestamp < UNLOCK_AT) failure = TimeLockMerkleDropH06.NotYetUnlocked.selector;
        else if (block.timestamp >= EXPIRES_AT) failure = TimeLockMerkleDropH06.DropExpired.selector;
        else if (firstCaller[index] != address(0)) failure = TimeLockMerkleDropH06.AlreadyClaimed.selector;
        else if (kind != 0) failure = TimeLockMerkleDropH06.InvalidProof.selector;

        if (failure != bytes4(0)) vm.expectRevert(failure);
        vm.prank(sender);
        drop.claim(index, leaf, proof);
        if (failure == bytes4(0)) {
            firstCaller[index] = sender;
            firstLeaf[index] = leaf;
            firstTime[index] = block.timestamp;
        }
    }

    function sweep(uint8 who) external {
        address payable recipient = actors[who % actors.length];
        if (block.timestamp < EXPIRES_AT) vm.expectRevert(TimeLockMerkleDropH06.NotYetExpired.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(recipient);
        if (block.timestamp >= EXPIRES_AT) {
            expectedBalance[recipient] += expectedVault;
            expectedVault = 0;
        }
    }

    function rejectedSweep(uint8 who, bool asOwner) external {
        if (asOwner) {
            // This handler has no payable receiver. A failed transfer must roll back fully.
            vm.expectRevert(
                block.timestamp < EXPIRES_AT
                    ? TimeLockMerkleDropH06.NotYetExpired.selector
                    : TimeLockMerkleDropH06.SweepFailed.selector
            );
            vm.prank(LAUNCH_OWNER);
            drop.sweepAfterExpiry(payable(address(this)));
        } else {
            address payable stranger = actors[who % actors.length];
            vm.expectRevert(TimeLockMerkleDropH06.NotOwner.selector);
            vm.prank(stranger, LAUNCH_OWNER);
            drop.sweepAfterExpiry(stranger);
        }
    }
}

/// @dev Runs on the production runtime with only the root constant replaced (see `DropFixture`), so that real
/// leaves can be claimed.
/// forge-config: default.invariant.runs = 128
contract TimeLockMerkleDropH06CustodyTest is DropFixture {
    CustodyHandler private handler;

    function setUp() public {
        vm.warp(UNLOCK_AT - 1);
        _setUpFixture();
        handler = new CustodyHandler(drop, leaves);
        bytes4[] memory actions = new bytes4[](5);
        actions[0] = CustodyHandler.advance.selector;
        actions[1] = CustodyHandler.fund.selector;
        actions[2] = CustodyHandler.claim.selector;
        actions[3] = CustodyHandler.sweep.selector;
        actions[4] = CustodyHandler.rejectedSweep.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: actions}));
        targetContract(address(handler));
    }

    function invariant_everyWeiIsAtTheExpectedAddress() public view {
        uint256 total = address(drop).balance;
        assertEq(total, handler.expectedVault(), "vault balance");
        for (uint256 i; i < ACTOR_COUNT; ++i) {
            address actor = handler.actors(i);
            assertEq(actor.balance, handler.expectedBalance(actor), "actor balance");
            total += actor.balance;
        }
        assertEq(total, ACTOR_COUNT * handler.STARTING_BALANCE(), "ETH conservation");
        assertEq(drop.totalSupply(), 0);
    }

    function invariant_bitmapAndRecordsMatchFirstSuccessfulClaims() public view {
        assertEq(drop.isWindowOpen(), block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT);
        for (uint256 i; i < INDEX_COUNT; ++i) {
            uint256 index = handler.indexes(i);
            address first = handler.firstCaller(index);
            (address claimant, bytes32 leaf, uint64 time) = drop.claimRecord(index);
            assertEq(drop.isClaimed(index), first != address(0));
            assertEq(claimant, first);
            assertEq(leaf, handler.firstLeaf(index));
            assertEq(time, handler.firstTime(index));
        }
    }

    /// @dev Even a sequence ending in a refused payment must leave the entire balance recoverable.
    function afterInvariant() public {
        if (block.timestamp < EXPIRES_AT) vm.warp(EXPIRES_AT);
        handler.sweep(0);
        assertEq(address(drop).balance, 0);
        invariant_everyWeiIsAtTheExpectedAddress();
        invariant_bitmapAndRecordsMatchFirstSuccessfulClaims();
    }
}
