# Vendored subset of OpenZeppelin Contracts

Source: https://github.com/OpenZeppelin/openzeppelin-contracts
Tag: v5.4.0 (commit c64a1edb67b6e3f4a15cca8909c9482ad33a02b0)
Licence: MIT (see LICENSE)

Only the three files the drop contract compiles against are kept, at their upstream paths:

- contracts/utils/ReentrancyGuard.sol: byte-identical to upstream
- contracts/utils/cryptography/Hashes.sol: byte-identical to upstream
- contracts/utils/cryptography/MerkleProof.sol: upstream's code, with long lines re-wrapped by `forge fmt`
  (line length 120) in 7 places, all in the multiproof functions. Spaces and line breaks only; `verify` and
  `processProof` are untouched. Its sha256 therefore differs from upstream's.

The repository README ("Vendored dependencies") lists the sha256 of each file as it is here, upstream's sha256 for
MerkleProof.sol, and a whitespace-insensitive hash that is the same for both.
