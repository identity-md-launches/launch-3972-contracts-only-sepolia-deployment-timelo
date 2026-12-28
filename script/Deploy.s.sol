// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {TimeLockMerkleDropH06} from "../src/TimeLockMerkleDropH06.sol";

/// @notice Reviewable deployment of the drop for anyone reproducing the launch by hand.
/// @dev The launch itself is done by the IMD project factory from the built bytecode, with no constructor
/// arguments. Nothing here reads the environment: the contract has no configuration to pass.
contract Deploy is Script {
    function run() external returns (TimeLockMerkleDropH06 drop) {
        vm.startBroadcast();
        drop = deploy();
        vm.stopBroadcast();
    }

    /// @dev The whole deployment: no arguments, no value, no follow-up calls.
    function deploy() public returns (TimeLockMerkleDropH06) {
        return new TimeLockMerkleDropH06();
    }
}
