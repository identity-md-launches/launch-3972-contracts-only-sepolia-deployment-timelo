// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH06} from "../src/TimeLockMerkleDropH06.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";

/// @dev Drives the drop with random claims, deposits, sweeps and jumps in time, and keeps its own books.
/// Every call the drop refuses is checked to be one it had to refuse, so the handler itself never reverts.
contract DropHandler is Test {
    uint256 internal constant UNLOCK_AT = 1_798_671_600;
    uint256 internal constant EXPIRES_AT = 1_798_758_000;
    address internal constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    address payable internal constant SWEEP_RECIPIENT = payable(address(0x5EE9));

    TimeLockMerkleDropH06 public immutable drop;
    bytes32[] internal leaves;

    uint256[] public claimedIndexes;
    mapping(uint256 index => bool claimed) public ghostClaimed;
    mapping(uint256 index => address claimant) public ghostClaimant;
    mapping(uint256 index => bytes32 leaf) public ghostLeaf;
    mapping(uint256 index => uint256 claimedAt) public ghostClaimedAt;

    uint256 public ghostDeposited;
    uint256 public ghostSwept;
    uint256 public claimsOutsideWindow;
    uint256 public sweepsBeforeExpiry;
    uint256 public sweepsByStrangers;
    uint256 public wronglyRefused;
    uint256 public emptyProofClaims;

    constructor(TimeLockMerkleDropH06 drop_, bytes32[] memory leaves_) {
        drop = drop_;
        leaves = leaves_;
    }

    function claimedCount() external view returns (uint256) {
        return claimedIndexes.length;
    }

    function warp(uint256 step) external {
        vm.warp(block.timestamp + bound(step, 0, 5 hours));
    }

    function claim(uint256 index, uint256 position, address claimant, bool valid) external {
        // A small index space, so repeat claims of one index are common.
        index = bound(index, 0, 600);
        position = bound(position, 0, leaves.length - 1);
        bytes32[] memory proof = MerkleTreeLib.proof(leaves, position);
        bytes32 leaf = valid ? leaves[position] : keccak256(abi.encode(leaves[position]));

        bool open = block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
        bool expectSuccess = open && !ghostClaimed[index] && valid;

        vm.prank(claimant);
        try drop.claim(index, leaf, proof) {
            if (!open) ++claimsOutsideWindow;
            if (!expectSuccess) ++wronglyRefused;
            ghostClaimed[index] = true;
            ghostClaimant[index] = claimant;
            ghostLeaf[index] = leaf;
            ghostClaimedAt[index] = block.timestamp;
            claimedIndexes.push(index);
        } catch {
            if (expectSuccess) ++wronglyRefused;
        }
    }

    /// @dev A claim with no proof at all, for the root (which verifies in the view) or for a real leaf.
    function claimWithoutProof(uint256 index, uint256 position, address claimant, bool useRoot) external {
        index = bound(index, 0, 600);
        bytes32 leaf = useRoot ? drop.MERKLE_ROOT() : leaves[bound(position, 0, leaves.length - 1)];
        vm.prank(claimant);
        try drop.claim(index, leaf, new bytes32[](0)) {
            ++emptyProofClaims;
        } catch {}
    }

    function deposit(uint256 amount) external {
        amount = bound(amount, 0, 10 ether);
        vm.deal(address(this), amount);
        (bool ok,) = address(drop).call{value: amount}("");
        require(ok, "deposit refused");
        ghostDeposited += amount;
    }

    function sweep(bool asOwner, address stranger) external {
        address caller = asOwner || stranger == LAUNCH_OWNER ? LAUNCH_OWNER : stranger;
        uint256 balance = address(drop).balance;
        vm.prank(caller);
        try drop.sweepAfterExpiry(SWEEP_RECIPIENT) {
            if (block.timestamp < EXPIRES_AT) ++sweepsBeforeExpiry;
            if (caller != LAUNCH_OWNER) ++sweepsByStrangers;
            ghostSwept += balance;
        } catch {
            if (caller == LAUNCH_OWNER && block.timestamp >= EXPIRES_AT) ++wronglyRefused;
        }
    }

    function sweepRecipient() external pure returns (address) {
        return SWEEP_RECIPIENT;
    }
}

contract TimeLockMerkleDropH06InvariantTest is DropFixture {
    DropHandler internal handler;

    function setUp() public {
        _setUpFixture();
        handler = new DropHandler(drop, leaves);
        // Start half a day before the unlock, so runs cross both edges of the window.
        vm.warp(UNLOCK_AT - 12 hours);

        bytes4[] memory selectors = new bytes4[](5);
        selectors[0] = DropHandler.warp.selector;
        selectors[1] = DropHandler.claim.selector;
        selectors[2] = DropHandler.deposit.selector;
        selectors[3] = DropHandler.sweep.selector;
        selectors[4] = DropHandler.claimWithoutProof.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @dev Claims only inside the window, sweeps only by the owner after expiry, and nothing refused wrongly.
    function invariant_gatesHold() public view {
        assertEq(handler.claimsOutsideWindow(), 0, "claim outside the window");
        assertEq(handler.sweepsBeforeExpiry(), 0, "sweep before expiry");
        assertEq(handler.sweepsByStrangers(), 0, "sweep by a stranger");
        assertEq(handler.wronglyRefused(), 0, "outcome differs from the specification");
        assertEq(handler.emptyProofClaims(), 0, "claim recorded without a proof");
    }

    /// @dev ETH is conserved: what was deposited is either still in the vault or was swept to the recipient.
    function invariant_ethIsConserved() public view {
        assertEq(address(drop).balance + handler.ghostSwept(), handler.ghostDeposited());
        assertEq(handler.sweepRecipient().balance, handler.ghostSwept());
        if (block.timestamp < EXPIRES_AT) {
            assertEq(handler.ghostSwept(), 0, "nothing leaves before expiry");
        }
    }

    /// @dev Every recorded claim is still there, unchanged, and each index was claimed at most once.
    function invariant_claimRecordsAreWriteOnce() public view {
        uint256 count = handler.claimedCount();
        for (uint256 i; i < count; ++i) {
            uint256 index = handler.claimedIndexes(i);
            assertTrue(drop.isClaimed(index));
            (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
            assertEq(claimant, handler.ghostClaimant(index));
            assertEq(leaf, handler.ghostLeaf(index));
            assertEq(claimedAt, handler.ghostClaimedAt(index));
            assertGe(claimedAt, UNLOCK_AT);
            assertLt(claimedAt, EXPIRES_AT);
            for (uint256 j = i + 1; j < count; ++j) {
                assertTrue(handler.claimedIndexes(j) != index, "index claimed twice");
            }
        }
    }

    function invariant_tokenSurfaceStaysEmpty() public view {
        assertEq(drop.totalSupply(), 0);
        assertEq(drop.owner(), LAUNCH_OWNER);
        assertEq(drop.MERKLE_ROOT(), testRoot);
    }
}
