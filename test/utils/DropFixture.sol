// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {TimeLockMerkleDropH06} from "../../src/TimeLockMerkleDropH06.sol";
import {MerkleTreeLib} from "./MerkleTreeLib.sol";

/// @notice Shared set-up for the drop's tests.
/// @dev The brief's values are written out here a second time on purpose, so a test fails if the contract's
/// constants drift from them.
///
/// The leaves behind the production root are the requester's and are not part of this repository, so no real
/// multi-leaf proof can be written against it. `_deployPatched` therefore takes the runtime bytecode of the real
/// contract, swaps every PUSH32 of the production root for a test root, and installs the result at a fresh
/// address: the code under test is the compiled production contract with only that one constant changed.
abstract contract DropFixture is Test {
    bytes32 internal constant REAL_ROOT = 0x1f4833418ccffecb04d8b2f5f5dece51f13f848687350ad21388c673362c11bb;
    uint256 internal constant UNLOCK_AT = 1_798_671_600;
    uint256 internal constant EXPIRES_AT = 1_798_758_000;
    address internal constant LAUNCH_OWNER = 0x293a101C65A367263141E0F354f1c6fCD190CEf3;
    uint8 internal constant DROP_HOUR = 6;
    uint256 internal constant LEAF_COUNT = 8;

    /// @dev The contract exactly as it deploys, production root included.
    TimeLockMerkleDropH06 internal real;
    /// @dev The same runtime code with the root of `leaves` in place of the production root.
    TimeLockMerkleDropH06 internal drop;
    bytes32[] internal leaves;
    bytes32 internal testRoot;

    function _setUpFixture() internal {
        real = new TimeLockMerkleDropH06();
        for (uint256 i; i < LEAF_COUNT; ++i) {
            leaves.push(_exampleLeaf(i, _account(i)));
        }
        testRoot = MerkleTreeLib.root(leaves);
        drop = _deployPatched(testRoot, "patched-drop");
    }

    function _account(uint256 i) internal pure returns (address) {
        return address(uint160(uint256(keccak256(abi.encode("claimant", i)))));
    }

    /// @dev An example leaf encoding (double-hashed index and account). The contract treats leaves as opaque.
    function _exampleLeaf(uint256 index, address account) internal pure returns (bytes32) {
        return keccak256(bytes.concat(keccak256(abi.encode(index, account))));
    }

    function _proof(uint256 position) internal view returns (bytes32[] memory) {
        return MerkleTreeLib.proof(leaves, position);
    }

    function _deployPatched(bytes32 newRoot, string memory label) internal returns (TimeLockMerkleDropH06 patched) {
        TimeLockMerkleDropH06 original = new TimeLockMerkleDropH06();
        bytes memory code = address(original).code;
        uint256 replaced = _replacePush32(code, REAL_ROOT, newRoot);
        require(replaced > 0, "fixture: root constant not found in runtime code");

        address target = makeAddr(label);
        vm.etch(target, code);
        // Carry over what the constructor wrote (the reentrancy guard's status word in slot 0).
        vm.store(target, bytes32(0), vm.load(address(original), bytes32(0)));

        patched = TimeLockMerkleDropH06(payable(target));
        require(patched.MERKLE_ROOT() == newRoot, "fixture: root not patched");
    }

    /// @dev Replaces the operand of every `PUSH32 from` in `code` with `to`, walking the code instruction by
    /// instruction so push data is never mistaken for an opcode.
    function _replacePush32(bytes memory code, bytes32 from, bytes32 to) internal pure returns (uint256 replaced) {
        uint256 i;
        while (i < code.length) {
            uint8 op = uint8(code[i]);
            if (op == 0x7f && i + 33 <= code.length) {
                bytes32 operand;
                assembly ("memory-safe") {
                    operand := mload(add(add(code, 33), i))
                }
                if (operand == from) {
                    assembly ("memory-safe") {
                        mstore(add(add(code, 33), i), to)
                    }
                    ++replaced;
                }
            }
            i += op >= 0x60 && op <= 0x7f ? uint256(op) - 0x5e : 1;
        }
    }
}
