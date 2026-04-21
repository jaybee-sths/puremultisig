// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  FixedSplitter — 절대값 분배 TO 어댑터
 * =============================================================================
 *
 *  Splitter가 "비율 기반 분배"라면 FixedSplitter는 "절대값 기반 분배"다.
 *  실제 운영 시나리오는 보통 둘이 다른 축에 있다:
 *    - Splitter:      "수익 40/35/25", "N명 균등"
 *    - FixedSplitter: "Alice 5000 USDC, Bob 3000 USDC, 나머지 treasury"
 *                     "어드바이저 각 100 USDC", "공제 후 잔여 분배"
 *
 *  두 어댑터는 코드를 공유하지 않는다. 설계 결정 근거는
 *  docs/extensions/fixed-splitter-rationale.md §1 참조.
 *
 *
 *  배경 문서
 *    - spec/v1.md                                  (frozen core 스펙)
 *    - docs/extension-insights.md §2               (어댑터 패턴 철학)
 *    - docs/extension-insights.md §2.2             (어댑터 필수조건)
 *    - CLAUDE.md §4.3                              (확장 추가 체크리스트)
 *    - spec/extensions/fixed-splitter-v1.md        (정식 스펙, L1~L8)
 *    - docs/extensions/fixed-splitter-rationale.md (설계 근거)
 *    - extensions/adapters/splitter/Splitter.sol   (자매 어댑터 — 비율 기반)
 *
 *
 *  Splitter와의 비교표
 *  --------------------
 *                     │ Splitter               │ FixedSplitter
 *  ───────────────────┼────────────────────────┼──────────────────────────────
 *   분배 규칙         │ share[i] / TOTAL_SHARES│ amount[i] (절대값)
 *   잔여분 개념       │ dust (wei 단위)        │ remainder (의도된 잔여)
 *   잔여분 귀속       │ recipients[0]          │ REMAINDER_RECIPIENT (별도)
 *   amount 미달 시    │ (발생 불가)            │ InsufficientAmount revert
 *   amount 초과 시    │ (발생 불가)            │ 초과분이 remainder
 *   ZeroTotal 처리    │ ZeroTotalShares revert │ ZeroTotalFixed revert
 *
 *
 *  동작 시나리오
 *  -------------
 *  amounts = [5000, 3000, 100]  (TOTAL_FIXED = 8100)
 *
 *    (a) received == 8100  → 각자 정확히 받고 remainder = 0 (REMAINDER 이벤트 없음)
 *    (b) received == 10000 → 각자 정확히 받고 REMAINDER_RECIPIENT → 1900
 *    (c) received ==  5000 → InsufficientAmount revert (자산은 어댑터에 그대로)
 *
 *  (a)는 자동 정산, (b)는 "overflow to treasury" 패턴, (c)는 의도 불가능.
 *
 *
 *  REMAINDER_RECIPIENT의 역할
 *  ---------------------------
 *  절대값 분배에서는 "정확히 맞아떨어지지 않는 잔액"이 **정상** 케이스다.
 *  서명자는 "딱 맞게 조립한 트랜잭션"을 항상 만들 수 없고, 대개:
 *    - 대략적 금액을 보내고 "나머지는 treasury로" 같은 정책을 선호
 *    - 또는 "정확히 N USDC를 쏜다"를 고집하며 REMAINDER는 사용 안 함 (remainder = 0)
 *
 *  따라서 REMAINDER_RECIPIENT는 **필수 파라미터**다. address(0)도 허용 — 그 경우
 *  "초과분은 burn"이라는 명시적 의도로 해석(ERC20은 0x0 transfer 허용 토큰에서만
 *  작동, 대부분 문제없음). 옵션성을 두지 않음으로써 서명자가 remainder 정책을
 *  반드시 명시적으로 선택하게 강제한다.
 *
 *  Splitter의 "dust는 recipients[0]에 흡수" 관례처럼 하지 않는 이유: dust(wei)와
 *  remainder(의도된 수수~수만 단위)는 성격이 다르다. 전자는 처리 규칙 고정이
 *  적절, 후자는 서명자마다 정책이 달라 전용 슬롯이 필요.
 *
 *
 *  제한사항 (의도된 것)
 *  --------------------
 *   1. 비표준 ERC20 비지원 (USDT bool 미반환 / fee-on-transfer / rebase).
 *      Splitter·LoggingForwarder와 동일 이유.
 *   2. 수령자 중 1명이라도 revert하면 분배 tx 전체 revert (L6, no partial).
 *   3. 자기 참조 차단 (L7): recipients 및 REMAINDER_RECIPIENT가 본 컨트랙트
 *      자신일 수 없음.
 *   4. amounts[i] == 0 허용 (수령자 명단에 포함되되 이번엔 0). Splitter의
 *      shares[i]==0 와 동일 해석.
 *   5. amount < TOTAL_FIXED 일 때 partial 지급 옵션은 없음 → InsufficientAmount
 *      revert 후 자산은 어댑터 잔액으로 유지. 서명자는 재펀딩으로 복구 가능.
 * =============================================================================
 */

interface IERC20MinimalWithBalance {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

/// @title FixedSplitter
/// @notice PureMultisig 인텐트 수령자로 쓰이는 절대값 분배 pass-through 어댑터.
contract FixedSplitter {
    // ---------------------------------------------------------------------
    // Immutables / constructor-set storage
    // ---------------------------------------------------------------------

    /// @notice 분배 대상 자산. address(0) = ETH 인스턴스.
    address public immutable TOKEN;

    /// @notice 고정 지급을 모두 마친 뒤 남는 금액(remainder)의 귀속 주소.
    /// @dev address(0)도 허용 — "초과분은 burn" 의미. 옵션이 아닌 필수 파라미터로
    ///      설계한 이유는 파일 상단의 "REMAINDER_RECIPIENT의 역할" 섹션 참조.
    address public immutable REMAINDER_RECIPIENT;

    /// @notice Off-chain 인덱서 그룹핑 태그. bytes32(0) 허용.
    bytes32 public immutable INTENT_TAG;

    /// @notice amounts 배열의 합. 진짜 immutable로 캐싱.
    /// @dev 런타임에 `received` 대비 부족/초과 판단의 기준. overflow는 Solidity
    ///      0.8+ 기본 checked arithmetic에 의해 생성자에서 잡힌다.
    uint256 public immutable TOTAL_FIXED;

    /// @dev 수령자 목록. 생성자 후 수정 불가(setter 없음).
    address[] internal _recipients;

    /// @dev 각 수령자의 고정 지급액. _recipients[i]에 대응.
    uint256[] internal _amounts;

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------

    /// @notice 1회 분배의 요약. received / remainder를 같이 담아 인덱서가 한 번에
    ///         "정확 정산 / 초과 정산" 여부를 판정할 수 있게 한다.
    event FixedDistribution(address indexed token, uint256 received, uint256 remainder, bytes32 indexed intentTag);

    /// @notice 개별 수령자 지급. Splitter와 동일 시그니처 — 인덱서는 어댑터
    ///         종류와 무관하게 Paid 이벤트를 통합 처리할 수 있다.
    event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);

    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    error EmptyRecipients();
    error LengthMismatch();
    error ZeroTotalFixed();
    error SelfRecipient();

    /// @notice ETH 인스턴스가 ERC20 경로로 호출됐거나 그 반대.
    error WrongAssetMode();

    /// @notice 수령한 금액이 TOTAL_FIXED보다 작아 절대값 지급을 완료할 수 없음.
    error InsufficientAmount();

    /// @notice 수령자 또는 REMAINDER_RECIPIENT 전달 실패.
    error TransferFailed();

    /// @notice `flush()` 호출 시 잔액이 0.
    error NoBalance();

    // ---------------------------------------------------------------------
    // Constructor
    // ---------------------------------------------------------------------

    /// @param token              0 = ETH 인스턴스, 그 외 = ERC20.
    /// @param recipients         수령자 배열. 길이 >= 1.
    /// @param amounts            각자의 고정 지급액. 같은 길이, 합 > 0.
    /// @param remainderRecipient 잔여분 귀속 주소. address(0) 허용 (= 소각 의도).
    /// @param intentTag          off-chain 태그. bytes32(0) 허용.
    constructor(
        address token,
        address[] memory recipients,
        uint256[] memory amounts,
        address remainderRecipient,
        bytes32 intentTag
    ) {
        uint256 n = recipients.length;
        if (n == 0) revert EmptyRecipients();
        if (amounts.length != n) revert LengthMismatch();
        // REMAINDER_RECIPIENT가 자기 자신이면 자산 락. recipients와 동일한 이유로 차단.
        if (remainderRecipient == address(this)) revert SelfRecipient();

        uint256 sum = 0;
        for (uint256 i = 0; i < n; i++) {
            if (recipients[i] == address(this)) revert SelfRecipient();
            sum += amounts[i]; // 0.8+ checked: 총합 overflow면 revert.
            _recipients.push(recipients[i]);
            _amounts.push(amounts[i]);
        }
        if (sum == 0) revert ZeroTotalFixed();

        TOKEN = token;
        REMAINDER_RECIPIENT = remainderRecipient;
        INTENT_TAG = intentTag;
        TOTAL_FIXED = sum;
    }

    // ---------------------------------------------------------------------
    // External views
    // ---------------------------------------------------------------------

    function recipientsLength() external view returns (uint256) {
        return _recipients.length;
    }

    function recipientAt(uint256 i) external view returns (address recipient, uint256 amount) {
        return (_recipients[i], _amounts[i]);
    }

    // ---------------------------------------------------------------------
    // ETH 수령 경로
    // ---------------------------------------------------------------------

    receive() external payable {
        if (TOKEN != address(0)) revert WrongAssetMode();
        _distributeETH(msg.value);
    }

    // ---------------------------------------------------------------------
    // ERC20 수령 및 ETH 잔여분 수거 경로
    // ---------------------------------------------------------------------

    function flush() external {
        if (TOKEN == address(0)) {
            uint256 bal = address(this).balance;
            if (bal == 0) revert NoBalance();
            _distributeETH(bal);
        } else {
            uint256 bal = IERC20MinimalWithBalance(TOKEN).balanceOf(address(this));
            if (bal == 0) revert NoBalance();
            _distributeERC20(bal);
        }
    }

    // ---------------------------------------------------------------------
    // Internal distribution
    // ---------------------------------------------------------------------

    /// @dev 로직은 ETH/ERC20 동일. 호출 API만 다름.
    ///      1) received < TOTAL_FIXED면 InsufficientAmount revert
    ///      2) remainder = received - TOTAL_FIXED
    ///      3) emit FixedDistribution(... received, remainder ...)
    ///      4) for each recipient: send amount[i] + emit Paid
    ///      5) remainder > 0이면 REMAINDER_RECIPIENT에 remainder 전송 + emit Paid
    ///
    ///      step 1을 맨 먼저 두는 이유: 후에 수령자 루프 중간에 자금이 모자라
    ///      revert하면 partial state가 되기 쉽다. 선 체크로 즉시 revert해서 깔끔.
    function _distributeETH(uint256 received) private {
        if (received < TOTAL_FIXED) revert InsufficientAmount();
        uint256 remainder = received - TOTAL_FIXED;

        emit FixedDistribution(address(0), received, remainder, INTENT_TAG);

        uint256 n = _recipients.length;
        for (uint256 i = 0; i < n; i++) {
            _sendETH(_recipients[i], _amounts[i]);
        }

        if (remainder > 0) {
            _sendETH(REMAINDER_RECIPIENT, remainder);
        }
    }

    function _distributeERC20(uint256 received) private {
        if (received < TOTAL_FIXED) revert InsufficientAmount();
        uint256 remainder = received - TOTAL_FIXED;

        emit FixedDistribution(TOKEN, received, remainder, INTENT_TAG);

        uint256 n = _recipients.length;
        for (uint256 i = 0; i < n; i++) {
            _sendERC20(_recipients[i], _amounts[i]);
        }

        if (remainder > 0) {
            _sendERC20(REMAINDER_RECIPIENT, remainder);
        }
    }

    function _sendETH(address to, uint256 amount) private {
        (bool ok,) = to.call{ value: amount }("");
        if (!ok) revert TransferFailed();
        emit Paid(address(0), to, amount, INTENT_TAG);
    }

    function _sendERC20(address to, uint256 amount) private {
        bool ok = IERC20MinimalWithBalance(TOKEN).transfer(to, amount);
        if (!ok) revert TransferFailed();
        emit Paid(TOKEN, to, amount, INTENT_TAG);
    }
}
