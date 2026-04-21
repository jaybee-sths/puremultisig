// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/// @notice EIP-2612 permit 지원 ERC20 테스트 더블.
/// @dev 기존 ERC20Mock은 `transfer`만 지원 — core 볼트에는 그걸로 충분하나
///      PermitBundler 테스트는 `permit` + `transferFrom` 경로를 검증해야 하므로
///      별도 mock을 둔다. test/helpers/ 는 SHARED zone이라 확장 테스트들이
///      공유 가능.
///
///      동작 상세:
///       - permit: EIP-2612 서명 검증 + nonce 증가 + allowance 세팅
///       - transferFrom: 표준 ERC20. allowance 차감 경로 포함
///       - `returnsFalseOnTransferFrom`: 음성 경로 테스트용. bundler의
///         TransferFromFailed revert를 촉발하기 위한 토글
contract ERC20PermitMock {
    string public constant name = "ERC20PermitMock";
    string public constant symbol = "EP20";
    uint8 public constant decimals = 18;
    string public constant version = "1";

    bytes32 public immutable DOMAIN_SEPARATOR;

    // EIP-2612 표준 typehash.
    bytes32 public constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => uint256) public nonces;

    bool public returnsFalseOnTransferFrom;

    error PermitExpired();
    error InvalidPermitSignature();
    error InsufficientBalance();
    error InsufficientAllowance();

    constructor() {
        DOMAIN_SEPARATOR = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes(version)),
                block.chainid,
                address(this)
            )
        );
    }

    // --- mint (test-only) ----------------------------------------------------

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    // --- setters for negative tests -----------------------------------------

    function setReturnsFalseOnTransferFrom(bool v) external {
        returnsFalseOnTransferFrom = v;
    }

    // --- ERC20 core ---------------------------------------------------------

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (returnsFalseOnTransferFrom) return false;

        uint256 allowed = allowance[from][msg.sender];
        if (allowed < amount) revert InsufficientAllowance();
        // 무한 allowance(타입 최대값) 축약은 쓰지 않음 — 테스트에서 정확한 값을 관찰하고 싶으므로.
        allowance[from][msg.sender] = allowed - amount;
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal {
        uint256 bal = balanceOf[from];
        if (bal < amount) revert InsufficientBalance();
        unchecked {
            balanceOf[from] = bal - amount;
        }
        balanceOf[to] += amount;
    }

    // --- EIP-2612 -----------------------------------------------------------

    /// @notice permit signature 기반 allowance 세팅.
    /// @dev 실패 분기:
    ///        - 현재 시각이 deadline을 지남 → PermitExpired
    ///        - ecrecover 실패 또는 owner 불일치 → InvalidPermitSignature
    function permit(
        address owner,
        address spender,
        uint256 value,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    )
        external
    {
        if (block.timestamp > deadline) revert PermitExpired();

        // nonce를 읽은 뒤 즉시 증가. 서명에는 읽은 값(증가 전)이 들어간다.
        uint256 currentNonce = nonces[owner];
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, currentNonce, deadline));
        bytes32 digest = keccak256(abi.encodePacked(bytes2(0x1901), DOMAIN_SEPARATOR, structHash));

        address recovered = ecrecover(digest, v, r, s);
        if (recovered == address(0) || recovered != owner) revert InvalidPermitSignature();

        // 성공 시에만 nonce 증가. 실패 경로에서는 revert하므로 같은 서명
        // 재시도 가능(tx 롤백).
        nonces[owner] = currentNonce + 1;
        allowance[owner][spender] = value;
    }
}
