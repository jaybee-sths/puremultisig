// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  FlushBundler — 세 번째 번들러. spend 직후 어댑터 flush를 원자적으로 실행
 * =============================================================================
 *
 *  어댑터 3종(LoggingForwarder / Splitter / FixedSplitter)의 **ERC20 경로**는
 *  모두 공통적으로 2단계 구조를 가진다:
 *      Stage 1: 볼트 → 어댑터로 ERC20 transfer (ERC20 표준은 수신자 훅이 없음)
 *      Stage 2: 누군가 어댑터.flush() 호출 → 실제 분배·이벤트 발행
 *
 *  이 두 단계가 같은 tx에 들어있지 않으면 중간 상태(어댑터가 자산을 들고 정지)가
 *  외부에 관찰되며, 누가 flush를 호출할지 off-chain 조율이 필요하다. FlushBundler는
 *  `BundlerHelper.deployAndSpend`를 확장해 **같은 tx 안에서** 지정된 어댑터의
 *  `flush()`를 호출한다 → 관찰 가능한 중간 상태 window = 0.
 *
 *
 *  플로우
 *  ------
 *      caller (보통 path c 사전-펀딩된 시나리오):
 *          deployAndSpendThenFlush(salt, initCode, sigs, proofs, adapter)
 *              ├─ CREATE2 deploy vault
 *              ├─ vault.spend(sigs, proofs)     → 어댑터로 ERC20 전송
 *              └─ adapter.flush()               → 분배 + 이벤트
 *
 *
 *  보편 호환성: IFlushable 인터페이스 매칭
 *  ----------------------------------------
 *  어댑터 3종은 모두 `function flush() external`를 외부에 노출한다. 본 번들러는
 *  해당 시그니처만 요구 — 특정 어댑터 타입에 결합되지 않으며 향후 어댑터가 추가돼도
 *  자동 호환.
 *
 *
 *  배경 문서
 *    - spec/v1.md                                    (frozen core 스펙)
 *    - docs/extension-insights.md §3                 (Bundler 계층 확장)
 *    - CLAUDE.md §4.3                                (확장 추가 체크리스트)
 *    - extensions/models/ephemeral-escrow/bundlers/flush-bundler/README.md   (상세 · strict flush · 체이닝)
 *    - extensions/common/adapters/logging-forwarder/        (어댑터 1호)
 *    - extensions/common/adapters/splitter/                 (어댑터 2호)
 *    - extensions/common/adapters/fixed-splitter/           (어댑터 3호)
 *
 *
 *  사용 시나리오
 *  -------------
 *  (a) ERC20 path c: 사용자가 볼트 예측 주소로 직접 ERC20 transfer → FlushBundler
 *      호출. 가장 단순한 패턴, 본 번들러가 주요 타깃.
 *  (b) ETH 어댑터 + 초과 입금: DepositBundler로 입금했는데 어댑터에 잔여 ETH가 남은
 *      경우, FlushBundler로 뒤처리. 단 flush()가 NoBalance로 revert할 가능성 있음
 *      (잔여 0이면) — 호출 전 관찰 필요.
 *  (c) 향후 PermitBundler와의 조합은 별개 번들러(PermitFlushBundler)로 구현 예정.
 *
 *
 *  엄격 모드 (all-or-nothing)
 *  --------------------------
 *  flush()가 revert하면 본 번들러 호출 전체가 revert된다. "spend 성공 + flush 실패"
 *  를 허용하면 자산이 어댑터에 락될 수 있으므로, 의도적으로 엄격 모드 선택.
 *  반대로 관대 모드(flush 실패를 swallow)를 원한다면 BundlerHelper + 별도 flush tx
 *  조합을 쓰면 됨.
 *
 *
 *  제한사항 (의도된 것)
 *  --------------------
 *   1. 볼트 funding은 본 번들러가 처리하지 않는다. 사전-펀딩(path c) 전제.
 *      - ETH 인텐트: 사용자가 DepositBundler로 대신 처리하거나 path c 직접 펀딩
 *      - ERC20 인텐트: 사용자가 예측 주소로 직접 transfer
 *      - permit 경로 원자화는 향후 PermitFlushBundler 필요
 *   2. 어댑터가 `flush()` 시그니처를 제공하지 않으면 사용 불가.
 *      PureMultisig 공식 어댑터 3종은 모두 지원.
 * =============================================================================
 */

import { EphemeralMultisigSpend } from "../../../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";

/// @dev 어댑터에서 구현되어야 하는 최소 인터페이스.
///      본 번들러는 어댑터 타입을 모르며 이 시그니처만 호출.
interface IFlushable {
    function flush() external;
}

/// @title FlushBundler
/// @notice deploy + spend + adapter.flush를 한 tx에 묶어 어댑터 ERC20 2단계
///         문제의 원자성을 확보하는 번들러.
contract FlushBundler {
    /// @notice CREATE2 실패.
    error DeployFailed();

    /// @notice deploy + spend + flush를 한 tx에 실행.
    /// @param salt     CREATE2 salt
    /// @param initCode 볼트 배포 바이트코드
    /// @param sigs     m-of-n 서명
    /// @param proofs   서명자별 Merkle proof
    /// @param adapter  flush()를 호출할 대상 어댑터 주소. 보통 intent의 TO와
    ///                 일치하지만, 체이닝 시나리오(예: FixedSplitter의 REMAINDER가
    ///                 Splitter 인스턴스)에서는 TO와 다른 주소일 수도 있다.
    ///                 오프체인에서 명시적으로 지정.
    /// @return vault   배포된 볼트 주소
    function deployAndSpendThenFlush(
        bytes32 salt,
        bytes calldata initCode,
        bytes[] calldata sigs,
        bytes32[][] calldata proofs,
        address adapter
    )
        external
        returns (address vault)
    {
        // 1. CREATE2 배포. BundlerHelper·다른 번들러들과 동일.
        assembly {
            let ptr := mload(0x40)
            let len := initCode.length
            calldatacopy(ptr, initCode.offset, len)
            vault := create2(0, ptr, len, salt)
        }
        if (vault == address(0)) revert DeployFailed();

        // 2. spend — 볼트가 서명 검증 + TO(= 보통 어댑터)로 전송 + selfdestruct.
        EphemeralMultisigSpend(vault).spend(sigs, proofs);

        // 3. 어댑터 flush — ERC20 경로는 여기서 실제 분배가 이뤄지고 이벤트가 발행된다.
        //    어댑터가 revert하면 본 호출 전체 revert (엄격 모드).
        IFlushable(adapter).flush();
    }
}
