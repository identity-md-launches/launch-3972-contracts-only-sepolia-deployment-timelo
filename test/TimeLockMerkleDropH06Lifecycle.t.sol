// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH06} from "../src/TimeLockMerkleDropH06.sol";
import {DropFixture} from "./utils/DropFixture.sol";
import {MerkleTreeLib} from "./utils/MerkleTreeLib.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @dev The vault emits Swept before calling the recipient. This receipt also makes
/// completion of the recipient's work observable to the wallet gas comparison.
contract SweepReceiver {
    uint256 private immutable redeposit;
    uint256 public received;

    event PaymentReceived(address indexed vault, uint256 amount);

    constructor(uint256 redeposit_) {
        redeposit = redeposit_;
    }

    receive() external payable {
        received += msg.value;
        if (redeposit != 0) {
            (bool ok,) = msg.sender.call{value: redeposit}("");
            require(ok, "redeposit failed");
        }
        emit PaymentReceived(msg.sender, msg.value);
    }
}

/// @dev Successful claims use `drop`, the production runtime with only its root constant replaced by the root of
/// a known tree (see `DropFixture`): the leaves behind the production root are not in this repository, and `claim`
/// refuses the root itself. So no test here shows that the requester's published leaves and proofs verify against
/// the production root. Deployment, sweeps and refusals that need no leaf use `real`, the unpatched contract.
contract TimeLockMerkleDropH06LifecycleTest is DropFixture, WalletGas {
    address private alice;
    address private bob;

    function setUp() public {
        vm.chainId(11_155_111);
        vm.warp(UNLOCK_AT - 1);
        _setUpFixture();
        alice = _account(0);
        bob = _account(1);
    }

    function test_prefundedCreate2_onlyOwnerCanRecoverExistingBalance() public {
        bytes32 initHash = keccak256(type(TimeLockMerkleDropH06).creationCode);
        address predicted = vm.computeCreate2Address(REAL_ROOT, initHash, address(this));
        vm.deal(predicted, 1 ether);
        vm.warp(EXPIRES_AT - 1);
        TimeLockMerkleDropH06 deployed = new TimeLockMerkleDropH06{salt: REAL_ROOT}();
        assertEq(address(deployed), predicted);
        assertEq(predicted.codehash, address(real).codehash);
        assertEq(deployed.owner(), LAUNCH_OWNER);
        assertEq(predicted.balance, 1 ether);

        vm.expectRevert(TimeLockMerkleDropH06.NotYetExpired.selector);
        vm.prank(LAUNCH_OWNER);
        deployed.sweepAfterExpiry(payable(bob));
        vm.warp(EXPIRES_AT);
        vm.expectRevert(TimeLockMerkleDropH06.NotOwner.selector);
        deployed.sweepAfterExpiry(payable(bob));
        vm.prank(LAUNCH_OWNER);
        deployed.sweepAfterExpiry(payable(alice));
        assertEq(predicted.balance, 0);
        assertEq(alice.balance, 1 ether);
        assertEq(bob.balance, 0);
    }

    function test_walletGas_fundingAndClaim() public {
        vm.deal(alice, 1 ether);
        assertSameAtWalletGas(alice, address(drop), 1 ether, "");
        vm.prank(alice);
        (bool funded,) = address(drop).call{value: 1 ether}("");
        assertTrue(funded);

        vm.warp(UNLOCK_AT);
        bytes memory data = abi.encodeCall(drop.claim, (255, leaves[1], _proof(1)));
        assertSameAtWalletGas(bob, address(drop), data);
        _claimAndCheckLog(255, 1, UNLOCK_AT);
        assertEq(address(drop).balance, 1 ether);
    }

    function test_walletGas_sweepCompletesRecipientWorkAtExpiry() public {
        SweepReceiver recipient = new SweepReceiver(1 wei);
        vm.deal(address(real), 1 ether);
        vm.warp(EXPIRES_AT);
        bytes memory data = abi.encodeCall(real.sweepAfterExpiry, (payable(address(recipient))));
        assertSameAtWalletGas(LAUNCH_OWNER, address(real), data);

        assertEq(recipient.received(), 0);
        assertEq(address(real).balance, 1 ether);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(address(recipient)));
        assertEq(recipient.received(), 1 ether);
        assertEq(address(recipient).balance, 1 ether - 1 wei);
        assertEq(address(real).balance, 1 wei);
    }

    function test_fundedDrop_switchesFromClaimsToSweepAtExpiry() public {
        bytes32[] memory proof = _proof(0);
        vm.deal(address(drop), 1 wei);
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetUnlocked.selector);
        vm.prank(alice);
        drop.claim(255, leaves[0], proof);
        _assertEmpty(255);

        vm.warp(UNLOCK_AT);
        _claimAndCheckLog(255, 0, UNLOCK_AT);
        _assertEmpty(256);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(255, leaves[0], proof);
        _claimAndCheckLog(256, 1, EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetExpired.selector);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(address(drop).balance, 1 wei);

        vm.warp(EXPIRES_AT);
        assertFalse(drop.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        drop.claim(257, leaves[0], proof);
        _assertEmpty(257);
        vm.prank(LAUNCH_OWNER);
        drop.sweepAfterExpiry(payable(alice));
        assertEq(alice.balance, 1 wei);
        assertEq(address(drop).balance, 0);
        _assertRecord(255, 0, UNLOCK_AT);
        _assertRecord(256, 1, EXPIRES_AT - 1);
        assertEq(drop.totalSupply(), 0);
    }

    function test_sweep_checksImmediateCallerAndRejectsAttachedValue() public {
        vm.deal(address(real), 2 ether);
        vm.deal(LAUNCH_OWNER, 1 wei);
        vm.warp(EXPIRES_AT);

        vm.expectRevert(TimeLockMerkleDropH06.NotOwner.selector);
        vm.prank(bob, LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(bob));

        vm.prank(LAUNCH_OWNER);
        (bool ok,) = address(real).call{value: 1 wei}(abi.encodeCall(real.sweepAfterExpiry, (payable(bob))));
        assertFalse(ok, "sweep accepted value");
        assertEq(LAUNCH_OWNER.balance, 1 wei);
        assertEq(address(real).balance, 2 ether);
        assertEq(bob.balance, 0);

        vm.prank(LAUNCH_OWNER, alice);
        real.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 2 ether);
        assertEq(address(real).balance, 0);
    }

    function test_ownerCannotPauseMintUpgradeOrChangeTheDrop() public {
        vm.warp(UNLOCK_AT);
        vm.startPrank(LAUNCH_OWNER);
        _assertUnavailable(abi.encodeWithSignature("pause()"));
        _assertUnavailable(abi.encodeWithSignature("mint(address,uint256)", alice, 1));
        _assertUnavailable(abi.encodeWithSignature("upgradeTo(address)", address(this)));
        _assertUnavailable(abi.encodeWithSignature("upgradeToAndCall(address,bytes)", address(this), ""));
        _assertUnavailable(abi.encodeWithSignature("transferOwnership(address)", bob));
        _assertUnavailable(abi.encodeWithSignature("setMerkleRoot(bytes32)", keccak256("replacement")));
        _assertUnavailable(abi.encodeWithSignature("setFee(uint256)", 1));
        vm.stopPrank();
        assertEq(real.owner(), LAUNCH_OWNER);
        assertEq(real.MERKLE_ROOT(), REAL_ROOT);
        assertEq(real.symbol(), "TLMD06");
        assertEq(real.totalSupply(), 0);
        assertEq(drop.owner(), LAUNCH_OWNER);
        assertEq(drop.MERKLE_ROOT(), testRoot);
        _claimAndCheckLog(0, 0, UNLOCK_AT);
    }

    /// @dev Neither a real leaf with a wrong path nor the public root with no path takes the index from its holder.
    function testFuzz_invalidProofDoesNotConsumeIndex(uint256 index, uint256 time, bytes32 sibling) public {
        time = bound(time, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(time);
        bytes32[] memory wrong = new bytes32[](1);
        wrong[0] = sibling;
        assertFalse(drop.verifyLeaf(leaves[0], wrong));
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        vm.prank(bob);
        drop.claim(index, leaves[0], wrong);
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        vm.prank(bob);
        drop.claim(index, testRoot, new bytes32[](0));
        _assertEmpty(index);

        _claimAndCheckLog(index, 0, time);
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(bob);
        drop.claim(index, leaves[0], wrong);
        _assertRecord(index, 0, time);
        _assertEmpty(index ^ 1);
        _assertEmpty(index ^ 256);
    }

    /// @dev What the published tree has to look like. The contract hashes each pair in ascending order, so a root
    /// built from the same leaves in positional order refuses every honest holder for the whole window, and nobody
    /// can correct it afterwards. This cannot tell which kind of tree the production root came from.
    function test_treeFormat_onlySortedPairsAndTheHashedLeafAreClaimable() public {
        bytes32 inner = keccak256(abi.encode(uint256(0), alice));
        bytes32[] memory pair = new bytes32[](2);
        pair[0] = keccak256(bytes.concat(inner));
        pair[1] = leaves[1];
        if (pair[0] < pair[1]) (pair[0], pair[1]) = (pair[1], pair[0]);
        TimeLockMerkleDropH06 positional = _deployPatched(keccak256(abi.encode(pair[0], pair[1])), "positional");
        TimeLockMerkleDropH06 sorted = _deployPatched(MerkleTreeLib.root(pair), "sorted");
        assertTrue(positional.MERKLE_ROOT() != sorted.MERKLE_ROOT());

        uint256[2] memory times = [UNLOCK_AT, EXPIRES_AT - 1];
        for (uint256 i; i < 2; ++i) {
            vm.warp(times[i]);
            bytes32[] memory path = MerkleTreeLib.proof(pair, i);
            assertFalse(positional.verifyLeaf(pair[i], path));
            vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
            positional.claim(i, pair[i], path);
            assertFalse(positional.isClaimed(i));

            // The leaf goes in as it sits in the tree. The value it was hashed from is refused.
            vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
            sorted.claim(i, inner, path);
            sorted.claim(i, pair[i], path);
            assertTrue(sorted.isClaimed(i));
        }
    }

    /// @dev The low 64 bits alone would put this late deployment back inside the window.
    function testFuzz_noReopeningAfterUint64Rollover(uint192 eras, uint256 time) public {
        uint256 high = bound(eras, 1, type(uint192).max) << 64;
        vm.warp(high + bound(time, UNLOCK_AT, EXPIRES_AT - 1));
        TimeLockMerkleDropH06 late = new TimeLockMerkleDropH06();
        assertFalse(late.isWindowOpen());
        assertEq(late.EXPIRES_AT() - late.UNLOCK_AT(), 1 days);
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        late.claim(type(uint256).max, REAL_ROOT, new bytes32[](0));
        assertFalse(late.isClaimed(type(uint256).max));
        vm.deal(address(late), 1 wei);
        vm.prank(LAUNCH_OWNER);
        late.sweepAfterExpiry(payable(bob));
        assertEq(bob.balance, 1 wei);
    }

    function testFuzz_callbackDepositIsAvailableToNextSweep(uint256 amount, uint256 returned) public {
        amount = bound(amount, 1 wei, 1_000 ether);
        returned = bound(returned, 0, amount);
        SweepReceiver recipient = new SweepReceiver(returned);
        vm.deal(address(real), amount);
        vm.warp(EXPIRES_AT);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(address(recipient)));
        assertEq(recipient.received(), amount);
        assertEq(address(recipient).balance, amount - returned);
        assertEq(address(real).balance, returned);

        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(bob));
        assertEq(address(real).balance, 0);
        assertEq(bob.balance, returned);
        assertEq(address(recipient).balance + bob.balance, amount);
    }

    function _assertUnavailable(bytes memory data) private {
        (bool ok,) = address(real).call(data);
        assertFalse(ok, "unexpected privileged entry point");
        (ok,) = address(drop).call(data);
        assertFalse(ok, "unexpected privileged entry point on the patched copy");
    }

    /// @dev Account `position` claims with its own leaf of the test tree.
    function _claimAndCheckLog(uint256 index, uint256 position, uint256 time) private {
        address caller = _account(position);
        bytes32[] memory proof = _proof(position);
        assertTrue(drop.isWindowOpen());
        vm.recordLogs();
        vm.prank(caller, LAUNCH_OWNER);
        drop.claim(index, leaves[position], proof);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "expected exactly one claim event");
        assertEq(logs[0].emitter, address(drop));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(DROP_HOUR)));
        assertEq(logs[0].topics[2], bytes32(index));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(caller))));
        assertEq(logs[0].data, abi.encode(leaves[position], time));
        _assertRecord(index, position, time);
    }

    function _assertRecord(uint256 index, uint256 position, uint256 time) private view {
        assertTrue(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, _account(position));
        assertEq(leaf, leaves[position]);
        assertEq(claimedAt, time);
    }

    function _assertEmpty(uint256 index) private view {
        assertFalse(drop.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = drop.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }
}
