# PureMultisig

Reference implementation of PureMultisig — an ERC20 m-of-n multisig vault that preserves Bitcoin P2SH's essential purity properties on the EVM.

**Status**: v1 frozen (spec + reference impl). See [`spec/v1.md`](spec/v1.md).

---

## Design in one sentence

Each transfer intent is a single-use CREATE2 contract that verifies m-of-n signatures against an immutable Merkle root and self-destructs on spend — no admin, no upgradeability, no arbitrary calls, no per-vault mutable state beyond the contract's own existence.

## What this is NOT

- Not a smart wallet (no arbitrary call, no session keys, no social recovery).
- Not a DAO treasury (no signer rotation, no governance).
- Not upgradeable (immutable by construction — see [`spec/v1.md#2-invariants-i1i6`](spec/v1.md#2-invariants-i1i6)).
- Not a Gnosis Safe alternative — intentionally narrower. If you need arbitrary contract interaction, use Safe.

See [`spec/v1.md#7-suitability-matrix`](spec/v1.md#7-suitability-matrix) for the full fit / not-fit list.

## Threat model

The threat model is the normative part of the spec, not a README summary. Read it directly: [`spec/v1.md#5-threat-model`](spec/v1.md#5-threat-model).

In particular, the `NOT PROTECTED AGAINST` section lists what this contract intentionally does not defend against (m+ signer key compromise, signer rotation, wrong-address deposits, post-quantum attacks).

## Usage

### 1. Compute the vault address

```solidity
// off-chain or via MultisigFactory library
bytes memory initCode = MultisigFactory.computeInitCode(
    token, to, amount, expiresAt, signersRoot, threshold
);
address vault = MultisigFactory.predictAddress(deployer, salt, initCode);
```

### 2. Fund the predicted address

Send `amount` of `token` (or ETH if `token == address(0)`) to `vault`.

### 3. Collect m signatures off-chain

Each signer produces an EIP-712 signature over the intent. Sort signers ascending. Compute Merkle proofs against `signersRoot`.

### 4. Deploy + spend in one transaction

```solidity
// via BundlerHelper (recommended) or ERC-4337 UserOperation
BundlerHelper.deployAndSpend(salt, initCode, sigs, proofs);
```

The vault deploys, verifies signatures, transfers the asset, and `selfdestruct`s — all atomically within a single transaction (EIP-6780 semantic).

## Repository layout

```
puremultisig/
├── spec/v1.md                    Normative specification (v1, frozen)
├── docs/
│   ├── handoff-notes.md          Decision rationales (why, not what)
│   └── multisig-discussion.md    Initial problem framing
├── src/
│   ├── EphemeralMultisigSpend.sol   Single-use vault
│   ├── MultisigFactory.sol          View-only library (predict / compute)
│   ├── BundlerHelper.sol            Stateless relayer for deploy+spend bundling
│   └── lib/
│       ├── IERC20Minimal.sol
│       ├── MerkleProofLib.sol       Double-hashed leaves (R1)
│       └── SigLib.sol               EIP-712 + strictly-ascending signer check
├── test/
│   ├── EphemeralMultisigSpend.t.sol
│   ├── Integration.t.sol
│   └── Invariants.t.sol          I1~I6, incl. vm.extcodehash bytecode checks
├── script/
│   └── Deploy.s.sol              Factory library deployment
├── .github/workflows/ci.yml      build · test · fmt · reproducibility
├── foundry.toml                  solc = 0.8.26 (pinned for I4)
├── remappings.txt
├── LICENSE                       0BSD
└── README.md
```

## Reading order

1. [`docs/multisig-discussion.md`](docs/multisig-discussion.md) — the question and four alternatives considered.
2. [`spec/v1.md`](spec/v1.md) — the answer (decisions only).
3. [`docs/handoff-notes.md`](docs/handoff-notes.md) — why that answer (rationales).
4. `src/` — the answer in code.

## Build and test

```bash
forge install foundry-rs/forge-std
forge build
forge test -vvv
```

### Reproducible build verification

CI runs two clean builds back-to-back and fails if the SHA-256 of deployed bytecode across core contracts differs between runs. Foundry emits artifacts under `out/<file>.sol/<Contract>.json` (the source directory is not part of the path), so core-only filtering is done via each artifact's `metadata.settings.compilationTarget`. You can run the check locally:

```bash
hash_core_build() {
  find out -name '*.json' -type f | sort | while read -r f; do
    src=$(jq -r '.metadata.settings.compilationTarget | keys[0] // empty' "$f" 2>/dev/null)
    [[ "$src" == src/* ]] && jq -r '.bytecode.object' "$f"
  done | sha256sum
}

forge clean && forge build && hash_core_build
forge clean && forge build && hash_core_build
# Two hashes must match.
```

## Invariants

See [`spec/v1.md#2-invariants-i1i6`](spec/v1.md#2-invariants-i1i6). `test/Invariants.t.sol` enforces the opcode-level ones (I1, I2, I3, I5) via `vm.extcodehash` and static analysis. The process-level ones (I4, I6) are enforced by CI (reproducible build) and this repository's release policy.

## Contributing

Before proposing a change, ask:

> Does this change preserve S1–S6 and I1–I6?

If the answer is "no for any one of them", the change likely belongs in a separate project, not this one. See [`docs/handoff-notes.md#4-미래-기여자에게`](docs/handoff-notes.md#4-미래-기여자에게).

## License

0BSD. See [`LICENSE`](LICENSE).

## Versioning

See [`spec/v1.md#appendix-b-versioning-policy`](spec/v1.md).
