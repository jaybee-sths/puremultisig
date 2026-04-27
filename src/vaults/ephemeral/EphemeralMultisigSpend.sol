// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

// CRYPTOGRAPHIC COMMITMENT (spec I6): secp256k1 ECDSA + Keccak-256. This
// contract is non-upgradeable. Any change to the cryptographic suite requires
// deploying a new contract family; this one is immutable by design.

import { IERC20Minimal } from "../../utils/IERC20Minimal.sol";
import { MerkleProofLib } from "../../utils/MerkleProofLib.sol";
import { SigLib } from "../../utils/SigLib.sol";

/// @title EphemeralMultisigSpend
/// @notice Single-use m-of-n signed vault. The lifecycle is deploy → spend →
///         self-destruct. All parameters are fixed at construction; there is
///         no admin, no upgrade path, and no pause.
/// @dev Implements PureMultisig spec v1 §3. Funding is expected to happen
///      before deployment (send to the predicted CREATE2 address). This
///      contract intentionally exposes no `receive` or payable fallback:
///      post-deploy ETH top-up is not a supported flow.
contract EphemeralMultisigSpend {
    address public immutable TOKEN; // address(0) == native ETH
    address public immutable TO;
    uint256 public immutable AMOUNT;
    uint256 public immutable EXPIRES_AT;
    bytes32 public immutable SIGNERS_ROOT; // Merkle root of signer addresses
    uint256 public immutable THRESHOLD; // m
    bytes32 public immutable DOMAIN_SEPARATOR;

    // S4: the intent typehash binds signersRoot and threshold, so tampering
    // with the signer set yields a different digest — verification rejects it
    // without needing a separate on-chain check.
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

    /// @dev Constructor preconditions (defensive guards beyond spec v1 §3):
    ///      - `to != address(0)`. v1 binds TO at construction; address(0) would
    ///        burn ETH and either revert or burn ERC20 depending on the token.
    ///        Signers nominally commit to TO via the digest, but a zero TO is
    ///        almost always an off-chain SDK bug and the cost of an explicit
    ///        guard is negligible.
    ///      - `expiresAt >= block.timestamp`. The spend-time check uses strict
    ///        `>`, so `expiresAt == block.timestamp` remains a valid (one-block)
    ///        window. Rejecting only past timestamps closes the foot-gun where
    ///        funds, already pre-funded to the predicted address, are locked
    ///        forever because every spend reverts with `Expired()`. Note that
    ///        `expiresAt == 0` is naturally caught here whenever
    ///        `block.timestamp > 0` (i.e., always in practice).
    constructor(address token, address to, uint256 amount, uint256 expiresAt, bytes32 signersRoot, uint256 threshold) {
        if (threshold == 0) revert BadThreshold();
        if (to == address(0)) revert BadTo();
        if (expiresAt < block.timestamp) revert Expired();
        TOKEN = token;
        TO = to;
        AMOUNT = amount;
        EXPIRES_AT = expiresAt;
        SIGNERS_ROOT = signersRoot;
        THRESHOLD = threshold;
        DOMAIN_SEPARATOR = keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, keccak256("PureMultisig"), keccak256("1"), block.chainid, address(this))
        );
    }

    /// @notice Validate m-of-n signatures, perform the single transfer, and
    ///         self-destruct. Reverts on any failure. Callable by anyone (S6).
    function spend(bytes[] calldata sigs, bytes32[][] calldata proofs) external {
        if (block.timestamp > EXPIRES_AT) revert Expired();
        if (sigs.length != THRESHOLD) revert BadThreshold();
        if (proofs.length != THRESHOLD) revert ProofLengthMismatch();

        bytes32 digest = _digest();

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
            (bool ok,) = TO.call{ value: AMOUNT }("");
            if (!ok) revert TransferFailed();
        } else {
            if (!IERC20Minimal(TOKEN).transfer(TO, AMOUNT)) revert TransferFailed();
        }

        // EIP-6780: when `spend` runs in the same transaction as the CREATE2
        // that deployed this contract (the canonical path a / path b flow),
        // SELFDESTRUCT clears code + nonce, making the CREATE2 address
        // permanently unreachable. Residual ETH — and only ETH — is forwarded
        // to TO; any excess ERC20 balance above AMOUNT is not swept (see N4).
        selfdestruct(payable(TO));
    }

    function _digest() private view returns (bytes32) {
        bytes32 structHash =
            keccak256(abi.encode(INTENT_TYPEHASH, TOKEN, TO, AMOUNT, EXPIRES_AT, SIGNERS_ROOT, THRESHOLD));
        return keccak256(abi.encodePacked(bytes2(0x1901), DOMAIN_SEPARATOR, structHash));
    }
}
