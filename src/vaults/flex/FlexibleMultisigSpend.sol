// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

// CRYPTOGRAPHIC COMMITMENT (spec I6, shared with v1): secp256k1 ECDSA +
// Keccak-256. This contract is non-upgradeable. Any change to the cryptographic
// suite requires deploying a new contract family; this one is immutable by
// design.

import { IFlexMultisigVault } from "../../interfaces/IFlexMultisigVault.sol";
import { IERC20Minimal } from "../../utils/IERC20Minimal.sol";
import { MerkleProofLib } from "../../utils/MerkleProofLib.sol";
import { SigLib } from "../../utils/SigLib.sol";

/// @title FlexibleMultisigSpend
/// @notice Single-use m-of-n signed vault with a **runtime-bound destination**.
///         Lifecycle: deploy (destination unknown) → spend(to, ...) → self-destruct.
///         Differs from `EphemeralMultisigSpend` only in that `to` is passed to
///         `spend` rather than fixed at construction; the intent digest still
///         binds `to` (EIP-712) so signers commit to a specific recipient.
/// @dev Implements PureMultisig spec v2 §3. The `is IFlexMultisigVault`
///      declaration is intentional: this is new code, so compile-time ABI
///      checking is strictly better than the v1-style post-hoc structural
///      match (v1 kept no `is ...` clause because its bytecode was already
///      frozen before the interface existed).
contract FlexibleMultisigSpend is IFlexMultisigVault {
    address public immutable override TOKEN; // address(0) == native ETH
    uint256 public immutable override AMOUNT;
    uint256 public immutable override EXPIRES_AT;
    bytes32 public immutable override SIGNERS_ROOT;
    uint256 public immutable override THRESHOLD;
    bytes32 public immutable override DOMAIN_SEPARATOR;

    // Shared intent typehash with v1: `to` is a field in both families. In v1
    // the `to` bound at construction equals the `to` in the digest; in flex
    // the `to` passed to `spend` is what the digest is computed against. Reusing
    // the same typehash lets cross-family tooling speak one EIP-712 dialect.
    bytes32 private constant INTENT_TYPEHASH = keccak256(
        "Intent(address token,address to,uint256 amount,uint256 expiresAt,bytes32 signersRoot,uint256 threshold)"
    );

    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    error Expired();
    error BadThreshold();
    error BadTo();
    error ProofLengthMismatch();
    error NotSorted();
    error BadProof();
    error TransferFailed();

    /// @dev Constructor preconditions (defensive guards beyond spec v2 §3):
    ///      - `expiresAt == 0` (never expires) or `expiresAt >= block.timestamp`.
    ///        F3 invariant defines `expiresAt == 0` as unbounded custody, so
    ///        zero must remain valid. For non-zero values, only past timestamps
    ///        are rejected — `expiresAt == block.timestamp` is still a valid
    ///        one-block spend window (matches the spend-time strict `>` check).
    ///        Closes the foot-gun where pre-funded ETH/ERC20 at the predicted
    ///        address would be locked forever by an unspendable vault.
    constructor(address token, uint256 amount, uint256 expiresAt, bytes32 signersRoot, uint256 threshold) {
        if (threshold == 0) revert BadThreshold();
        if (expiresAt != 0 && expiresAt < block.timestamp) revert Expired();
        TOKEN = token;
        AMOUNT = amount;
        EXPIRES_AT = expiresAt;
        SIGNERS_ROOT = signersRoot;
        THRESHOLD = threshold;
        DOMAIN_SEPARATOR = keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, keccak256("PureMultisig"), keccak256("1"), block.chainid, address(this))
        );
    }

    /// @notice Validate m-of-n signatures against the intent binding `to`,
    ///         perform the single transfer to `to`, and self-destruct.
    ///         Reverts on any failure. Callable by anyone (S6).
    /// @dev    `EXPIRES_AT == 0` is interpreted as "never expires" (flex
    ///         invariant F3). This intentionally diverges from v1 ephemeral,
    ///         whose spec requires any non-zero `block.timestamp` to trip
    ///         `Expired()` when `EXPIRES_AT == 0`. The rationale is that flex
    ///         is a custody model (assets physically locked) where a finite
    ///         deadline is an orthogonal operational preference, not a
    ///         structural requirement — some use cases (heir vaults, long-
    ///         lived DAO treasuries) legitimately want unbounded custody.
    function spend(address to, bytes[] calldata sigs, bytes32[][] calldata proofs) external override {
        // `to == address(0)` would burn ETH (or revert/burn for ERC20) and
        // forward residual ETH to the zero address via selfdestruct. Although
        // signers commit to `to` via the digest, zero is almost always an
        // off-chain SDK bug rather than an intentional burn — fail loudly here
        // instead of silently destroying value.
        if (to == address(0)) revert BadTo();
        if (EXPIRES_AT != 0 && block.timestamp > EXPIRES_AT) revert Expired();
        if (sigs.length != THRESHOLD) revert BadThreshold();
        if (proofs.length != THRESHOLD) revert ProofLengthMismatch();

        bytes32 digest = _digest(to);

        // Strictly ascending signer order doubles as O(n) duplicate detection.
        address prev = address(0);
        for (uint256 i = 0; i < THRESHOLD; i++) {
            address signer = SigLib.recover(digest, sigs[i]);
            if (signer <= prev) revert NotSorted();
            bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(signer))));
            if (!MerkleProofLib.verify(proofs[i], SIGNERS_ROOT, leaf)) {
                revert BadProof();
            }
            prev = signer;
        }

        // I5: the transfer is the terminal state-changing operation. No
        // external call, condition, or storage write follows it other than
        // the selfdestruct itself.
        if (TOKEN == address(0)) {
            (bool ok,) = to.call{ value: AMOUNT }("");
            if (!ok) revert TransferFailed();
        } else {
            if (!IERC20Minimal(TOKEN).transfer(to, AMOUNT)) revert TransferFailed();
        }

        // EIP-6780: when `spend` runs in the same transaction as the CREATE2
        // that deployed this contract, SELFDESTRUCT clears code + nonce,
        // making the CREATE2 address permanently unreachable. Residual ETH
        // (and only ETH) is forwarded to `to`; excess ERC20 above AMOUNT is
        // not swept (see spec v1 §5.2 N4; same caveat applies to flex).
        selfdestruct(payable(to));
    }

    function _digest(address to) private view returns (bytes32) {
        bytes32 structHash =
            keccak256(abi.encode(INTENT_TYPEHASH, TOKEN, to, AMOUNT, EXPIRES_AT, SIGNERS_ROOT, THRESHOLD));
        return keccak256(abi.encodePacked(bytes2(0x1901), DOMAIN_SEPARATOR, structHash));
    }
}
