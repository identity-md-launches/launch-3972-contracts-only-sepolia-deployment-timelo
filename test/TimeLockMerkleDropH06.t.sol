// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {TimeLockMerkleDropH06} from "../src/TimeLockMerkleDropH06.sol";
import {Deploy} from "../script/Deploy.s.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @dev Stands in for the owner in the reentrancy test: it sweeps to itself and tries to sweep again on receipt.
contract ReentrantOwner {
    TimeLockMerkleDropH06 public target;
    uint256 public receiveCalls;
    bytes4 public innerRevertSelector;

    function attack(TimeLockMerkleDropH06 drop_) external {
        target = drop_;
        drop_.sweepAfterExpiry(payable(address(this)));
    }

    receive() external payable {
        ++receiveCalls;
        try target.sweepAfterExpiry(payable(address(this))) {}
        catch (bytes memory reason) {
            innerRevertSelector = bytes4(reason);
        }
    }
}

/// @dev A recipient that cannot take ETH.
contract RejectsEth {
    receive() external payable {
        revert("no thanks");
    }
}

contract TimeLockMerkleDropH06Test is DropFixture {
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );
    event Funded(address indexed from, uint256 amount);
    event Swept(address indexed to, uint256 amount);

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function setUp() public {
        _setUpFixture();
    }

    // ------------------------------------------------------------------------------------------------------------
    // Deployment parameters
    // ------------------------------------------------------------------------------------------------------------

    function test_constants_matchTheBrief() public view {
        assertEq(real.DROP_HOUR(), 6, "DROP_HOUR");
        assertEq(real.UNLOCK_AT(), 1_798_671_600, "UNLOCK_AT");
        assertEq(real.EXPIRES_AT(), 1_798_758_000, "EXPIRES_AT");
        assertEq(real.MERKLE_ROOT(), 0x1f4833418ccffecb04d8b2f5f5dece51f13f848687350ad21388c673362c11bb, "MERKLE_ROOT");
        assertEq(uint256(real.EXPIRES_AT()) - uint256(real.UNLOCK_AT()), 86_400, "window is exactly 24 hours");
        assertEq(uint256(real.UNLOCK_AT()) % 3600, 0, "unlock on the hour");
    }

    function test_metadata_isALabelNotAToken() public view {
        assertEq(real.symbol(), "TLMD06");
        assertEq(real.name(), "TimeLockMerkleDropH06");
        assertEq(real.totalSupply(), 0);
    }

    function test_owner_isTheLaunchOwnerNotTheDeployer() public view {
        assertEq(real.owner(), LAUNCH_OWNER);
        assertEq(real.OWNER(), LAUNCH_OWNER);
        assertTrue(real.owner() != address(this), "deployer must not own the drop");
    }

    function test_deployScript_deploysTheSameContract() public {
        Deploy script = new Deploy();
        TimeLockMerkleDropH06 deployed = script.deploy();
        assertEq(address(deployed).code, address(real).code);
        assertEq(deployed.owner(), LAUNCH_OWNER);
        assertTrue(deployed.owner() != address(script));
    }

    function testFuzz_constructor_neverRevertsOnTimestamp(uint256 timestamp) public {
        vm.warp(timestamp);
        TimeLockMerkleDropH06 fresh = new TimeLockMerkleDropH06();
        assertEq(fresh.MERKLE_ROOT(), REAL_ROOT);
        assertEq(fresh.totalSupply(), 0);
        assertEq(address(fresh).balance, 0);
    }

    function test_constructor_deploysBeforeDuringAndAfterTheWindow() public {
        uint256[5] memory times = [uint256(0), UNLOCK_AT - 1, UNLOCK_AT, EXPIRES_AT, type(uint256).max];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            assertGt(address(new TimeLockMerkleDropH06()).code.length, 0);
        }
    }

    function test_fixture_patchedCopyDiffersOnlyInTheRoot() public view {
        bytes memory patchedCode = address(drop).code;
        bytes memory realCode = address(real).code;
        assertEq(patchedCode.length, realCode.length);
        assertEq(_replacePush32(patchedCode, testRoot, REAL_ROOT), _replacePush32(realCode, REAL_ROOT, REAL_ROOT));
        assertEq(patchedCode, realCode, "restoring the root must give back the production runtime");

        assertEq(drop.MERKLE_ROOT(), testRoot);
        assertEq(drop.UNLOCK_AT(), UNLOCK_AT);
        assertEq(drop.EXPIRES_AT(), EXPIRES_AT);
        assertEq(drop.owner(), LAUNCH_OWNER);
        // The production root means nothing to the patched copy, in the view and in claim alike.
        assertFalse(drop.verifyLeaf(REAL_ROOT, new bytes32[](0)));
    }

    // ------------------------------------------------------------------------------------------------------------
    // Window view
    // ------------------------------------------------------------------------------------------------------------

    function test_isWindowOpen_boundaries() public {
        vm.warp(UNLOCK_AT - 1);
        assertFalse(real.isWindowOpen(), "one second early");
        vm.warp(UNLOCK_AT);
        assertTrue(real.isWindowOpen(), "at unlock");
        vm.warp(EXPIRES_AT - 1);
        assertTrue(real.isWindowOpen(), "last second");
        vm.warp(EXPIRES_AT);
        assertFalse(real.isWindowOpen(), "at expiry");
    }

    function testFuzz_isWindowOpen_matchesDefinition(uint256 timestamp) public {
        vm.warp(timestamp);
        assertEq(real.isWindowOpen(), timestamp >= UNLOCK_AT && timestamp < EXPIRES_AT);
    }

    /// @dev `claim` succeeds exactly when `isWindowOpen` says so.
    function testFuzz_claim_succeedsExactlyWhenWindowIsOpen(uint256 timestamp, uint256 index) public {
        vm.warp(timestamp);
        bool open = drop.isWindowOpen();
        bytes32[] memory proof = _proof(0);
        if (!open) {
            vm.expectRevert(
                timestamp < UNLOCK_AT
                    ? TimeLockMerkleDropH06.NotYetUnlocked.selector
                    : TimeLockMerkleDropH06.DropExpired.selector
            );
        }
        drop.claim(index, leaves[0], proof);
        assertEq(drop.isClaimed(index), open);
    }

    // ------------------------------------------------------------------------------------------------------------
    // claim: time lock
    // ------------------------------------------------------------------------------------------------------------

    function test_claim_revertsOneSecondBeforeUnlock() public {
        vm.warp(UNLOCK_AT - 1);
        bytes32[] memory proof = _proof(0);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(0, leaves[0], proof);
        assertFalse(drop.isClaimed(0));
    }

    function test_claim_succeedsAtUnlock() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(3);

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(DROP_HOUR, 3, alice, leaves[3], uint64(UNLOCK_AT));
        vm.prank(alice);
        drop.claim(3, leaves[3], proof);

        assertTrue(drop.isClaimed(3));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(3);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[3]);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function test_claim_succeedsOneSecondBeforeExpiry() public {
        vm.warp(EXPIRES_AT - 1);
        bytes32[] memory proof = _proof(7);

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(DROP_HOUR, 7, bob, leaves[7], uint64(EXPIRES_AT - 1));
        vm.prank(bob);
        drop.claim(7, leaves[7], proof);

        assertTrue(drop.isClaimed(7));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(7);
        assertEq(claimant, bob);
        assertEq(leaf, leaves[7]);
        assertEq(claimedAt, EXPIRES_AT - 1);
    }

    function test_claim_revertsAtExpiry() public {
        vm.warp(EXPIRES_AT);
        bytes32[] memory proof = _proof(0);
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        vm.prank(alice);
        drop.claim(0, leaves[0], proof);
        assertFalse(drop.isClaimed(0));
    }

    function test_claim_revertsLongAfterExpiry() public {
        vm.warp(EXPIRES_AT + 365 days);
        bytes32[] memory proof = _proof(0);
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        drop.claim(0, leaves[0], proof);
    }

    function testFuzz_claim_revertsBeforeUnlock(uint256 timestamp, uint256 index, uint256 position) public {
        timestamp = bound(timestamp, 0, UNLOCK_AT - 1);
        position = bound(position, 0, LEAF_COUNT - 1);
        vm.warp(timestamp);
        bytes32[] memory proof = _proof(position);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetUnlocked.selector);
        drop.claim(index, leaves[position], proof);
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_claim_revertsAtOrAfterExpiry(uint256 timestamp, uint256 index, uint256 position) public {
        timestamp = bound(timestamp, EXPIRES_AT, type(uint256).max);
        position = bound(position, 0, LEAF_COUNT - 1);
        vm.warp(timestamp);
        bytes32[] memory proof = _proof(position);
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        drop.claim(index, leaves[position], proof);
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_claim_succeedsInsideWindow(uint256 timestamp, uint256 index, uint256 position, address claimant)
        public
    {
        timestamp = bound(timestamp, UNLOCK_AT, EXPIRES_AT - 1);
        position = bound(position, 0, LEAF_COUNT - 1);
        vm.warp(timestamp);
        bytes32[] memory proof = _proof(position);

        vm.expectEmit(true, true, true, true, address(drop));
        emit DropClaimed(DROP_HOUR, index, claimant, leaves[position], uint64(timestamp));
        vm.prank(claimant);
        drop.claim(index, leaves[position], proof);

        assertTrue(drop.isClaimed(index));
        (address recorded, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(recorded, claimant);
        assertEq(leaf, leaves[position]);
        assertEq(claimedAt, timestamp);
    }

    // ------------------------------------------------------------------------------------------------------------
    // claim: duplicates and the bitmap
    // ------------------------------------------------------------------------------------------------------------

    function test_claim_duplicateReverts() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(2);
        vm.prank(alice);
        drop.claim(2, leaves[2], proof);

        // The same claimant again, in the same second and later.
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(alice);
        drop.claim(2, leaves[2], proof);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(alice);
        drop.claim(2, leaves[2], proof);

        // Someone else, with the same leaf and with another valid leaf.
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(2, leaves[2], proof);

        bytes32[] memory otherProof = _proof(5);
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(2, leaves[5], otherProof);

        // The first record is untouched.
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(2);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[2]);
        assertEq(claimedAt, UNLOCK_AT);
    }

    function testFuzz_claim_duplicateReverts(uint256 index, uint256 first, uint256 second, address other) public {
        first = bound(first, UNLOCK_AT, EXPIRES_AT - 1);
        second = bound(second, first, EXPIRES_AT - 1);
        bytes32[] memory proof = _proof(1);

        vm.warp(first);
        vm.prank(alice);
        drop.claim(index, leaves[1], proof);

        vm.warp(second);
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(other);
        drop.claim(index, leaves[1], proof);

        (address claimant,, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, alice);
        assertEq(claimedAt, first);
    }

    function test_claim_packsIndexesIntoBitmapWords() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        uint256[6] memory indexes = [uint256(0), 1, 255, 256, 511, type(uint256).max];
        for (uint256 i; i < indexes.length; ++i) {
            drop.claim(indexes[i], leaves[0], proof);
        }

        // Slot 0 is the reentrancy guard; the bitmap mapping is slot 1, keyed by index >> 8.
        assertEq(_bitmapWord(0), (uint256(1) << 0) | (uint256(1) << 1) | (uint256(1) << 255), "word 0");
        assertEq(_bitmapWord(1), (uint256(1) << 0) | (uint256(1) << 255), "word 1");
        assertEq(_bitmapWord(type(uint256).max >> 8), uint256(1) << 255, "last word");
        assertEq(_bitmapWord(2), 0, "untouched word");

        for (uint256 i; i < indexes.length; ++i) {
            assertTrue(drop.isClaimed(indexes[i]));
        }
        assertFalse(drop.isClaimed(2));
        assertFalse(drop.isClaimed(254));
        assertFalse(drop.isClaimed(257));
        assertFalse(drop.isClaimed(type(uint256).max - 1));
    }

    function testFuzz_claim_marksOnlyItsOwnIndex(uint256 claimed, uint256 other) public {
        vm.assume(claimed != other);
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(4);
        drop.claim(claimed, leaves[4], proof);

        assertTrue(drop.isClaimed(claimed));
        assertFalse(drop.isClaimed(other));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(other);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);

        // The neighbour is still claimable.
        drop.claim(other, leaves[4], proof);
        assertTrue(drop.isClaimed(other));
        assertTrue(drop.isClaimed(claimed));
    }

    function test_claimRecord_isEmptyWhileUnclaimed() public view {
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
        assertFalse(drop.isClaimed(0));
    }

    // ------------------------------------------------------------------------------------------------------------
    // claim: proofs
    // ------------------------------------------------------------------------------------------------------------

    function test_claim_everyLeafOfTheTreeIsClaimable() public {
        vm.warp(UNLOCK_AT + 1 hours);
        for (uint256 i; i < LEAF_COUNT; ++i) {
            bytes32[] memory proof = _proof(i);
            assertEq(proof.length, 3, "balanced tree of eight");
            assertTrue(drop.verifyLeaf(leaves[i], proof));
            vm.prank(_account(i));
            drop.claim(i, leaves[i], proof);
            (address claimant, bytes32 leaf,) = drop.claimRecord(i);
            assertEq(claimant, _account(i));
            assertEq(leaf, leaves[i]);
        }
    }

    function test_claim_revertsOnInvalidProof() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);

        // A leaf that is not in the tree.
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        drop.claim(0, keccak256("not a leaf"), proof);

        // A real leaf with another leaf's proof.
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        drop.claim(0, leaves[2], proof);

        // A real leaf with no proof.
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        drop.claim(0, leaves[0], new bytes32[](0));

        // A proof cut short.
        bytes32[] memory truncated = new bytes32[](2);
        truncated[0] = proof[0];
        truncated[1] = proof[1];
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        drop.claim(0, leaves[0], truncated);

        // A proof with one bit flipped.
        proof[1] ^= bytes32(uint256(1));
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        drop.claim(0, leaves[0], proof);

        // The zero leaf.
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        drop.claim(0, bytes32(0), new bytes32[](0));

        assertFalse(drop.isClaimed(0));
    }

    function testFuzz_claim_revertsOnArbitraryLeafAndProof(uint256 index, bytes32 leaf, bytes32[] memory proof) public {
        vm.assume(!MerkleProof.verify(proof, testRoot, leaf));
        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        drop.claim(index, leaf, proof);
        assertFalse(drop.isClaimed(index));
    }

    function testFuzz_claim_revertsOnTamperedProof(uint256 position, uint256 element, uint256 bit) public {
        position = bound(position, 0, LEAF_COUNT - 1);
        bytes32[] memory proof = _proof(position);
        element = bound(element, 0, proof.length - 1);
        proof[element] ^= bytes32(uint256(1) << bound(bit, 0, 255));

        vm.warp(UNLOCK_AT);
        assertFalse(drop.verifyLeaf(leaves[position], proof));
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        drop.claim(position, leaves[position], proof);
    }

    /// @dev Trees of every size from two leaves up, unbalanced ones included. A single leaf is the next test.
    function testFuzz_claim_worksForTreesOfAnySize(uint256 size, uint256 position, uint256 index) public {
        size = bound(size, 2, 33);
        position = bound(position, 0, size - 1);
        bytes32[] memory tree = new bytes32[](size);
        for (uint256 i; i < size; ++i) {
            tree[i] = _exampleLeaf(i, _account(i));
        }
        bytes32 root = MerkleTreeLib.root(tree);
        bytes32[] memory proof = MerkleTreeLib.proof(tree, position);
        TimeLockMerkleDropH06 sized = _deployPatched(root, "sized-drop");

        assertTrue(sized.verifyLeaf(tree[position], proof));
        vm.warp(UNLOCK_AT);
        vm.prank(_account(position));
        sized.claim(index, tree[position], proof);
        assertTrue(sized.isClaimed(index));
    }

    /// @dev The documented cost of refusing empty proofs: in a single-leaf tree the leaf is the root and its proof
    /// is empty, so that leaf cannot be claimed. The drop assumes a tree of two or more leaves (README).
    function test_claim_singleLeafTreeCannotBeClaimed() public {
        bytes32[] memory tree = new bytes32[](1);
        tree[0] = _exampleLeaf(0, _account(0));
        bytes32[] memory proof = MerkleTreeLib.proof(tree, 0);
        assertEq(proof.length, 0);
        TimeLockMerkleDropH06 single = _deployPatched(MerkleTreeLib.root(tree), "single-leaf-drop");
        assertEq(single.MERKLE_ROOT(), tree[0], "the only leaf is the public root");

        vm.warp(UNLOCK_AT);
        assertTrue(single.verifyLeaf(tree[0], proof));
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        vm.prank(_account(0));
        single.claim(0, tree[0], proof);
        assertFalse(single.isClaimed(0));
    }

    /// @dev Holding only the public root is not holding a leaf: the root with an empty proof verifies in the
    /// view, as OpenZeppelin defines it, and is refused by `claim`. The index stays free for its real holder.
    function test_claim_revertsOnRootWithEmptyProof() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory empty = new bytes32[](0);
        assertTrue(drop.verifyLeaf(testRoot, empty), "the view stays the plain MerkleProof.verify");

        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        vm.prank(bob);
        drop.claim(3, testRoot, empty);
        assertFalse(drop.isClaimed(3));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(3);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);

        vm.prank(_account(3));
        drop.claim(3, leaves[3], _proof(3));
        (claimant,,) = drop.claimRecord(3);
        assertEq(claimant, _account(3), "the refused attempt did not take the index");
    }

    /// @dev No value at all can be claimed with an empty proof, by anyone, at any time, under any index.
    function testFuzz_claim_emptyProofNeverClaims(uint256 timestamp, uint256 index, bytes32 leaf, address caller)
        public
    {
        vm.warp(timestamp);
        bytes32[] memory empty = new bytes32[](0);
        bytes4 expected = timestamp < UNLOCK_AT
            ? TimeLockMerkleDropH06.NotYetUnlocked.selector
            : timestamp >= EXPIRES_AT
                ? TimeLockMerkleDropH06.DropExpired.selector
                : TimeLockMerkleDropH06.InvalidProof.selector;

        vm.expectRevert(expected);
        vm.prank(caller);
        drop.claim(index, leaf, empty);
        vm.expectRevert(expected);
        vm.prank(caller);
        drop.claim(index, testRoot, empty);
        vm.expectRevert(expected);
        vm.prank(caller);
        real.claim(index, REAL_ROOT, empty);

        assertFalse(drop.isClaimed(index));
        assertFalse(real.isClaimed(index));
    }

    function test_claim_checksRunInTheDocumentedOrder() public {
        bytes32[] memory proof = _proof(0);
        bytes32[] memory empty = new bytes32[](0);

        // Too early beats an invalid proof.
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetUnlocked.selector);
        drop.claim(0, keccak256("not a leaf"), empty);

        vm.warp(UNLOCK_AT);
        drop.claim(0, leaves[0], proof);

        // Already claimed beats an invalid proof.
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        drop.claim(0, keccak256("not a leaf"), empty);

        // Expired beats both already claimed and an invalid proof.
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        drop.claim(0, leaves[0], proof);
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        drop.claim(1, keccak256("not a leaf"), empty);
    }

    function test_claim_movesNoEth() public {
        vm.deal(address(drop), 5 ether);
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        uint256 before = alice.balance;
        vm.prank(alice);
        drop.claim(0, leaves[0], proof);
        assertEq(address(drop).balance, 5 ether);
        assertEq(alice.balance, before);
    }

    function test_claim_refusesEth() public {
        vm.warp(UNLOCK_AT);
        vm.deal(alice, 1 ether);
        bytes memory callData = abi.encodeCall(TimeLockMerkleDropH06.claim, (0, leaves[0], _proof(0)));
        vm.prank(alice);
        (bool ok,) = address(drop).call{value: 1 wei}(callData);
        assertFalse(ok, "claim is not payable");
    }

    // ------------------------------------------------------------------------------------------------------------
    // verifyLeaf
    // ------------------------------------------------------------------------------------------------------------

    function test_verifyLeaf_ignoresTheWindowAndClaims() public {
        bytes32[] memory proof = _proof(6);
        vm.warp(UNLOCK_AT - 1);
        assertTrue(drop.verifyLeaf(leaves[6], proof));
        vm.warp(UNLOCK_AT);
        drop.claim(6, leaves[6], proof);
        assertTrue(drop.verifyLeaf(leaves[6], proof));
        vm.warp(EXPIRES_AT);
        assertTrue(drop.verifyLeaf(leaves[6], proof));
        assertFalse(drop.verifyLeaf(leaves[5], proof));
    }

    function testFuzz_verifyLeaf_matchesOpenZeppelinAgainstTheRealRoot(bytes32 leaf, bytes32[] memory proof)
        public
        view
    {
        assertEq(real.verifyLeaf(leaf, proof), MerkleProof.verify(proof, REAL_ROOT, leaf));
    }

    function testFuzz_verifyLeaf_matchesOpenZeppelinAgainstTheTestRoot(bytes32 leaf, bytes32[] memory proof)
        public
        view
    {
        assertEq(drop.verifyLeaf(leaf, proof), MerkleProof.verify(proof, testRoot, leaf));
    }

    // ------------------------------------------------------------------------------------------------------------
    // The production contract, unpatched
    // ------------------------------------------------------------------------------------------------------------

    function test_real_rejectsLeavesOfAnotherTree() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        assertFalse(real.verifyLeaf(leaves[0], proof));
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        real.claim(0, leaves[0], proof);
    }

    /// @dev The production contract at every edge of the window, with the only value known to verify against the
    /// production root: the root itself with an empty proof. It verifies in the view and must never be claimable,
    /// because the root is public and holding it is not holding a leaf. The time lock still answers first.
    function test_real_rootWithEmptyProofIsNeverClaimable() public {
        bytes32[] memory empty = new bytes32[](0);
        assertTrue(real.verifyLeaf(REAL_ROOT, empty), "the view stays the plain MerkleProof.verify");

        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetUnlocked.selector);
        vm.prank(alice);
        real.claim(0, REAL_ROOT, empty);

        vm.warp(UNLOCK_AT);
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        vm.prank(alice);
        real.claim(0, REAL_ROOT, empty);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        vm.prank(bob);
        real.claim(1, REAL_ROOT, empty);

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        vm.prank(bob);
        real.claim(2, REAL_ROOT, empty);

        for (uint256 index; index < 3; ++index) {
            assertFalse(real.isClaimed(index));
            (address claimant, bytes32 leaf, uint64 claimedAt) = real.claimRecord(index);
            assertEq(claimant, address(0));
            assertEq(leaf, bytes32(0));
            assertEq(claimedAt, 0);
        }
    }

    /// @dev One account that holds no leaf cannot close indexes for the accounts they were issued to: every
    /// attempt reverts and logs nothing, over a run of indexes and at the far end of the index space.
    function test_real_strangerCannotOccupyIndexesWithTheRoot() public {
        bytes32[] memory empty = new bytes32[](0);
        vm.warp(UNLOCK_AT);
        vm.recordLogs();
        vm.startPrank(bob);
        for (uint256 index; index < 300; ++index) {
            vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
            real.claim(index, REAL_ROOT, empty);
        }
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        real.claim(type(uint256).max, REAL_ROOT, empty);
        vm.stopPrank();

        assertEq(vm.getRecordedLogs().length, 0, "no DropClaimed was emitted");
        assertFalse(real.isClaimed(0));
        assertFalse(real.isClaimed(123));
        assertFalse(real.isClaimed(299));
        assertFalse(real.isClaimed(type(uint256).max));
        // The bitmap words those indexes live in are untouched.
        assertEq(vm.load(address(real), keccak256(abi.encode(uint256(0), uint256(1)))), bytes32(0));
        assertEq(vm.load(address(real), keccak256(abi.encode(uint256(1), uint256(1)))), bytes32(0));
    }

    // ------------------------------------------------------------------------------------------------------------
    // Known limitations of the requested design, pinned so a change in behaviour is noticed
    // ------------------------------------------------------------------------------------------------------------

    /// @dev The leaf is not bound to the index or to the caller: anyone holding a valid proof can record it under
    /// any free index, more than once.
    function test_limitation_leafIsNotBoundToIndexOrCaller() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        vm.prank(bob);
        drop.claim(0, leaves[0], proof);
        vm.prank(bob);
        drop.claim(999, leaves[0], proof);
        (address first,,) = drop.claimRecord(0);
        (address second,,) = drop.claimRecord(999);
        assertEq(first, bob, "leaf 0 was built for _account(0), yet bob holds index 0");
        assertEq(second, bob);
    }

    /// @dev An inner node with the tail of a real proof verifies as a "leaf". Closing this needs the tree's depth
    /// or its leaf encoding, which are the requester's. The root itself is refused: see
    /// `test_claim_revertsOnRootWithEmptyProof`.
    function test_limitation_innerNodesVerifyAsLeaves() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        bytes32 innerNode = MerkleTreeLib.hashPair(leaves[0], proof[0]);
        bytes32[] memory tail = new bytes32[](2);
        tail[0] = proof[1];
        tail[1] = proof[2];
        assertTrue(drop.verifyLeaf(innerNode, tail));
        drop.claim(101, innerNode, tail);
        assertTrue(drop.isClaimed(101));
    }

    // ------------------------------------------------------------------------------------------------------------
    // Funding and sweepAfterExpiry
    // ------------------------------------------------------------------------------------------------------------

    function test_receive_acceptsEthAndEmitsFunded() public {
        vm.deal(alice, 3 ether);
        vm.expectEmit(true, true, true, true, address(real));
        emit Funded(alice, 2 ether);
        vm.prank(alice);
        (bool ok,) = address(real).call{value: 2 ether}("");
        assertTrue(ok);
        assertEq(address(real).balance, 2 ether);
    }

    function test_fallback_unknownCallsRevert() public {
        (bool ok,) = address(real).call(abi.encodeWithSignature("pause()"));
        assertFalse(ok, "no pause");
        (ok,) = address(real).call(abi.encodeWithSignature("transferOwnership(address)", alice));
        assertFalse(ok, "no ownership transfer");
        (ok,) = address(real).call(abi.encodeWithSignature("mint(address,uint256)", alice, 1));
        assertFalse(ok, "no mint");
    }

    function test_sweep_revertsOneSecondBeforeExpiryEvenForOwner() public {
        vm.deal(address(real), 1 ether);
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetExpired.selector);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(alice));
        assertEq(address(real).balance, 1 ether);
    }

    function test_sweep_revertsBeforeUnlockAndDuringWindow() public {
        vm.deal(address(real), 1 ether);
        uint256[3] memory times = [uint256(1), UNLOCK_AT, UNLOCK_AT + 12 hours];
        for (uint256 i; i < times.length; ++i) {
            vm.warp(times[i]);
            vm.expectRevert(TimeLockMerkleDropH06.NotYetExpired.selector);
            vm.prank(LAUNCH_OWNER);
            real.sweepAfterExpiry(payable(alice));
        }
        assertEq(address(real).balance, 1 ether);
    }

    function test_sweep_revertsForNonOwnerBeforeAndAfterExpiry() public {
        vm.deal(address(real), 1 ether);
        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.NotOwner.selector);
        vm.prank(alice);
        real.sweepAfterExpiry(payable(alice));

        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH06.NotOwner.selector);
        vm.prank(alice);
        real.sweepAfterExpiry(payable(alice));

        // The deployer has no special standing either.
        vm.expectRevert(TimeLockMerkleDropH06.NotOwner.selector);
        real.sweepAfterExpiry(payable(address(this)));
        assertEq(address(real).balance, 1 ether);
    }

    function test_sweep_ownerSweepsWholeBalanceAtExpiry() public {
        vm.deal(address(real), 4 ether);
        vm.warp(EXPIRES_AT);
        vm.expectEmit(true, true, true, true, address(real));
        emit Swept(alice, 4 ether);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(alice));
        assertEq(address(real).balance, 0);
        assertEq(alice.balance, 4 ether);
    }

    function test_sweep_canRunAgainForLaterDepositsAndWithNothingToSweep() public {
        vm.warp(EXPIRES_AT + 1 days);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(alice));
        assertEq(alice.balance, 0, "an empty sweep moves nothing");

        vm.deal(bob, 1 ether);
        vm.prank(bob);
        (bool ok,) = address(real).call{value: 1 ether}("");
        assertTrue(ok);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(alice));
        assertEq(alice.balance, 1 ether);
        assertEq(address(real).balance, 0);
    }

    function test_sweep_revertsForZeroRecipient() public {
        vm.deal(address(real), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH06.ZeroAddress.selector);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(address(0)));
        assertEq(address(real).balance, 1 ether);
    }

    function test_sweep_revertsWhenRecipientRefusesAndKeepsTheFunds() public {
        RejectsEth rejecting = new RejectsEth();
        vm.deal(address(real), 1 ether);
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH06.SweepFailed.selector);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(address(rejecting)));
        assertEq(address(real).balance, 1 ether);

        // The owner can still sweep to a recipient that accepts.
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(alice));
        assertEq(alice.balance, 1 ether);
    }

    /// @dev Puts a contract at the owner's address that re-enters the sweep when it is paid. The guard refuses the
    /// inner call, the outer sweep completes, and the balance is paid out exactly once.
    function test_sweep_reentrancyIsBlockedByTheGuard() public {
        vm.etch(LAUNCH_OWNER, address(new ReentrantOwner()).code);
        ReentrantOwner attacker = ReentrantOwner(payable(LAUNCH_OWNER));
        vm.deal(address(real), 3 ether);
        vm.warp(EXPIRES_AT);

        attacker.attack(real);

        assertEq(attacker.receiveCalls(), 1);
        assertEq(attacker.innerRevertSelector(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(address(real).balance, 0);
        assertEq(LAUNCH_OWNER.balance, 3 ether);
    }

    function test_sweep_doesNotTouchClaimRecords() public {
        vm.warp(UNLOCK_AT);
        bytes32[] memory proof = _proof(0);
        vm.prank(alice);
        drop.claim(0, leaves[0], proof);
        vm.deal(address(drop), 1 ether);

        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(bob));

        assertTrue(drop.isClaimed(0));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(0);
        assertEq(claimant, alice);
        assertEq(leaf, leaves[0]);
        assertEq(claimedAt, UNLOCK_AT);
        assertEq(bob.balance, 1 ether);
    }

    function testFuzz_sweep_gating(uint256 timestamp, address caller, uint256 amount, uint256 recipientSeed) public {
        amount = bound(amount, 0, 1_000_000 ether);
        address payable recipient = payable(address(uint160(uint256(keccak256(abi.encode("to", recipientSeed))))));
        vm.assume(recipient.code.length == 0 && recipient.balance == 0);
        vm.deal(address(real), amount);
        vm.warp(timestamp);

        bool isOwner = caller == LAUNCH_OWNER;
        bool expired = timestamp >= EXPIRES_AT;
        if (!isOwner) {
            vm.expectRevert(TimeLockMerkleDropH06.NotOwner.selector);
        } else if (!expired) {
            vm.expectRevert(TimeLockMerkleDropH06.NotYetExpired.selector);
        }
        vm.prank(caller);
        real.sweepAfterExpiry(recipient);

        if (isOwner && expired) {
            assertEq(address(real).balance, 0);
            assertEq(recipient.balance, amount);
        } else {
            assertEq(address(real).balance, amount);
            assertEq(recipient.balance, 0);
        }
    }

    function testFuzz_sweep_ownerGating(uint256 timestamp, uint256 amount) public {
        amount = bound(amount, 0, 1_000_000 ether);
        vm.deal(address(real), amount);
        vm.warp(timestamp);

        if (timestamp < EXPIRES_AT) {
            vm.expectRevert(TimeLockMerkleDropH06.NotYetExpired.selector);
        }
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(alice));

        assertEq(alice.balance, timestamp < EXPIRES_AT ? 0 : amount);
        assertEq(address(real).balance, timestamp < EXPIRES_AT ? amount : 0);
    }

    // ------------------------------------------------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------------------------------------------------

    function _bitmapWord(uint256 wordIndex) internal view returns (uint256) {
        return uint256(vm.load(address(drop), keccak256(abi.encode(wordIndex, uint256(1)))));
    }
}
