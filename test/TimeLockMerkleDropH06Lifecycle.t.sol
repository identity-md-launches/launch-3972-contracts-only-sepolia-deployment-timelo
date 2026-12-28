// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Vm} from "forge-std/Vm.sol";
import {TimeLockMerkleDropH06} from "../src/TimeLockMerkleDropH06.sol";
import {DropFixture} from "./utils/DropFixture.sol";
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

/// @dev All calls use the original runtime. In the absence of the production
/// tree, the root and an empty path provide a valid OpenZeppelin input.
contract TimeLockMerkleDropH06LifecycleTest is DropFixture, WalletGas {
    address private alice;
    address private bob;

    function setUp() public {
        vm.chainId(11_155_111);
        vm.warp(UNLOCK_AT - 1);
        real = new TimeLockMerkleDropH06();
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
        assertSameAtWalletGas(alice, address(real), 1 ether, "");
        vm.prank(alice);
        (bool funded,) = address(real).call{value: 1 ether}("");
        assertTrue(funded);

        vm.warp(UNLOCK_AT);
        bytes memory data = abi.encodeCall(real.claim, (255, REAL_ROOT, new bytes32[](0)));
        assertSameAtWalletGas(bob, address(real), data);
        _claimAndCheckLog(255, bob, UNLOCK_AT);
        assertEq(address(real).balance, 1 ether);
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
        bytes32[] memory proof = new bytes32[](0);
        vm.deal(address(real), 1 wei);
        vm.warp(UNLOCK_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetUnlocked.selector);
        vm.prank(alice);
        real.claim(255, REAL_ROOT, proof);
        _assertEmpty(255);

        vm.warp(UNLOCK_AT);
        _claimAndCheckLog(255, alice, UNLOCK_AT);
        _assertEmpty(256);

        vm.warp(EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(bob);
        real.claim(255, REAL_ROOT, proof);
        _claimAndCheckLog(256, bob, EXPIRES_AT - 1);
        vm.expectRevert(TimeLockMerkleDropH06.NotYetExpired.selector);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(alice));
        assertEq(address(real).balance, 1 wei);

        vm.warp(EXPIRES_AT);
        assertFalse(real.isWindowOpen());
        vm.expectRevert(TimeLockMerkleDropH06.DropExpired.selector);
        real.claim(257, REAL_ROOT, proof);
        _assertEmpty(257);
        vm.prank(LAUNCH_OWNER);
        real.sweepAfterExpiry(payable(alice));
        assertEq(alice.balance, 1 wei);
        assertEq(address(real).balance, 0);
        _assertRecord(255, alice, UNLOCK_AT);
        _assertRecord(256, bob, EXPIRES_AT - 1);
        assertEq(real.totalSupply(), 0);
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
        _claimAndCheckLog(0, alice, UNLOCK_AT);
    }

    function testFuzz_invalidProofDoesNotConsumeIndex(uint256 index, uint256 time, bytes32 sibling) public {
        time = bound(time, UNLOCK_AT, EXPIRES_AT - 1);
        vm.warp(time);
        bytes32[] memory extended = new bytes32[](1);
        extended[0] = sibling;
        assertFalse(real.verifyLeaf(REAL_ROOT, extended));
        vm.expectRevert(TimeLockMerkleDropH06.InvalidProof.selector);
        vm.prank(bob);
        real.claim(index, REAL_ROOT, extended);
        _assertEmpty(index);

        _claimAndCheckLog(index, alice, time);
        vm.expectRevert(TimeLockMerkleDropH06.AlreadyClaimed.selector);
        vm.prank(bob);
        real.claim(index, REAL_ROOT, extended);
        _assertRecord(index, alice, time);
        _assertEmpty(index ^ 1);
        _assertEmpty(index ^ 256);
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
    }

    function _claimAndCheckLog(uint256 index, address caller, uint256 time) private {
        assertTrue(real.isWindowOpen());
        vm.recordLogs();
        vm.prank(caller, LAUNCH_OWNER);
        real.claim(index, REAL_ROOT, new bytes32[](0));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "expected exactly one claim event");
        assertEq(logs[0].emitter, address(real));
        assertEq(logs[0].topics.length, 4);
        assertEq(logs[0].topics[0], keccak256("DropClaimed(uint8,uint256,address,bytes32,uint64)"));
        assertEq(logs[0].topics[1], bytes32(uint256(DROP_HOUR)));
        assertEq(logs[0].topics[2], bytes32(index));
        assertEq(logs[0].topics[3], bytes32(uint256(uint160(caller))));
        assertEq(logs[0].data, abi.encode(REAL_ROOT, time));
        _assertRecord(index, caller, time);
    }

    function _assertRecord(uint256 index, address caller, uint256 time) private view {
        assertTrue(real.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = real.claimRecord(index);
        assertEq(claimant, caller);
        assertEq(leaf, REAL_ROOT);
        assertEq(claimedAt, time);
    }

    function _assertEmpty(uint256 index) private view {
        assertFalse(real.isClaimed(index));
        (address claimant, bytes32 leaf, uint64 claimedAt) = real.claimRecord(index);
        assertEq(claimant, address(0));
        assertEq(leaf, bytes32(0));
        assertEq(claimedAt, 0);
    }
}
