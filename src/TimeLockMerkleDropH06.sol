// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title TimeLockMerkleDropH06 (TLMD06)
/// @notice Hour 06 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
/// "Hour 06 - Quarter Turn (90 degrees): The Hex Clock Counts in Base Six".
/// @dev A non-token, time-locked Merkle claim vault. A claim records who presented which leaf of the fixed Merkle
/// tree under which index, and when. It moves no value: the contract mints nothing, charges nothing and pays
/// nothing out on a claim. It cannot be paused or upgraded, and every parameter is a compile-time constant.
///
/// The one privileged action is `sweepAfterExpiry`, which lets the fixed owner move whatever native ETH the
/// contract holds once the claim window has closed.
///
/// A claim needs at least one proof element. With an empty proof the only value that verifies is `MERKLE_ROOT`
/// itself, a public constant, so `claim` refuses it: holding the root is not holding a leaf. This assumes the tree
/// has two or more leaves (see the README, "Assumptions").
///
/// What the contract does NOT enforce (see the README, "Known limitations"): the leaf is an opaque bytes32 chosen
/// by the caller, so it is bound neither to `index` nor to `msg.sender`, and an inner node of the tree with the
/// tail of a real proof is accepted like a leaf.
contract TimeLockMerkleDropH06 is ReentrancyGuard {
    /// @notice Which of the 24 hourly drops this is.
    uint8 public constant DROP_HOUR = 6;

    /// @notice First second at which a claim is accepted: 2026-12-30T23:00:00Z.
    uint64 public constant UNLOCK_AT = 1_798_671_600;

    /// @notice First second at which a claim is refused again and a sweep is allowed: 2026-12-31T23:00:00Z.
    /// @dev Exactly 86,400 seconds (24 hours) after `UNLOCK_AT`.
    uint64 public constant EXPIRES_AT = 1_798_758_000;

    /// @notice Root of the Merkle tree whose leaves may be claimed (sorted-pair keccak256, as OpenZeppelin verifies).
    bytes32 public constant MERKLE_ROOT = 0x1f4833418ccffecb04d8b2f5f5dece51f13f848687350ad21388c673362c11bb;

    /// @notice The launch owner: the only account that may call `sweepAfterExpiry`. Fixed; it cannot be transferred.
    address public constant OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;

    string private constant NAME = "TimeLockMerkleDropH06";
    string private constant SYMBOL = "TLMD06";

    /// @dev One storage slot holds `claimant` and `claimedAt`; `leaf` takes the second.
    struct ClaimRecord {
        address claimant;
        uint64 claimedAt;
        bytes32 leaf;
    }

    /// @dev Packed bitmap of claimed indexes: bit `index & 0xff` of word `index >> 8`.
    mapping(uint256 wordIndex => uint256 word) private _claimedBitMap;

    mapping(uint256 index => ClaimRecord record) private _records;

    /// @notice A leaf was claimed under `index` by `claimant`.
    event DropClaimed(
        uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt
    );

    /// @notice Native ETH was sent to the vault. It stays here until the owner sweeps it after expiry.
    event Funded(address indexed from, uint256 amount);

    /// @notice The owner moved the vault's whole native ETH balance to `to` after expiry.
    event Swept(address indexed to, uint256 amount);

    /// @notice The claim window has not opened: `block.timestamp < UNLOCK_AT`.
    error NotYetUnlocked();
    /// @notice The claim window has closed: `block.timestamp >= EXPIRES_AT`.
    error DropExpired();
    /// @notice `index` has been claimed before.
    error AlreadyClaimed();
    /// @notice `proof` is empty, or `leaf` and `proof` do not verify against `MERKLE_ROOT`.
    error InvalidProof();
    /// @notice The caller is not `OWNER`.
    error NotOwner();
    /// @notice A sweep was attempted before `EXPIRES_AT`.
    error NotYetExpired();
    /// @notice The sweep recipient is the zero address.
    error ZeroAddress();
    /// @notice The sweep recipient refused the ETH.
    error SweepFailed();

    /// @dev No arguments and no reads of `block.timestamp`: deployment succeeds before, during and after the window.
    constructor() {}

    /// @notice Accepts optional native ETH. Claims never pay it out; only `sweepAfterExpiry` moves it.
    receive() external payable {
        emit Funded(msg.sender, msg.value);
    }

    /// @notice Records a claim of `leaf` under `index` for the caller.
    /// @dev Checks run in this order: window not open, window closed, index taken, proof empty or invalid.
    /// An empty proof is refused even for `leaf == MERKLE_ROOT`, which `verifyLeaf` reports as verifying.
    /// @param index Position in the claimed bitmap. Each index can be claimed once.
    /// @param leaf The leaf to prove, exactly as it sits in the tree (already hashed).
    /// @param proof Sibling hashes from the leaf up to `MERKLE_ROOT`. At least one.
    function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external {
        if (block.timestamp < UNLOCK_AT) revert NotYetUnlocked();
        if (block.timestamp >= EXPIRES_AT) revert DropExpired();

        uint256 wordIndex = index >> 8;
        uint256 mask = uint256(1) << (index & 0xff);
        uint256 word = _claimedBitMap[wordIndex];
        if (word & mask != 0) revert AlreadyClaimed();

        if (proof.length == 0 || !MerkleProof.verify(proof, MERKLE_ROOT, leaf)) revert InvalidProof();

        _claimedBitMap[wordIndex] = word | mask;
        // casting to 'uint64' is safe because the window check above bounds block.timestamp below EXPIRES_AT.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 claimedAt = uint64(block.timestamp);
        _records[index] = ClaimRecord({claimant: msg.sender, claimedAt: claimedAt, leaf: leaf});

        emit DropClaimed(DROP_HOUR, index, msg.sender, leaf, claimedAt);
    }

    /// @notice Sends the vault's whole native ETH balance to `to`. Only the owner, and only once the drop expired.
    /// @dev Callable again whenever a balance has built up after an earlier sweep.
    /// @param to Recipient of the ETH. Must accept it, or the sweep reverts and nothing moves.
    function sweepAfterExpiry(address payable to) external nonReentrant {
        if (msg.sender != OWNER) revert NotOwner();
        if (block.timestamp < EXPIRES_AT) revert NotYetExpired();
        if (to == address(0)) revert ZeroAddress();

        uint256 amount = address(this).balance;
        emit Swept(to, amount);

        (bool sent,) = to.call{value: amount}("");
        if (!sent) revert SweepFailed();
    }

    /// @notice Contract label, for explorers and indexers. This is not a token.
    function name() external pure returns (string memory) {
        return NAME;
    }

    /// @notice Short label, for explorers and indexers. This is not a token.
    function symbol() external pure returns (string memory) {
        return SYMBOL;
    }

    /// @notice Always zero: the drop has no token.
    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    /// @notice The account allowed to sweep after expiry.
    function owner() external pure returns (address) {
        return OWNER;
    }

    /// @notice True from `UNLOCK_AT` (inclusive) to `EXPIRES_AT` (exclusive).
    function isWindowOpen() external view returns (bool) {
        return block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT;
    }

    /// @notice Whether `index` has been claimed.
    function isClaimed(uint256 index) public view returns (bool) {
        return _claimedBitMap[index >> 8] & (uint256(1) << (index & 0xff)) != 0;
    }

    /// @notice The stored claim for `index`; all zero while unclaimed.
    function claimRecord(uint256 index) external view returns (address claimant, bytes32 leaf, uint64 claimedAt) {
        ClaimRecord storage record = _records[index];
        return (record.claimant, record.leaf, record.claimedAt);
    }

    /// @notice Whether `leaf` with `proof` verifies against `MERKLE_ROOT`. Ignores the time window and claims.
    /// @dev The plain OpenZeppelin check, so `verifyLeaf(MERKLE_ROOT, [])` is true although `claim` refuses it.
    function verifyLeaf(bytes32 leaf, bytes32[] calldata proof) external pure returns (bool) {
        return MerkleProof.verify(proof, MERKLE_ROOT, leaf);
    }
}
