# TimeLockMerkleDropH06 (TLMD06)

Hour 06 of 24 in the Secret Santa (#simsanta) hourly Time-Lock Merkle Drop for cee.wtf:
"Hour 06 — Quarter Turn (90°): The Hex Clock Counts in Base Six".

One standalone contract, `src/TimeLockMerkleDropH06.sol`: a non-token, time-locked Merkle claim vault for a
contracts-only launch on Sepolia (chain id 11155111). During a fixed 24-hour window, anyone who presents a leaf and
a non-empty proof that verify against the fixed Merkle root can record a claim under a free index. A claim is a
record and an event. It moves no value.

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
- Solidity name `TimeLockMerkleDropH06` (21 characters). Runtime size 2,592 bytes. No linked libraries: the
  OpenZeppelin functions it uses are internal and inlined.
- The owner is the constant above, never `msg.sender` or `tx.origin`, so the factory that deploys the contract gets
  no rights over it. The value is the owner address the launch's terms state for this deployment
  (`0x293a101c65a367263141e0f354f1c6fcd190cef3`, written in the source in its checksummed form). The brief asks for
  zero constructor arguments, so it is a constant and the manifest has no owner argument to fill: check the constant
  against the launch record before deploying, because it cannot be changed afterwards.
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
4. `proof` is empty, or `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` is false → `InvalidProof()`

Why an empty proof is refused: with no proof elements OpenZeppelin's check compares the leaf with the root directly,
so the one value that passes is `MERKLE_ROOT` itself, a public constant. Without this rule any account could record
a claim under any index, and close that index for the account it was issued to, knowing nothing about the tree.
Every leaf of a tree with two or more leaves has a proof of at least one element, so no real claim is affected
(see "Assumptions" for the single-leaf case).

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

`verifyLeaf` is the plain OpenZeppelin check the brief asks for. It therefore returns true for
`(MERKLE_ROOT, [])`, which `claim` refuses: a true `verifyLeaf` with an empty proof does not mean a claim will pass.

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
- **The tree has two or more leaves.** `claim` refuses an empty proof, and the only leaf of a single-leaf tree is
  the root with an empty proof, so a single-leaf tree could not be claimed at all (pinned by
  `test_claim_singleLeafTreeCannotBeClaimed`). The leaf count is the requester's to confirm before launch; it
  cannot be read from the root. A single-leaf tree would have no gate in any case, since its leaf is the public
  root.
- `index` is chosen by the claimant. The contract assumes off-chain agreement on which index belongs to which leaf;
  it does not enforce it (next section).
- Time is `block.timestamp`. A block proposer can shift it by a few seconds, so a claim or sweep sent right at a
  boundary can land on either side. The comparisons themselves are exact: the last valid claim second is
  `EXPIRES_AT - 1`.
- Chain: Sepolia, EVM version `cancun`.

## Known limitations of the requested design

The brief fixes the claim check as `MerkleProof.verify(proof, MERKLE_ROOT, leaf)` on a caller-supplied leaf and
tracks claims by index. The contract implements that, plus the refusal of empty proofs described under "Claiming".
The consequences below follow from the brief's design; each is pinned by a `test_limitation_*` test so a change in
behaviour is noticed. None of them moves value, because a claim pays nothing, but they matter to anyone who reads
the claim records.

1. **The leaf is not bound to the index.** A valid leaf can be recorded under any free index, and under several.
   Someone holding one valid proof can occupy an index another claimant expected to use; that claimant then gets
   `AlreadyClaimed()` for it and can only claim under a different index.
2. **The leaf is not bound to the caller.** Whoever submits a valid leaf and proof first is stored as `claimant`.
   A pending claim reveals both, so it can be copied and front-run.
3. **Inner nodes verify as leaves.** An inner node of the tree, presented with the tail of a real proof, passes
   the check like a leaf. Inner nodes are not public the way the root is: they can be computed from a leaf and its
   proof, so from the calldata of the first honest claim onwards. The root itself is not accepted (`claim` refuses
   an empty proof). Closing the inner-node case needs either the tree's fixed depth (require that proof length) or
   the leaf encoding (rebuild the leaf on chain); both are the requester's and neither is in the brief, so neither
   was guessed.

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
- Confirm that the tree has two or more leaves before the launch (see "Assumptions"). With a single-leaf tree no
  claim can succeed.
- Check that `OWNER` in the source is the launch owner's address before the launch. It is the only account that can
  ever sweep, and it cannot be changed.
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
- Proofs: every leaf of an eight-leaf tree, trees of 2 to 33 leaves, wrong leaf, wrong proof, truncated proof,
  flipped bits, arbitrary fuzzed leaves and proofs, and `verifyLeaf` against OpenZeppelin's library.
- Empty proofs: the root with an empty proof is refused on the patched copy and on the production contract, at
  both edges of the window, for 300 consecutive indexes and the highest one, and fuzzed over every timestamp,
  index, value and caller; the refused attempt leaves the index free for its holder; a single-leaf tree cannot be
  claimed.
- Sweep gating: non-owner before and after expiry, owner at `EXPIRES_AT - 1` and during the window, owner at
  `EXPIRES_AT`, zero recipient, a recipient that refuses ETH, repeated sweeps, and a reentrant owner contract that
  the guard stops.
- Invariants over random sequences of claims, proof-less claims, deposits, sweeps and time jumps: claims succeed
  only inside the window and never without a proof, sweeps only for the owner after expiry, ETH is conserved, and a
  stored claim never changes.

How proofs are tested: the leaves behind the production root are not available here, so no real multi-leaf proof
can be written against it. The fixture (`test/utils/DropFixture.sol`) takes the runtime bytecode of the real
contract, replaces the `PUSH32` of the production root with the root of a test tree, and installs it with
`vm.etch`. One test checks that restoring the root gives back the production bytecode byte for byte, so the code
under test is the deployed code with that one constant changed. The unpatched contract is also tested directly:
its constants, the window view, the order of its refusals at both edges of the window, the refusal of the root with
an empty proof, and the whole sweep path.

Not tested, because it cannot be from this repository: a successful claim against the production root. That takes
a real leaf and proof from the requester's tree; every successful claim in the suite runs on the patched copy.

## Vendored dependencies

Both are copied in as ordinary files; there are no git submodules.

- forge-std v1.9.7, commit `77041d2ce690e692d6e03cc812b57d1ddaa4d505` (`lib/forge-std/src`), MIT or Apache-2.0.
  Test-only; none of it is in the deployed bytecode.
- OpenZeppelin Contracts v5.4.0, commit `c64a1edb67b6e3f4a15cca8909c9482ad33a02b0`, MIT. Only the three files the
  contract compiles against, at their upstream paths.

The code of every vendored file is upstream's, but not every file is byte-identical to upstream: the step that
submits this repository runs `forge fmt` (line length 120) over each Solidity file it delivers, and that re-wrapped
long lines in `MerkleProof.sol` (7 places: the signatures of `multiProofVerify`, `processMultiProof` and
`processMultiProofCalldata` and four ternaries inside the multiproof functions) and in 7 of the 28 forge-std files
(`StdAssertions.sol`, `StdJson.sol`, `StdToml.sol`, `Vm.sol`, `console.sol`, `interfaces/IERC7540.sol`,
`interfaces/IMulticall3.sol`). The differences are spaces and line breaks only. `verify` and `processProof`, the
only OpenZeppelin Merkle functions the drop calls, are not among the re-wrapped lines. `Hashes.sol`,
`ReentrancyGuard.sol` and the other 21 forge-std files are byte-identical to upstream.

| File                                           | sha256 of the file in this repository                              | Same bytes as upstream |
| ---------------------------------------------- | ------------------------------------------------------------------ | ---------------------- |
| `contracts/utils/cryptography/MerkleProof.sol` | `228b01cffd979796cd9d2b6bda20b933ff1cf38d670d07cab7ca0a7bb64309f6` | no, re-wrapped         |
| `contracts/utils/cryptography/Hashes.sol`      | `ecdbce11c5ecdf32b306e26b8ab1b878327c08154b4ccd04518b6b64b298cf31` | yes                    |
| `contracts/utils/ReentrancyGuard.sol`          | `32fbb1c908ec1b4de85cc1bb10091aebd5816ffe80dfdd5ca5e084fbea67a462` | yes                    |

Upstream's `MerkleProof.sol` at that commit is 24,336 bytes with sha256
`a174525c74ab5d2f066206ec9cebb6b3c618384c53ec35ad224ac1fbbf06b3f0`; the copy here is 24,258 bytes. To tell a
re-wrap from a change of code, compare the two with all whitespace removed. Both give
`41093107b6260ea6631ee536cd190cea7ae5094976df5551ef2a641754c06f94`:

```
tr -d ' \t\n\r' < lib/openzeppelin-contracts/contracts/utils/cryptography/MerkleProof.sol | sha256sum
```

Run the same command on the upstream file
(`https://raw.githubusercontent.com/OpenZeppelin/openzeppelin-contracts/c64a1edb67b6e3f4a15cca8909c9482ad33a02b0/contracts/utils/cryptography/MerkleProof.sol`)
to get the value to compare with. The same check applies to the forge-std files.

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

1. **Claim binding** ("Known limitations"): the contract accepts any value that verifies against the root with a
   non-empty proof, under any free index, from any caller, as the brief specifies. If claims must be tied to an
   index and an address on chain, the leaf encoding of the tree is needed and the claim check changes. The tree's
   depth alone would be enough to refuse inner nodes.
2. **Leaf count**: confirm that the tree behind `MERKLE_ROOT` has two or more leaves. `claim` refuses empty proofs
   so that the public root cannot be claimed; a single-leaf tree would be unclaimable and would need a different
   contract.
3. **Compiler version**: built with solc 0.8.26 from 0.8.24-compatible source, for the reason given under
   "Compiler". Pinning 0.8.24 is a one-line change in `foundry.toml` if the launch's checks allow it.
4. **Ownership** is fixed to the launch owner and cannot be handed over. Say so if a transferable owner is wanted.
5. **ETH funding**: the contract accepts ETH through `receive()` so the "optional native ETH balance" can exist.
   Remove it if the vault should refuse deposits.
6. Deployment, explorer verification and the launch manifest are done by the launch process, not by this
   repository. Nothing was deployed or broadcast from here.
