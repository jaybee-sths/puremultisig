// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  LoggingForwarder — PureMultisig TO 어댑터의 레퍼런스 구현
 * =============================================================================
 *
 *  본 컨트랙트는 `extensions/adapters/` 하위 첫 확장으로, 이후 작성될 모든
 *  어댑터의 템플릿 역할을 한다. 기능 자체는 최소한으로 유지하면서도 아래
 *  규칙들을 **모두** 충족함으로써 "어댑터가 마땅히 갖춰야 할 모양"을
 *  코드로 보여주는 것이 목적이다.
 *
 *  배경 문서 (읽지 않고 이 파일을 수정하지 말 것):
 *    - spec/v1.md                                 (frozen core 스펙)
 *    - docs/extension-insights.md §2 (TO 어댑터)  (왜 이 패턴이 안전한가)
 *    - docs/extension-insights.md §2.2            (어댑터 필수조건 판정 트리)
 *    - CLAUDE.md §4.3                             (확장 추가 전 체크리스트)
 *    - spec/extensions/logging-forwarder-v1.md    (본 확장의 자체 스펙)
 *    - docs/extensions/logging-forwarder-rationale.md (왜 이렇게 설계했는가)
 *
 *
 *  용도
 *  ----
 *  PureMultisig 코어(`EphemeralMultisigSpend`)는 이벤트를 일절 발행하지
 *  않는다 — spec의 minimalism 선택이다(I1~I6 유지). 그러나 실운영에서는
 *  인텐트 단위로 "누구에게 얼마가 흘러갔는가"를 인덱싱해야 한다.
 *  LoggingForwarder는 볼트의 TO 자리에 앉아서
 *    (1) 자산을 수령하고
 *    (2) 이벤트를 발행하고
 *    (3) 최종 수령자에게 100% 포워딩한다.
 *  수수료는 없고, 경로만 한 번 더 거칠 뿐이다.
 *
 *
 *  왜 TO = LoggingForwarder가 볼트의 순수성을 해치지 않는가
 *  -----------------------------------------------------------
 *  볼트는 "TO 주소로 단일 transfer"만 본다. TO가 EOA든 컨트랙트든 의미
 *  차이는 없다. 서명자는 TO 주소에 대해 서명하므로, "이 주소가 어떤
 *  코드를 실행하는가"는 서명자의 off-chain 검증 책임이다. 따라서 어댑터
 *  도입은 볼트의 S/I 불변식을 건드리지 않고, 서명자의 신뢰 모델에만
 *  영향을 준다(handoff-notes.md §3.4와 동일 원리).
 *
 *  단, 그 대가로 어댑터 본인은 아래 조건들을 반드시 지켜야 한다:
 *   A. 모든 파라미터가 생성 시 immutable로 고정된다(상태 변화 불가).
 *   B. admin / owner / upgrade / pause가 일체 없다.
 *   C. 수수료·조건부 경로·외부 의존 없음(확정적 pass-through).
 *   D. 이벤트 외에 관찰 가능한 상태 누수 없음.
 *  본 파일은 이 네 조건을 모두 만족한다.
 *
 *
 *  ETH와 ERC20의 경로 비대칭(중요 — 반드시 읽을 것)
 *  --------------------------------------------------
 *  PureMultisig 볼트의 자산 전달 방식이 ETH와 ERC20에서 다르다:
 *    - ETH:   TO.call{value: AMOUNT}("")   → 수신자 receive()/fallback 실행
 *    - ERC20: IERC20.transfer(TO, AMOUNT)  → 수신자에게 훅 없음(표준 ERC20)
 *
 *  결과적으로:
 *    - ETH는 본 컨트랙트의 `receive()`가 볼트의 spend 트랜잭션 안에서
 *      자동 실행되어, 수령 즉시 forward + emit을 처리한다.
 *    - ERC20은 볼트의 transfer 이후 본 컨트랙트는 잔액이 "조용히" 늘어난
 *      상태가 된다. 누군가 `flush()`를 호출해 줘야 최종 포워딩이 완료된다.
 *      `flush()`는 permissionless(누구나 호출 가능)이므로 bundler·릴레이어·
 *      인덱서 누구든 트리거할 수 있다. 한 tx로 원자적 처리를 원한다면
 *      BundlerHelper를 상속한 변형 번들러에서 `vault.spend()` + `forwarder.flush()`를
 *      연속 호출하면 된다(path a의 자연스러운 확장, 예정된 "LoggingBundler").
 *
 *  ※ 이 비대칭은 LoggingForwarder의 한계가 아니라 core의 minimalism
 *     (IERC20Minimal이 transfer만 가짐)의 자연스러운 귀결이다.
 *     core를 건드리는 대신 periphery에서 두 단계로 처리하는 것이 §2 영역
 *     모델의 정확한 의도다.
 *
 *
 *  제한사항(의도된 것, 버그 아님)
 *  -------------------------------
 *   1. TOKEN != address(0) 인 ERC20 전용 인스턴스에 ETH를 보내면(예: 누군가의
 *      selfdestruct 잔액 투기) 그 ETH는 **영구히 락**된다. 복구 함수를
 *      의도적으로 두지 않았다 — 두는 순간 "누군가 호출 가능한 관리 함수"가
 *      생기므로 조건 B(no admin)가 깨진다. 서명자가 signer 셋에 이
 *      리스크를 인지하고 서명해야 한다.
 *   2. ERC20이 블랙리스트·수수료·rebase 특성을 가질 경우 `flush()`가 실패
 *      하거나 amount가 의도와 다르게 전달될 수 있다. 본 어댑터는 표준
 *      ERC20(transfer → bool)을 가정한다. 비표준 토큰용 어댑터는 별개
 *      폴더로 분리(예: extensions/adapters/non-standard-forwarder/).
 *   3. FINAL_RECIPIENT가 호출을 revert하거나 가스 한도 내에 receive를
 *      처리하지 못하면 본 컨트랙트의 `receive()`가 전체 tx를 revert
 *      시킨다 → 볼트의 spend도 revert → EXPIRES_AT 이전에 재시도 가능.
 *      이 경우 서명은 노출된 상태로 재사용 윈도우가 열리므로, 운영에서는
 *      EXPIRES_AT을 짧게 두는 것이 좋다(docs/extension-insights.md §7.2).
 *
 *
 *  이벤트 해석 가이드(인덱서 작성자용)
 *  ------------------------------------
 *  event Forwarded(token, finalRecipient, amount, intentTag)
 *    - token:          address(0) = ETH 경로. 나머지는 ERC20 컨트랙트 주소.
 *    - finalRecipient: 실제 자산을 받은 주소(본 컨트랙트가 아니라 그 너머).
 *    - amount:         실제로 포워딩된 금액. ERC20 flush의 경우 본 컨트랙트
 *                      잔액 전액이 이벤트의 amount가 된다(볼트가 보낸 AMOUNT
 *                      와 같은 값이 "정상", 차이가 나면 fee-on-transfer 같은
 *                      비표준 토큰 또는 추가 입금 흔적으로 의심).
 *    - intentTag:      볼트 인텐트의 off-chain 식별자. 서명자가 생성 시
 *                      임의 bytes32로 지정(예: keccak256("2026-Q2-payroll-3")).
 *                      bytes32(0)면 태그 없음으로 해석.
 *  -------------------------------------------------------------------------
 */

/// @dev ERC20 최소 서피스. PureMultisig core의 IERC20Minimal은 `transfer`만
///      노출하는데, 본 어댑터의 `flush()` 경로는 `balanceOf`가 필요하므로
///      본 파일 안에 국소 인터페이스를 둔다. core 라이브러리를 건드리는
///      것보다 확장 쪽에 복사본을 두는 편이 §2 영역 경계를 유지한다.
interface IERC20MinimalWithBalance {
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address who) external view returns (uint256);
}

/// @title LoggingForwarder
/// @notice PureMultisig 인텐트의 수령자(TO)로 쓰이는 pass-through 어댑터.
///         자산을 받아 이벤트를 발행한 뒤 전량을 `FINAL_RECIPIENT`에게 포워딩한다.
/// @dev 상태 변수 없음. 모든 파라미터는 immutable. admin/upgrade/pause 전무.
contract LoggingForwarder {
    // ---------------------------------------------------------------------
    // Immutables — 생성자에서 고정된 뒤 변경 불가
    // ---------------------------------------------------------------------

    /// @notice 포워딩 대상 자산. address(0)이면 ETH 전용 인스턴스.
    /// @dev ETH와 ERC20 인스턴스는 **별개 주소**로 따로 배포한다. 한 인스턴스가
    ///      두 경로를 겸하지 않는다 — 서명자가 "TO 주소" 하나로 자산 종류까지
    ///      commit하는 편이 의도 고정성이 더 강하기 때문.
    address public immutable TOKEN;

    /// @notice 어댑터가 받은 자산 전액을 최종 전달할 주소.
    /// @dev EOA든 다른 컨트랙트든 상관없으나, 업그레이더블 컨트랙트를 여기에
    ///      두면 "서명자가 동의한 행동"이 바뀔 수 있어 어댑터 체인 전체의
    ///      신뢰 경계가 넓어진다(§7.1).
    address public immutable FINAL_RECIPIENT;

    /// @notice Off-chain 인덱서가 이벤트를 그룹핑할 때 쓰는 임의 태그.
    /// @dev 온체인 로직과 무관. 인덱서는 `indexed` 필터로 이 값에 매칭한다.
    ///      bytes32(0) 허용 — "태그 없음"을 의미.
    bytes32 public immutable INTENT_TAG;

    // ---------------------------------------------------------------------
    // Events
    // ---------------------------------------------------------------------

    /// @notice 자산이 최종 수령자에게 포워딩된 순간 발행.
    /// @param token          address(0) = ETH, 나머지 = ERC20 주소
    /// @param finalRecipient 실제 자산을 받은 주소
    /// @param amount         실제 포워딩 금액
    /// @param intentTag      인텐트 그룹핑 태그(없으면 bytes32(0))
    event Forwarded(address indexed token, address indexed finalRecipient, uint256 amount, bytes32 indexed intentTag);

    // ---------------------------------------------------------------------
    // Errors
    // ---------------------------------------------------------------------

    /// @notice ETH 인스턴스(TOKEN==0)로 구성됐는데 ERC20 경로로 호출되었거나,
    ///         그 반대인 경우.
    error WrongAssetMode();

    /// @notice 최종 수령자에게 전달하는 ETH/ERC20 호출이 실패.
    error TransferFailed();

    /// @notice `flush()` 호출 시 어댑터 잔액이 0이라 포워딩할 것이 없음.
    error NoBalance();

    // ---------------------------------------------------------------------
    // Constructor
    // ---------------------------------------------------------------------

    /// @param token          address(0) = ETH 인스턴스. 그 외 = ERC20 컨트랙트.
    /// @param finalRecipient 최종 수령자.
    /// @param intentTag      off-chain 그룹핑용 태그. 없으면 bytes32(0) 전달.
    constructor(address token, address finalRecipient, bytes32 intentTag) {
        // 주의: finalRecipient == address(0) 체크를 일부러 넣지 않는다.
        // 서명자가 address(0)으로 서명했다면 그것 자체가 의도라고 간주
        // (burn 패턴 등). immutable 필드는 생성자에서 "검증자"의 역할을
        // 하지 않는 편이 유연하다 — 볼트 자체도 같은 철학이다.
        TOKEN = token;
        FINAL_RECIPIENT = finalRecipient;
        INTENT_TAG = intentTag;
    }

    // ---------------------------------------------------------------------
    // ETH 수령 경로
    // ---------------------------------------------------------------------

    /// @notice 볼트 또는 임의 주소로부터 ETH 수신 시 자동 트리거.
    /// @dev 볼트의 ETH 경로는 `TO.call{value: AMOUNT}("")`로 본 함수를 실행시킨다.
    ///      ERC20 전용 인스턴스에 ETH가 들어오면 revert — 의도 불일치 상황이므로
    ///      자금을 되돌리는 것이 안전하다(볼트 tx 전체가 revert되므로 자금은
    ///      원위치). EXPIRES_AT 이전에 서명자는 올바른 어댑터를 TO로 한 새
    ///      인텐트로 재시도할 수 있다.
    receive() external payable {
        if (TOKEN != address(0)) revert WrongAssetMode();
        _forwardETH(msg.value);
    }

    // ---------------------------------------------------------------------
    // ERC20 수령 및 ETH 잔여분 수거 경로
    // ---------------------------------------------------------------------

    /// @notice 어댑터에 쌓인 자산 전액을 최종 수령자에게 포워딩.
    /// @dev  ERC20의 경우: 볼트의 `IERC20.transfer`는 수신자 훅을 쏘지 않으므로,
    ///       누군가 이 함수를 한 번 불러줘야 비로소 포워딩이 완료된다. 호출자는
    ///       누구든 가능(permissionless) — 의도적 관찰자(릴레이어·인덱서·bundler)에게
    ///       인센티브가 있다면 자동 호출 경제가 성립한다.
    ///
    ///       ETH의 경우: 정상 플로우에서는 `receive()`가 즉시 처리하므로
    ///       이 함수가 불릴 일이 없지만, 볼트가 과잉 funded되어 `selfdestruct`
    ///       잔액이 넘어왔거나 제3자가 직접 ETH를 송금한 경우 잔액이 쌓일 수
    ///       있다. 그때 이 함수로 회수하여 최종 수령자에게 전달한다.
    ///
    ///       어느 경로든 `Forwarded` 이벤트는 동일하게 발행된다 — 인덱서가
    ///       ETH/ERC20을 구분할 수 있도록 `token` 필드를 쓰면 된다.
    function flush() external {
        if (TOKEN == address(0)) {
            uint256 bal = address(this).balance;
            if (bal == 0) revert NoBalance();
            _forwardETH(bal);
        } else {
            uint256 bal = IERC20MinimalWithBalance(TOKEN).balanceOf(address(this));
            if (bal == 0) revert NoBalance();
            // ERC20 표준: transfer는 bool 반환. USDT처럼 반환값이 없는
            // 토큰은 본 경로에서 ABI 디코딩 실패로 자동 revert → 비표준
            // 토큰용 어댑터는 별도 폴더로 분리해야 한다(§제한사항 2).
            bool ok = IERC20MinimalWithBalance(TOKEN).transfer(FINAL_RECIPIENT, bal);
            if (!ok) revert TransferFailed();
            emit Forwarded(TOKEN, FINAL_RECIPIENT, bal, INTENT_TAG);
        }
    }

    // ---------------------------------------------------------------------
    // Internal helpers
    // ---------------------------------------------------------------------

    /// @dev ETH 전달 + 이벤트 발행 공통 경로. `receive()`와 `flush()`가 공유.
    function _forwardETH(uint256 amount) private {
        (bool ok,) = FINAL_RECIPIENT.call{ value: amount }("");
        if (!ok) revert TransferFailed();
        emit Forwarded(address(0), FINAL_RECIPIENT, amount, INTENT_TAG);
    }
}
