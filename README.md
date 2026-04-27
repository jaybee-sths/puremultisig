# PureMultisig

Reference implementation of PureMultisig — an ERC20 m-of-n multisig vault that preserves Bitcoin P2SH's essential purity properties on the EVM.

**Status**: pre-release. Two vault families are available:
- **v1 ephemeral** (destination committed at construction) — see [`spec/v1.md`](spec/v1.md).
- **v2 flex** (destination bound at spend time, signed into the digest) — see [`spec/v2.md`](spec/v2.md).

The repo is currently in Stage 0 (no audit, no deployments) — see [`CLAUDE.md`](CLAUDE.md) §1 for the governance posture.

## Terminology

- **vault**: an m-of-n authenticated single-use contract that custodies funds and releases them under signature approval. In this repo every vault is a multisig and every multisig is realized as a vault — the two words describe the same object at different layers: `multisig` is the security scheme, `vault` is the concrete deployable entity. Directory `src/vaults/` groups the different vault designs (ephemeral v1, flex v2, ...).
- **family**: a named vault design sharing the same common interface (`IMultisigVaultCommon`) but differing in specifics (e.g. destination-committed vs destination-flexible). Current families: `ephemeral`, `flex`.
- **adapter**: a contract placed at the vault's `TO` position to post-process the delivered assets (log, split, route). See `extensions/common/adapters/`.
- **bundler**: a contract that orchestrates deploy + spend (+ optional flush) in one transaction. Bundlers are grouped by usage model under `extensions/models/<model>/bundlers/`.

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
├── spec/
│   ├── v1.md                    Normative specification for v1 ephemeral family
│   ├── v2.md                    Normative specification for v2 flex family
│   └── interfaces.md            Cross-family interface contracts
├── docs/
│   ├── handoff-notes.md          Decision rationales (why, not what)
│   ├── multisig-discussion.md    Initial problem framing
│   ├── extension-insights.md     Extension design philosophy
│   └── scenarios/                Business scenario playbooks (e.g. P2P trading)
├── src/
│   ├── vaults/
│   │   ├── ephemeral/            v1 family: destination-committed vault
│   │   │   ├── EphemeralMultisigSpend.sol
│   │   │   ├── MultisigFactory.sol
│   │   │   └── BundlerHelper.sol
│   │   └── flex/                 v2 family: destination bound at spend time
│   │       ├── FlexibleMultisigSpend.sol
│   │       ├── FlexFactory.sol
│   │       └── FlexBundlerHelper.sol
│   ├── utils/
│   │   ├── IERC20Minimal.sol
│   │   ├── MerkleProofLib.sol    Double-hashed leaves (R1)
│   │   └── SigLib.sol            EIP-712 + strictly-ascending signer check
│   └── interfaces/
│       ├── IMultisigVaultCommon.sol
│       ├── IEphemeralMultisigVault.sol
│       └── IFlexMultisigVault.sol
├── extensions/
│   ├── common/
│   │   └── adapters/             Vault-agnostic post-hook TO adapters
│   │       ├── logging-forwarder/
│   │       ├── splitter/
│   │       └── fixed-splitter/
│   └── models/                   Usage-pattern compositions (each has a README)
│       ├── ephemeral-escrow/     v1 + pre-funded transfer
│       │   └── bundlers/
│       │       ├── flush-bundler/
│       │       └── deposit-bundler/
│       ├── ephemeral-permit/     v1 + EIP-2612 permit pull funding
│       │   └── bundlers/
│       │       ├── permit-bundler/
│       │       └── permit-flush-bundler/
│       └── flex-custody/         v2 flex + runtime destination
│           └── bundlers/
│               └── flex-flush-bundler/
├── test/
│   ├── core/                     family + interface compatibility tests
│   │   └── flex/                 v2 flex family tests
│   ├── extensions/
│   └── helpers/
├── script/
│   └── DeployCore.s.sol
├── .github/workflows/ci.yml
├── foundry.toml
├── CLAUDE.md                     Development guide
├── LICENSE                       0BSD
└── README.md
```

## Reading order

1. [`docs/multisig-discussion.md`](docs/multisig-discussion.md) — the question and four alternatives considered.
2. [`spec/v1.md`](spec/v1.md) — the v1 ephemeral answer (decisions only).
3. [`spec/v2.md`](spec/v2.md) — the v2 flex family (runtime destination).
4. [`docs/handoff-notes.md`](docs/handoff-notes.md) — why that answer (rationales).
5. [`docs/extension-insights.md`](docs/extension-insights.md) — what can be composed on top.
6. `src/vaults/ephemeral/`, `src/vaults/flex/`, and `extensions/` — the answer in code.

## Build and test

After a fresh clone:

```bash
forge soldeer install
```

Normal development cycle:

```bash
forge build
forge test -vvv
forge fmt --check
```

Dependencies are managed through Soldeer (`foundry.toml` + `soldeer.lock`) and
installed into `dependencies/`. Remappings are kept in `foundry.toml`.

### Reproducible build verification (stage-0 note)

The repo is currently in **Stage 0** (pre-release, no audit, no deployments). A
strict reproducibility CI job is intentionally not enforced. When audit and
deployment preparation begin, a bytecode-hash check filtered on
`metadata.settings.compilationTarget == src/vaults/*` can be re-introduced.

## Invariants

See [`spec/v1.md#2-invariants-i1i6`](spec/v1.md#2-invariants-i1i6).
`test/core/Invariants.t.sol` currently enforces the static opcode-level
`DELEGATECALL` absence check (I1) for the core v1 vault and bundler. Broader
invariant coverage is intentionally Stage 0 scope and should be re-expanded
before audit or deployment preparation.

## Contributing

Before proposing a change, ask:

> Does this change preserve S1–S6 and I1–I6?

If the answer is "no for any one of them", the change likely belongs in a separate project, not this one. See [`docs/handoff-notes.md#4-미래-기여자에게`](docs/handoff-notes.md#4-미래-기여자에게).

## License

0BSD. See [`LICENSE`](LICENSE).

## Versioning

See [`spec/v1.md#appendix-b-versioning-policy`](spec/v1.md).
