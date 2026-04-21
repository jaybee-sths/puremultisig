// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  Splitter — 비율 분배 TO 어댑터
 * =============================================================================
 *
 *  LoggingForwarder가 "TO 어댑터의 최소 형태"였다면, Splitter는 **같은 패턴이
 *  복잡도가 커져도 유지됨**을 보여주는 두 번째 레퍼런스 구현이다. 역할은:
 *    (1) 볼트로부터 단일 자산 이체를 수령
 *    (2) 생성 시점에 고정된 (recipients, shares) 비율에 따라 N명에게 분배
 *    (3) 각 지급 건마다 Paid 이벤트 + 분배 1회당 Split 이벤트 발행
 *    (4) 컨트랙트에 잔액이 남지 않도록 dust(정수 연산 잔여분)를 회수
 *
 *
 *  배경 문서 (읽지 않고 이 파일을 수정하지 말 것)
 *    - spec/v1.md                              (frozen core 스펙)
 *    - docs/extension-insights.md §2           (어댑터 패턴 철학)
 *    - docs/extension-insights.md §2.2         (필수조건 판정 트리)
 *    - CLAUDE.md §4.3                          (확장 추가 전 체크리스트)
 *    - spec/extensions/splitter-v1.md          (정식 스펙, L1~L7)
 *    - docs/extensions/splitter-rationale.md   (설계 근거)
 *    - extensions/adapters/logging-forwarder/LoggingForwarder.sol
 *                                              (이전 어댑터 레퍼런스 — 동일 철학)
 *
 *
 *  LoggingForwarder와의 공통점 · 차이점
 *  -------------------------------------
 *  [같음]
 *    * TO 자리에 앉는 pass-through 어댑터
 *    * TOKEN / INTENT_TAG 바인딩, ETH는 receive() 자동, ERC20은 flush() 수동
 *    * admin / owner / upgrade / pause / fee 전무
 *    * 수령 금액 == 포워딩 금액 (분배 후 잔액 0)
 *
 *  [다름]
 *    * 수령자가 N명. 각자 shares[i]/totalShares 비율로 수령
 *    * 정수 연산으로 dust가 남음 → recipients[0]에게 가산
 *    * 이벤트가 2종 (Split 요약 + Paid 개별)
 *    * 배열 immutable 제약이 있어 storage를 쓰되, 생성자 외에서 변경 불가
 *
 *
 *  배열 "immutable"에 관하여
 *  -------------------------
 *  Solidity의 `immutable` 키워드는 primitive 타입에만 적용 가능하므로
 *  address[]/uint256[]는 storage에 두는 수밖에 없다. 그러나 **setter가 전혀
 *  없으면** 그 storage 슬롯은 배포 후 변경 불가능하다 — 의미적으로는
 *  immutable과 동치다.
 *
 *  본 컨트랙트는:
 *    (a) 생성자에서 `_recipients`, `_shares`에 1회 기록
 *    (b) 이후 어떤 함수도 이 슬롯을 수정하지 않음 (정적 분석 가능)
 *    (c) 합산값인 `TOTAL_SHARES`만 진짜 `immutable`로 캐싱 — 분배 경로의
 *        가스 절감 + "총합이 생성 후 변하지 않음"의 의미적 앵커
 *
 *  서명자는 TO 주소(= 본 인스턴스의 CREATE2 결정 주소)에 대해 서명하므로,
 *  그 주소에 박힌 코드와 생성자 인자(= storage 초기값)가 곧 서명 대상이다.
 *  같은 recipients/shares/token/tag의 배포는 CREATE2 salt만 바꾸어도 생성자
 *  인자가 같으면 동일 주소로 결정됨 → 인텐트 고정성은 보존.
 *
 *
 *  Dust 처리
 *  ---------
 *  `X * s[i] / S` 정수 나눗셈 때문에 분배 후 `X - sum(allocations[i])` 만큼
 *  wei 단위 잔여가 남는다(최대 N-1 wei, 단 s_i·X의 소인수에 따라 더 작을 수도).
 *  **dust는 항상 `recipients[0]`에게 귀속**된다. 이유:
 *    - 예측 가능(항상 같은 규칙) → 서명자가 "0번이 dust-holder"를 명시적으로 합의
 *    - 구현 단순(별도 DUST_RECIPIENT immutable을 두지 않아도 됨)
 *    - 소액(wei 단위)이라 비대칭성은 무시 가능. 운영에서는 0번을 dust에 대해
 *      관대한 당사자(treasury 등)로 두는 관례.
 *
 *  dust != 0이면 revert하는 엄격 모드는 채택하지 않았다 — 서명자가 매 인텐트
 *  마다 shares 합이 amount의 약수가 되도록 설계해야 해서 UX가 나쁨.
 *
 *
 *  제한사항 (의도된 것, 버그 아님)
 *  ------------------------------
 *   1. 비표준 ERC20 비호환 (USDT bool 미반환 / fee-on-transfer / rebase).
 *      LoggingForwarder와 동일한 이유.
 *   2. 수령자 중 하나라도 revert하면 분배 tx 전체 revert. 이 경우 ETH 경로는
 *      볼트 spend도 revert → 서명 재사용 윈도우 발생(docs/extension-insights.md §7.2).
 *      ERC20 경로는 볼트 spend는 성공했으나 flush 실패 → 어댑터가 자금을 담은
 *      채 멈춤. 수령자 수정을 위해 "새 Splitter 인스턴스"로 옮기는 옵션은 없고
 *      (admin 없음 원칙), 결국 수령자 전부가 정상화되기를 기다리거나 자산이
 *      락된다. 서명자는 수령자 선정에 각별히 주의.
 *   3. 수령자에 본 컨트랙트 자신을 포함시키면 자기 참조로 자산이 꼬인다.
 *      생성자에서 간단 검사로 차단.
 *   4. `shares[i] == 0`은 허용(수령자는 그대로 명단에 남되 할당=0).
 *      인덱싱 관점에서 "이 주소는 분배에 참여하지만 이번 구성에서는 0%"
 *      라는 해석이 가능하기 때문.
 * =============================================================================
 */

/// @dev ERC20 최소 서피스. LoggingForwarder와 동일 이유로 확장 쪽에 국소 정의.
interface IERC20MinimalWithBalance {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

/// @title Splitter
/// @notice PureMultisig 인텐트 수령자로 쓰이는 비율 분배 pass-through 어댑터.
contract Splitter {
    // ---------------------------------------------------------------------
    // Immutables / constructor-set storage
    // ---------------------------------------------------------------------

    /// @notice 분배 대상 자산. address(0) = ETH 인스턴스.
    address public immutable TOKEN;

    /// @notice Off-chain 인덱서 그룹핑 태그. bytes32(0) 허용.
    bytes32 public immutable INTENT_TAG;

    /// @notice shares 배열의 합. 진짜 immutable로 캐싱.
    /// @dev 생성자에서 sum(_shares) == TOTAL_SHARES 불변식을 성립시킨 뒤
    ///      분배 경로(`_distribute`)가 이 값을 denominator로 사용한다.
    uint256 public immutable TOTAL_SHARES;

    /// @dev 수령자 목록. 생성자에서 1회 기록되고 이후 수정 함수 없음.
    ///      Solidity는 동적 배열을 immutable로 선언할 수 없어 storage를 쓴다.
    ///      `recipientAt`, `recipientsLength` 뷰 함수로 외부 공개.
    address[] internal _recipients;

    /// @dev 각 수령자의 비율. _recipients[i]에 대응.
    uint256[] internal _shares;

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------

    /// @notice 1회 분배의 요약. Paid 이벤트 N개와 쌍을 이룬다.
    /// @param token        address(0) = ETH
    /// @param totalAmount  분배 전 수령한 총 금액(dust 포함)
    /// @param intentTag    생성 시 고정된 태그
    event Split(address indexed token, uint256 totalAmount, bytes32 indexed intentTag);

    /// @notice 개별 수령자에게 전달된 금액. dust 포함(= recipients[0]의 amount는
    ///         명목 할당 + dust).
    event Paid(address indexed token, address indexed recipient, uint256 amount, bytes32 indexed intentTag);

    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    /// @notice 생성자 검증 실패들.
    error EmptyRecipients();
    error LengthMismatch();
    error ZeroTotalShares();
    error SelfRecipient();

    /// @notice ETH 인스턴스에 ERC20 경로, 또는 그 반대.
    error WrongAssetMode();

    /// @notice 수령자에게 전달 실패 (ETH call 또는 ERC20 transfer=false).
    error TransferFailed();

    /// @notice `flush()` 호출 시 분배할 잔액이 0.
    error NoBalance();

    // ---------------------------------------------------------------------
    // Constructor
    // ---------------------------------------------------------------------

    /// @param token       address(0) = ETH 인스턴스. 그 외 = ERC20 주소.
    /// @param recipients  수령자 배열. 길이 >= 1.
    /// @param shares      비율 배열. recipients와 같은 길이. 합 > 0.
    /// @param intentTag   off-chain 그룹핑 태그, bytes32(0) 허용.
    constructor(address token, address[] memory recipients, uint256[] memory shares, bytes32 intentTag) {
        uint256 n = recipients.length;
        if (n == 0) revert EmptyRecipients();
        if (shares.length != n) revert LengthMismatch();

        uint256 sum = 0;
        for (uint256 i = 0; i < n; i++) {
            // 자기 참조 차단. 생성자가 아직 배포 주소를 모른다고 생각하기 쉬우나,
            // `address(this)`는 생성자 실행 시점에 이미 최종 배포 주소로 확정돼
            // 있다(CREATE/CREATE2 모두). 따라서 이 검사는 정상 동작한다.
            if (recipients[i] == address(this)) revert SelfRecipient();
            sum += shares[i];
            _recipients.push(recipients[i]);
            _shares.push(shares[i]);
        }
        if (sum == 0) revert ZeroTotalShares();

        TOKEN = token;
        TOTAL_SHARES = sum;
        INTENT_TAG = intentTag;
    }

    // ---------------------------------------------------------------------
    // External views
    // ---------------------------------------------------------------------

    /// @notice 수령자 수.
    function recipientsLength() external view returns (uint256) {
        return _recipients.length;
    }

    /// @notice i번째 수령자와 해당 비율.
    function recipientAt(uint256 i) external view returns (address recipient, uint256 share) {
        return (_recipients[i], _shares[i]);
    }

    // ---------------------------------------------------------------------
    // ETH 수령 경로
    // ---------------------------------------------------------------------

    /// @notice ETH 수신 즉시 분배 실행. ERC20 인스턴스에 들어오면 revert.
    receive() external payable {
        if (TOKEN != address(0)) revert WrongAssetMode();
        _distributeETH(msg.value);
    }

    // ---------------------------------------------------------------------
    // ERC20 수령 및 ETH 잔여분 수거
    // ---------------------------------------------------------------------

    /// @notice 어댑터에 쌓인 자산 전액을 규칙대로 분배.
    /// @dev  LoggingForwarder.flush()와 동일한 이유로 permissionless.
    ///       ERC20 2단계 패턴: 볼트 transfer는 훅을 안 쏘므로 누군가 이 함수를
    ///       호출해 줘야 분배가 완료된다. 원자화는 향후 LoggingBundler/SplitterBundler
    ///       같은 번들러 변형이 담당.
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
    // Internal distribution logic
    // ---------------------------------------------------------------------

    /// @dev ETH 분배 공통 경로. receive()와 flush() ETH 모두 이걸 호출.
    ///      실패 시 revert — 모 아니면 도(partial 분배 금지 — 자산 일부가 락되는
    ///      사고를 원천 차단).
    function _distributeETH(uint256 totalAmount) private {
        uint256 n = _recipients.length;
        uint256 distributed = 0;

        // 먼저 Split 요약 이벤트. 이후 Paid 이벤트들이 연속 발행된다 — 인덱서는
        // Split 이벤트를 구분자로 사용해 같은 분배의 Paid들을 그룹핑할 수 있다.
        emit Split(address(0), totalAmount, INTENT_TAG);

        // recipients[0]은 맨 마지막에 처리. 그래야 `totalAmount - distributed`로
        // dust를 한 번에 흡수시킬 수 있다. 수학적으로는 어느 순서로 해도 되지만
        // 이 구조가 가장 단순.
        for (uint256 i = 1; i < n; i++) {
            uint256 portion = (totalAmount * _shares[i]) / TOTAL_SHARES;
            distributed += portion;
            _sendETH(_recipients[i], portion);
        }

        // 0번은 명목 할당 + dust를 모두 흡수. 수학적으로 `totalAmount - distributed`는
        // `totalAmount * shares[0] / TOTAL_SHARES + dust`와 같다.
        uint256 firstAmount = totalAmount - distributed;
        _sendETH(_recipients[0], firstAmount);
    }

    /// @dev ERC20 분배. _distributeETH와 로직 동일, 호출 API만 다름.
    function _distributeERC20(uint256 totalAmount) private {
        uint256 n = _recipients.length;
        uint256 distributed = 0;

        emit Split(TOKEN, totalAmount, INTENT_TAG);

        for (uint256 i = 1; i < n; i++) {
            uint256 portion = (totalAmount * _shares[i]) / TOTAL_SHARES;
            distributed += portion;
            _sendERC20(_recipients[i], portion);
        }

        uint256 firstAmount = totalAmount - distributed;
        _sendERC20(_recipients[0], firstAmount);
    }

    function _sendETH(address to, uint256 amount) private {
        // 0 전송도 call에 허용되므로 zero-guard는 두지 않는다(shares[i]==0 케이스
        // 자연스럽게 처리됨). 단, 이벤트는 amount 그대로 발행되어 0이 찍힘 —
        // "이 주소는 명단에 있으나 이번 분배는 0"이라는 정보가 된다.
        (bool ok,) = to.call{ value: amount }("");
        if (!ok) revert TransferFailed();
        emit Paid(address(0), to, amount, INTENT_TAG);
    }

    function _sendERC20(address to, uint256 amount) private {
        // ERC20.transfer(to, 0)은 표준상 허용되나 일부 토큰은 revert한다.
        // 표준을 따르는 토큰만 지원한다는 본 어댑터의 가정 하에 가드 없이 진행.
        bool ok = IERC20MinimalWithBalance(TOKEN).transfer(to, amount);
        if (!ok) revert TransferFailed();
        emit Paid(TOKEN, to, amount, INTENT_TAG);
    }
}
