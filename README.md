# TimeLockMerkleDropH06 (TLMD06)

Hour 06 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 06 — Quarter Turn (90°): The Hex Clock Counts in Base Six".

One standalone contract, `src/TimeLockMerkleDropH06.sol`: a non-token, time-locked Merkle claim vault for a
contracts-only launch on Sepolia (chain id 11155111). During a fixed 24-hour window, anyone who presents a leaf and
a proof that verify against the fixed Merkle root can record a claim under a free index. A claim is a record and an
event. It moves no value.

- No token: `totalSupply()` is always 0, nothing is minted, there is no protocol token and there are no fees.
- Not pausable, not upgradeable, no proxy, no `delegatecall`, no `selfdestruct`.
- No constructor arguments and no configuration after deployment. Every parameter is a compile-time constant.
- One privileged action: after expiry the fixed owner can sweep whatever native ETH the contract holds.

## Deployment parameters

All are constants in the bytecode. Nothing is passed at deployment and nothing can be changed afterwards.

| Constant      | Value                                                                | Meaning                                            |
| ------------- | -------------------------------------------------------------------- | -------------------------------------------------- |
| `DROP_HOUR`   | `6`                                                                  | Which of the 24 hourly drops this is               |
| `UNLOCK_AT`   | `1798671600` (2026-12-30T23:00:00Z)                                  | First second a claim is accepted                   |
| `EXPIRES_AT`  | `1798758000` (2026-12-31T23:00:00Z)                                  | First second a claim is refused, sweep is allowed  |
| `MERKLE_ROOT` | `0x1f4833418ccffecb04d8b2f5f5dece51f13f848687350ad21388c673362c11bb` | Root the proofs are verified against               |
| `OWNER`       | `0x293a101C65A367263141E0F354f1c6fCD190CEf3`                         | The launch owner; the only account that may sweep  |
| `symbol()`    | `"TLMD06"`                                                           | Label for explorers                                |
| `name()`      | `"TimeLockMerkleDropH06"`                                            | Label for explorers                                |

The window is `EXPIRES_AT - UNLOCK_AT = 86400` seconds, exactly 24 hours: open at `UNLOCK_AT` (inclusive), closed
at `EXPIRES_AT` (exclusive).

Launch facts:

- Constructor: zero arguments, not payable, reads neither `block.timestamp` nor any other contract. It deploys
  before, during and after the window, and on an empty chain.
- Solidity name `TimeLockMerkleDropH06` (21 characters). Runtime size 2,581 bytes. No linked libraries: the
  OpenZeppelin functions it uses are internal and inlined.
- The owner is the constant above, never `msg.sender` or `tx.origin`, so the factory that deploys the contract gets
  no rights over it.
- This repository contains no `launch.json`; the manifest step writes it. The contract takes no constructor
  arguments, so its `constructorArgs` list is empty.

## Interface

### Claiming

```solidity
function claim(uint256 index, bytes32 leaf, bytes32[] calldata proof) external;
```

Checks, in this order:

1. `block.timestamp < UNLOCK_AT` → `NotYetUnlocked()`
2. `block.timestamp >= EXPIRES_AT` → `DropExpired()`
3. `index` already claimed → `AlreadyClaimed()`
4. `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false → `InvalidProof()`

On success it sets the bit for `index` in a packed bitmap (bit `index & 0xff` of word `index >> 8`), stores the
caller and `uint64(block.timestamp)` in one slot and the leaf in a second, and emits

```solidity
event DropClaimed(uint8 indexed dropHour, uint256 indexed index, address indexed claimant, bytes32 leaf, uint64 claimedAt);
```

`leaf` is the 32-byte value exactly as it sits in the tree; the contract does not hash it again. Proofs use
OpenZeppelin's sorted-pair keccak256, which is what the OpenZeppelin `merkle-tree` JavaScript library and
`murky` produce.

### Views

| Function                                  | Returns                                                                 |
| ----------------------------------------- | ----------------------------------------------------------------------- |
| `symbol()`                                | `"TLMD06"`                                                              |
| `name()`                                  | `"TimeLockMerkleDropH06"`                                               |
| `totalSupply()`                           | `0`                                                                     |
| `owner()`                                 | `OWNER`                                                                 |
| `isWindowOpen()`                          | `block.timestamp >= UNLOCK_AT && block.timestamp < EXPIRES_AT`          |
| `isClaimed(uint256 index)`                | whether `index` has been claimed                                        |
| `claimRecord(uint256 index)`              | `(address claimant, bytes32 leaf, uint64 claimedAt)`, zero if unclaimed |
| `verifyLeaf(bytes32 leaf, bytes32[] proof)` | `MerkleProof.verify(proof, MERKLE_ROOT, leaf)`; ignores time and claims |

### Native ETH

- `receive()` accepts ETH and emits `Funded(address indexed from, uint256 amount)`. Funding is optional. Claims
  never pay ETH out, so anything sent stays in the contract until it is swept.
- `sweepAfterExpiry(address payable to)` sends the whole balance to `to` and emits
  `Swept(address indexed to, uint256 amount)`. It reverts with `NotOwner()` unless the caller is `OWNER`, with
  `NotYetExpired()` while `block.timestamp < EXPIRES_AT`, with `ZeroAddress()` for a zero recipient and with
  `SweepFailed()` if the recipient refuses the ETH (nothing moves in that case). It is protected by OpenZeppelin's
  `ReentrancyGuard` and can be called again for ETH that arrives later.

## Administrative powers and trust assumptions

- `OWNER` can do one thing: move the contract's ETH to an address of its choice once the drop has expired. It
  cannot touch claims, the root, the window or anything else, and it can do nothing before `EXPIRES_AT`.
- Ownership is fixed in the bytecode. It cannot be transferred or renounced. If the owner's key is lost, ETH in the
  contract stays there for good; claims are unaffected.
- Anyone who sends ETH to the contract is giving it to the owner: it is locked until expiry and then swept by the
  owner. Do not fund the contract with anything meant for claimants.
- Nobody, the owner included, can pause the drop, extend it, change the root or undo a claim.

## Assumptions

- The Merkle tree behind `MERKLE_ROOT` is the requester's. Its leaves and their encoding are not in this
  repository; the contract treats a leaf as an opaque `bytes32`.
- The tree uses sorted-pair keccak256 hashing. A tree built with unsorted (positional) pairs would not verify.
- `index` is chosen by the claimant. The contract assumes off-chain agreement on which index belongs to which leaf;
  it does not enforce it (next section).
- Time is `block.timestamp`. A block proposer can shift it by a few seconds, so a claim or sweep sent right at a
  boundary can land on either side. The comparisons themselves are exact: the last valid claim second is
  `EXPIRES_AT - 1`.
- Chain: Sepolia, EVM version `cancun`.

## Known limitations of the requested design

The brief fixes the claim check as `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` on a caller-supplied leaf and
tracks claims by index. The contract implements exactly that. The consequences below follow from it; each is pinned
by a `test_limitation_*` test so a change in behaviour is noticed. None of them moves value, because a claim pays
nothing, but they matter to anyone who reads the claim records.

1. **The leaf is not bound to the index.** A valid leaf can be recorded under any free index, and under several.
   Someone holding one valid proof can occupy an index another claimant expected to use; that claimant then gets
   `AlreadyClaimed()` for it and can only claim under a different index.
2. **The leaf is not bound to the caller.** Whoever submits a valid leaf and proof first is stored as `claimant`.
   A pending claim reveals both, so it can be copied and front-run.
3. **The root and inner nodes verify as leaves.** `verifyLeaf(MERKLE_ROOT, [])` is true, so a claim with the root
   as its leaf and an empty proof succeeds for anyone; an inner node with the tail of a published proof succeeds
   too. Rejecting empty proofs was not added, because a single-leaf tree has exactly that shape and the contract
   cannot tell the two apart.

What to do about it: treat `DropClaimed` and `claimRecord` as "this address presented this value", and decide off
chain whether the value is a real leaf and whether that claimant and index are the ones it was issued for. If the
drop needs this enforced on chain, the contract has to rebuild the leaf itself (for example
`keccak256(bytes.concat(keccak256(abi.encode(index, claimant))))`), which requires the tree's leaf encoding. That
is a change to the brief and is listed under open items.

## Operational responsibilities

Requester / owner:

- Publish the leaves and proofs to the intended claimants before `UNLOCK_AT`. Without them nobody can make a
  meaningful claim; the contract holds only the root.
- Check that the published tree hashes to `MERKLE_ROOT` with sorted pairs before the launch. The root cannot be
  corrected afterwards; a wrong root means a new deployment.
- After `EXPIRES_AT`, call `sweepAfterExpiry(to)` from `OWNER` if the contract holds ETH. `to` must be able to
  receive ETH.
- Apply the off-chain validation described under "Known limitations" when consuming claim records.

Claimants:

- Claim between 2026-12-30T23:00:00Z and 2026-12-31T22:59:59Z. Sepolia ETH is needed for gas.
- Do not send ETH with a claim (the call reverts) or to the contract (it goes to the owner after expiry).

### After launch

There is nothing to configure: the contract has no setters and no outside dependencies. The only action available
after launch, other than claiming, is the owner's `sweepAfterExpiry` once the drop has expired.

## Repository layout

```
foundry.toml                               compiler pin, remappings, fuzz and invariant settings
src/TimeLockMerkleDropH06.sol              the contract
script/Deploy.s.sol                        reviewable deployment (no arguments, reads no environment)
test/TimeLockMerkleDropH06.t.sol           unit, fuzz and vm.warp tests
test/TimeLockMerkleDropH06.invariant.t.sol stateful invariant tests
test/utils/                                test fixture and a test-only Merkle tree builder
lib/forge-std/                             forge-std v1.9.7, vendored
lib/openzeppelin-contracts/                OpenZeppelin Contracts v5.4.0, the three files used, vendored
```

## Build and test

```
forge build
forge test
forge fmt --check
```

No network, environment variables, `ffi` or file-system permissions are needed. Fuzz tests run 512 cases each;
invariants run 48 sequences of 64 calls.

### Compiler

`foundry.toml` pins `solc = "0.8.26"`, with the optimizer at 200 runs, `evm_version = "cancun"` and
`bytecode_hash = "none"` (the launch compares deployed bytes without the metadata hash).

The brief asks for a Solidity 0.8.24 contract. The source is written for 0.8.24: its pragma is `^0.8.24`, it uses
nothing newer, and the whole suite also passes when compiled with 0.8.24 (`FOUNDRY_SOLC=0.8.24 forge test`). The
pinned compiler is 0.8.26 because the launch's own deployment checks are written with `pragma solidity 0.8.26;` and
fail to compile in a project pinned to 0.8.24 ("No compiler version exists that matches the version requirement:
=0.8.26"). This is listed under open items.

### What the tests cover

- Parameters: every constant against the brief's values, the exact 86,400-second window, `symbol()`,
  `totalSupply()`, the owner, and that the constructor succeeds at any timestamp (fuzzed over all of `uint256`).
- Time lock with `vm.warp`: revert at `UNLOCK_AT - 1`, valid claim at `UNLOCK_AT` and at `EXPIRES_AT - 1`, revert
  at `EXPIRES_AT` and later; fuzzed over the whole range before, inside and after the window.
- Claims: event contents, stored record, the bitmap words in storage, duplicate claims (same and different caller,
  same and different leaf), isolation between indexes, the order of the checks, that a claim moves no ETH.
- Proofs: every leaf of an eight-leaf tree, trees of 1 to 33 leaves, wrong leaf, wrong proof, truncated proof,
  flipped bits, arbitrary fuzzed leaves and proofs, and `verifyLeaf` against OpenZeppelin's library.
- Sweep gating: non-owner before and after expiry, owner at `EXPIRES_AT - 1` and during the window, owner at
  `EXPIRES_AT`, zero recipient, a recipient that refuses ETH, repeated sweeps, and a reentrant owner contract that
  the guard stops.
- Invariants over random sequences of claims, deposits, sweeps and time jumps: claims succeed only inside the
  window, sweeps only for the owner after expiry, ETH is conserved, and a stored claim never changes.

How proofs are tested: the leaves behind the production root are not available here, so no real multi-leaf proof
can be written against it. The fixture (`test/utils/DropFixture.sol`) takes the runtime bytecode of the real
contract, replaces the `PUSH32` of the production root with the root of a test tree, and installs it with
`vm.etch`. One test checks that restoring the root gives back the production bytecode byte for byte, so the code
under test is the deployed code with that one constant changed. The unpatched contract is also tested directly
(time lock, duplicate claim and expiry against the production root, using the root-as-leaf proof from limitation
3, and the whole sweep path).

Not tested, because it cannot be from this repository: a claim with a real leaf and proof from the requester's
tree.

## Vendored dependencies

Both are copied in as ordinary files; there are no git submodules.

- forge-std v1.9.7, commit `77041d2ce690e692d6e03cc812b57d1ddaa4d505` (`lib/forge-std/src`), MIT or Apache-2.0.
- OpenZeppelin Contracts v5.4.0, commit `c64a1edb67b6e3f4a15cca8909c9482ad33a02b0`, MIT. Only the files the
  contract compiles against, unmodified, at their upstream paths:

| File                                           | sha256                                                             |
| ---------------------------------------------- | ------------------------------------------------------------------ |
| `contracts/utils/cryptography/MerkleProof.sol` | `a174525c74ab5d2f066206ec9cebb6b3c618384c53ec35ad224ac1fbbf06b3f0` |
| `contracts/utils/cryptography/Hashes.sol`      | `ecdbce11c5ecdf32b306e26b8ab1b878327c08154b4ccd04518b6b64b298cf31` |
| `contracts/utils/ReentrancyGuard.sol`          | `32fbb1c908ec1b4de85cc1bb10091aebd5816ffe80dfdd5ca5e084fbea67a462` |

## Security notes

- Passing tests are not an audit. No Slither, Mythril or other analyser was run here; only `forge build`,
  `forge test`, `forge fmt --check` and forge's built-in lints.
- `forge build` prints lint warnings that are expected for this design: `block-timestamp` (the contract is a time
  lock), `reentrancy-eth` on the sweep's ETH transfer (guarded by `nonReentrant`, owner-only, and the contract
  holds no other state the transfer could affect) and `reentrancy-events` on `DropClaimed` (`claim` makes no
  external call; `MerkleProof.verify` is an inlined library function).
- `claim` makes no external call and is not payable. `sweepAfterExpiry` emits its event before the transfer and
  reverts as a whole if the transfer fails.
- The proof length is chosen by the caller, who pays for its verification; nothing in the contract loops over
  stored data.

## Open items for the requester

1. **Claim binding** ("Known limitations"): the contract accepts any value that verifies against the root, under
   any free index, from any caller, as the brief specifies. If claims must be tied to an index and an address on
   chain, the leaf encoding of the tree is needed and the claim check changes.
2. **Compiler version**: built with solc 0.8.26 from 0.8.24-compatible source, for the reason given under
   "Compiler". Pinning 0.8.24 is a one-line change in `foundry.toml` if the launch's checks allow it.
3. **Ownership** is fixed to the launch owner and cannot be handed over. Say so if a transferable owner is wanted.
4. **ETH funding**: the contract accepts ETH through `receive()` so the "optional native ETH balance" can exist.
   Remove it if the vault should refuse deposits.
5. Deployment, explorer verification and the launch manifest are done by the launch process, not by this
   repository. Nothing was deployed or broadcast from here.
