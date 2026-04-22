// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  FlexFlushBundler — flex 가족용 flush 번들러
 * =============================================================================
 *
 *  flex vault의 single-use release에 adapter flush를 덧붙여 한 트랜잭션에 묶는다.
 *  v1 ephemeral 가족의 `FlushBundler`와 기능적으로 대응하나, flex는 `to`가 spend
 *  시점 인자이므로 본 번들러도 `to`를 명시적으로 받아 vault에 전달한다.
 *
 *
 *  왜 필요한가
 *  -----------
 *  flex vault 자체의 `deploy + spend(to, …)`는 `FlexBundlerHelper`가 이미 제공한다.
 *  그러나 수령자 `to`가 FixedSplitter / Splitter / LoggingForwarder 같은 ERC20
 *  pass-through 어댑터인 경우, vault의 ERC20 transfer 이후 어댑터의 `flush()`를
 *  호출해야 실제 분배·이벤트가 완료된다. 두 호출 사이에 관찰 가능한 중간 상태가
 *  없어야 하는 운영 시나리오에서 본 번들러를 쓴다.
 *
 *
 *  축 2 (custody) 시나리오의 릴리스 경로
 *  --------------------------------------
 *  Model 3(docs/scenarios/p2p-trading-platform.md §…)에서 릴리스·환불 방향이
 *  분쟁 결과에 따라 갈릴 때, 릴리스 방향은 수수료 공제가 붙는 FixedSplitter를
 *  `to`로, 환불 방향은 FixedSplitter 없이 단순 `to=B_addr` 등을 쓴다. 본
 *  번들러는 어느 방향이든 `to`가 flush 가능한 어댑터면 원자 처리한다.
 *
 *
 *  배경 문서
 *    - spec/v2.md                                                           (flex 스펙)
 *    - extensions/models/flex-custody/README.md                             (모델 README)
 *    - extensions/models/ephemeral-escrow/bundlers/flush-bundler/FlushBundler.sol
 *                                                                           (v1 대응 번들러)
 *
 *
 *  제한사항 (의도된 것)
 *    1. 어댑터가 `flush()` 시그니처를 제공하지 않으면 사용 불가. 공식 3종
 *       어댑터(LoggingForwarder/Splitter/FixedSplitter)는 모두 지원.
 *    2. flex vault의 `spend`가 `to`에 자산을 전달하므로, flush 대상 어댑터는
 *       통상 `to`와 같다. 체이닝 시나리오에서는 다를 수도 있으며, 호출자가
 *       명시적으로 지정한다(`adapter` 파라미터).
 *    3. 본 번들러는 상태 없음 · admin 없음 · 이벤트 없음. FlushBundler와 동일 철학.
 * =============================================================================
 */

import { FlexibleMultisigSpend } from "../../../../../src/vaults/flex/FlexibleMultisigSpend.sol";

/// @dev 어댑터에서 구현되어야 하는 최소 인터페이스. 본 번들러는 어댑터 타입을
///      모르며 이 시그니처만 호출.
interface IFlushable {
    function flush() external;
}

/// @title FlexFlushBundler
/// @notice flex vault의 deploy + spend(to, …) + adapter.flush를 한 tx에 묶는다.
contract FlexFlushBundler {
    /// @notice CREATE2 실패.
    error DeployFailed();

    /// @notice deploy + spend + flush를 한 tx에 실행.
    /// @param salt     CREATE2 salt
    /// @param initCode 볼트 배포 바이트코드 (flex: `to` 미포함)
    /// @param to       이번 spend의 수령자. vault의 `spend` 인자로 전달되며 digest에
    ///                 포함되어 서명과 바인딩되어야 함. `to`가 서명된 값과 다르면
    ///                 vault 내 merkle proof 검증에서 revert.
    /// @param sigs     m-of-n 서명
    /// @param proofs   서명자별 Merkle proof
    /// @param adapter  flush()를 호출할 대상 어댑터 주소. 보통 `to`와 일치하나
    ///                 체이닝 시나리오에서는 다를 수 있음.
    /// @return vault   배포된 볼트 주소
    function deployAndSpendThenFlush(
        bytes32 salt,
        bytes calldata initCode,
        address to,
        bytes[] calldata sigs,
        bytes32[][] calldata proofs,
        address adapter
    )
        external
        returns (address vault)
    {
        assembly {
            let ptr := mload(0x40)
            let len := initCode.length
            calldatacopy(ptr, initCode.offset, len)
            vault := create2(0, ptr, len, salt)
        }
        if (vault == address(0)) revert DeployFailed();

        FlexibleMultisigSpend(vault).spend(to, sigs, proofs);

        IFlushable(adapter).flush();
    }
}
