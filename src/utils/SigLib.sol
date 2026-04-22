// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/// @notice Minimal ECDSA recovery for EIP-712 digests.
/// @dev Rejects malleable high-`s` signatures (EIP-2), non-canonical `v`,
///      and the ecrecover failure sentinel (`address(0)`). Spec I6 fixes the
///      cryptographic suite to secp256k1 + Keccak-256; this library embodies
///      that commitment.
library SigLib {
    error BadSigLength();
    error BadSigValue();
    error BadSigner();

    // EIP-2 upper bound on `s`. Any valid ECDSA signature has a canonical
    // low-`s` form; rejecting the high-`s` counterpart removes the trivial
    // malleability that would let the same key produce two distinct 65-byte
    // encodings of one logical signature.
    bytes32 private constant SECP256K1_N_DIV_2 = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    function recover(bytes32 digest, bytes calldata sig) internal pure returns (address) {
        if (sig.length != 65) revert BadSigLength();

        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := calldataload(sig.offset)
            s := calldataload(add(sig.offset, 0x20))
            v := byte(0, calldataload(add(sig.offset, 0x40)))
        }

        if (uint256(s) > uint256(SECP256K1_N_DIV_2)) revert BadSigValue();
        if (v != 27 && v != 28) revert BadSigValue();

        address signer = ecrecover(digest, v, r, s);
        if (signer == address(0)) revert BadSigner();
        return signer;
    }
}
