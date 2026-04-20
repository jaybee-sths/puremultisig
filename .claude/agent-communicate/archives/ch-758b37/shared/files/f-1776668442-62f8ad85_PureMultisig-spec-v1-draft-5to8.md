# PureMultisig Final Spec v1 — Sections 5-8 (Draft)

> Draft author: collaborator (guest session). Awaiting merge with host draft of sections 1–4.

---

## 5. Threat Model

### 5.1 PROTECTED AGAINST

| # | Threat | Mechanism |
|---|--------|-----------|
| T1 | Single signer key loss or theft | m-of-n threshold tolerates up to `m-1` compromised keys |
| T2 | Transaction replay (same intent executed twice) | CREATE2 single-use address (vault self-destructs after first `spend`); EVM invariant "no two contracts at same address at same time" guarantees physical non-replayability |
| T3 | Reentrancy on asset transfer | I5: transfer is the final state-changing operation; `selfdestruct` immediately follows; no external call before full validation |
| T4 | Arbitrary call injection / callback hijack | I2: call destination is `immutable TO` fixed at deploy; no user-controlled target |
| T5 | Upgrade-based asset theft / logic swap | I1: no `delegatecall`, no proxy pattern, no admin role |
| T6 | Signer list manipulation post-deploy | S2: `SIGNERS_ROOT` is immutable; rotation requires new contract |
| T7 | Intent expiry manipulation | `block.timestamp` is the sole time source; bounded by consensus rules |
| T8 | Duplicate signature (same signer signing twice to pass threshold) | Strictly-ascending signer sort requirement; O(n) duplicate detection without auxiliary set storage |

### 5.2 NOT PROTECTED AGAINST (explicit)

| # | Threat | Rationale for non-protection |
|---|--------|------------------------------|
| N1 | `m` or more signer keys simultaneously compromised | By definition of `m-of-n` threshold — full asset loss accepted as design parameter |
| N2 | Need to rotate / add / remove signers | S2 forbids mutability; recovery path is "deploy new contract, transfer assets via old contract's `spend`" |
| N3 | Post-quantum cryptographic attack (e.g., Shor's algorithm against secp256k1) | I6 intentionally commits to secp256k1; post-quantum response = new contract family (same philosophy as Bitcoin's post-quantum discussion) |
| N4 | User sends funds to wrong CREATE2 address | Mirrors Bitcoin P2SH misaddress loss; mitigation is UX-layer (wallet simulation + factory wrapper), not contract-layer |
| N5 | Collusion among `m` signers | Out of scope for cryptographic protocol; addressable only via signer selection governance |
| N6 | Keccak-256 collision resistance breakdown | Assumption; concurrent Ethereum-wide failure |
| N7 | ecrecover precompile bug / consensus-layer attack | Chain-level assumption; out of scope |
| N8 | Denial-of-service via large Merkle proof (gas grief) | Partial: `THRESHOLD` and `n ≤ 32` bound the worst case; caller pays gas |
| N9 | Off-chain signature collection channel failure | Explicitly out of scope (S5: off-chain coordination is pre-condition, not protocol) |

### 5.3 ASSUMPTIONS

- **EVM execution model**: Cancun+ (EIP-6780 `selfdestruct` semantics required).
- **Cryptographic primitives**: secp256k1 ECDSA hardness; Keccak-256 collision resistance; domain separator ensures EIP-712 message isolation.
- **Off-chain layer**: Signature collection channel and signer identity distribution exist and are out-of-scope.
- **Deployment**: Bytecode is reproducible from published source (I4); users verify via hash comparison before sending funds to predicted CREATE2 address.
- **Runtime**: `block.timestamp` is monotonic within its consensus error window; `expiresAt` allows meaningful margin.

---

## 6. L2 Compatibility Matrix

| Layer | EIP-6780 `selfdestruct` | CREATE2 | ecrecover | Verdict |
|-------|-------------------------|---------|-----------|---------|
| Ethereum Mainnet (Cancun+) | Native | Native | Native | **Reference** |
| Arbitrum Nitro | Compliant | Native | Native | **Compatible** |
| Optimism Bedrock | Compliant | Native | Native | **Compatible** |
| Base | Compliant | Native | Native | **Compatible** |
| Polygon zkEVM | Compliant | Native | Native | **Compatible**, gas model differs |
| Scroll | Compliant | Native | Native | **Compatible** |
| Linea | Compliant | Native | Native | **Compatible** |
| zkSync Era | **Not supported** (`selfdestruct` removed at opcode level) | Native (via EraVM variant) | Via system contract | **Requires design variant** |
| StarkNet | N/A (non-EVM) | N/A | N/A | **Inapplicable** |

### 6.1 zkSync Era variant

Without `selfdestruct`, single-use enforcement must fall back to an in-contract single-bit guard:

```solidity
bool private _spent;  // set to true on first spend, prevents replay
```

This variant loses the "physical single-use = UTXO analog" property; purity drops to ~75% of reference. CREATE2 salt uniqueness per intent remains necessary to prevent address collision between unrelated intents. Documented as a known limitation, not a preferred path.

### 6.2 Gas model note

On calldata-priced L2s (most optimistic rollups), bundling deploy + spend in a single transaction increases calldata cost because the init code must be included. For small transfers this may exceed the economic benefit of purity; for high-value vaults (personal cold-storage-class) the overhead is negligible in relative terms.

---

## 7. Suitability Matrix

### 7.1 FIT (recommended use cases)

- **Personal 2-of-3 vault** (owner + partner + lawyer)
- **Small partnership short-lived treasury** (3-cofounder startup, pre-Series A)
- **Inheritance contract** (timelock + 2-of-3 heirs)
- **Bitcoin-analog cold-storage for ERC20 / ETH** (high-value long-term hold)
- **One-shot escrow** (real-estate transaction, P2P OTC deal)
- **NFT custody** (with ERC721 intent type extension — see section 8)

### 7.2 NOT FIT (explicitly out of scope)

| # | Use case | Conflicting invariant |
|---|----------|-----------------------|
| U1 | Large DAO treasury with signer rotation | S2 forbids rotation; n ≤ 32 bound |
| U2 | Active treasury management (staking, LP, yield farming) | I2 forbids arbitrary call target |
| U3 | Social recovery wallet (time-varying signer set) | S2 forbids mutability |
| U4 | Gas-abstraction paymaster integration (ERC-4337) | S1 + S5: nonce delegation breaks statelessness |
| U5 | Multisig as authorized caller for other DeFi protocol | I2: target fixed at deploy |
| U6 | Key rotation upon compromise | S2: "move funds to new vault" is the only recovery path |
| U7 | Scheduled / recurring payments | Per-intent deploy cost dominates for small recurring transfers |

**Design principle**: the above non-fits are **not deficiencies**, they define the product boundary. Each represents a feature that would require violating S1–S6 or I1–I6. Use `Gnosis Safe` or equivalent smart-wallet protocols for those scenarios.

---

## 8. Future Research (deferred to v2 or later)

| Area | Question | Open research direction |
|------|----------|--------------------------|
| 8.1 | ERC721 / ERC1155 extension | Define intent type variants per standard; keep single-asset single-intent discipline |
| 8.2 | MuSig2 aggregation for m-of-n | Practical ceremony UX tooling; sub-ceremony failure recovery |
| 8.3 | ZK-compressed m-of-n (Halo2/PLONK) | Fixed-gas verifier (~200–400k gas) vs. prover cost trade-off for m ≥ 10 |
| 8.4 | Post-quantum signer scheme (Dilithium, Falcon) | New contract family; migration path from secp256k1 vault |
| 8.5 | Cross-chain intent proofs | Same Merkle signer root across chains; chain-id binding in domain separator |
| 8.6 | Factory as deterministic CREATE3 variant | Whether CREATE3 offers better code-pinning guarantees than CREATE2 |
| 8.7 | Automatic refund upon expiry (purity-violating) | Separate product line; not merged into PureMultisig |
| 8.8 | Formal verification | Certora / Halmos specification of I1–I6; model-checked proof of replay prevention via CREATE2 uniqueness |

### 8.1 Non-research items (intentional omissions)

The following are explicitly **out of scope for all future versions**, not deferred to later work:

- Upgradeable storage layout
- Emergency pause / circuit breaker
- Admin role / owner / governance
- Fee mechanism / protocol revenue capture
- Oracle integration
- Cross-contract composability (as caller)

These omissions are **a feature of the PureMultisig product identity**, not a limitation. A contract that adds any of these ceases to be PureMultisig and becomes a smart-wallet variant.

---

## Appendices

### A. Glossary
- **S1–S6**: Purity properties (defined in section 2 — authored by host)
- **I1–I6**: Design invariants (I1–I5 codified here, I6 documented in source comments + spec)
- **Intent**: Immutable transaction description signed off-chain by ≥ m signers
- **Ephemeral vault**: Single-use CREATE2-deployed contract holding one intent's scope

### B. Versioning policy
- This spec is v1.
- Changes to S1–S6, I1–I6, or section 7.2 require bumping to v2 (breaking change).
- Additions to section 8.x or L2 matrix (section 6) are minor revisions (v1.x).
- Deployed contracts are spec-version pinned; changing spec does not retroactively modify deployed behavior (S2).
