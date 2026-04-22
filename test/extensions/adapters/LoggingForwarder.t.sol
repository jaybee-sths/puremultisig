// SPDX-License-Identifier: 0BSD
pragma solidity =0.8.26;

/*
 * =============================================================================
 *  LoggingForwarder 테스트 — 확장 테스트 레이아웃의 레퍼런스
 * =============================================================================
 *
 *  본 파일은 `extensions/common/adapters/logging-forwarder/`의 동작을 검증함과 동시에
 *  "확장 테스트가 어떻게 생겨야 하는가"의 첫 예시 역할을 한다. 이후 확장을
 *  추가할 때 이 레이아웃을 참고하도록 한다:
 *
 *    1. 섹션을 3단으로 나눈다 — Unit / Error paths / E2E-with-core
 *    2. E2E-with-core 블록은 실제 PureMultisig 볼트를 배포하고 bundler로
 *       spend까지 돌려 확장이 core와 정상 통합되는지 확인한다 — 이게 있어야
 *       `FOUNDRY_PROFILE=all forge test` 잡이 의미가 있다.
 *    3. core test helpers(`test/helpers/`)는 재사용한다 — 각 확장이 자체
 *       harness를 만들 필요 없다.
 * =============================================================================
 */

import { Test } from "forge-std/Test.sol";
import { LoggingForwarder } from "../../../extensions/common/adapters/logging-forwarder/LoggingForwarder.sol";
import { ERC20Mock } from "../../helpers/ERC20Mock.sol";

// E2E 섹션에서만 사용 — core 컨트랙트 import는 상위 경로로 거슬러 올라간다.
import { BundlerHelper } from "../../../src/vaults/ephemeral/BundlerHelper.sol";
import { EphemeralMultisigSpend } from "../../../src/vaults/ephemeral/EphemeralMultisigSpend.sol";
import { PureMultisigFactory } from "../../../src/vaults/ephemeral/MultisigFactory.sol";
import { MerkleHelper } from "../../helpers/MerkleHelper.sol";
import { VaultHarness } from "../../helpers/VaultHarness.sol";

contract LoggingForwarderTest is Test {
    // 이벤트 시그니처는 대상 컨트랙트와 동일하게 재선언해야 vm.expectEmit에서
    // 인식된다(Solidity abi.encode 기반 매칭).
    event Forwarded(address indexed token, address indexed finalRecipient, uint256 amount, bytes32 indexed intentTag);

    address internal constant FINAL = address(0xF1);
    bytes32 internal constant TAG = keccak256("logging-forwarder-poc");

    // --- Unit: constructor / immutables ---------------------------------------

    function test_immutables_eth() public {
        LoggingForwarder f = new LoggingForwarder(address(0), FINAL, TAG);
        assertEq(f.TOKEN(), address(0));
        assertEq(f.FINAL_RECIPIENT(), FINAL);
        assertEq(f.INTENT_TAG(), TAG);
    }

    function test_immutables_erc20() public {
        ERC20Mock t = new ERC20Mock();
        LoggingForwarder f = new LoggingForwarder(address(t), FINAL, bytes32(0));
        assertEq(f.TOKEN(), address(t));
        assertEq(f.FINAL_RECIPIENT(), FINAL);
        assertEq(f.INTENT_TAG(), bytes32(0));
    }

    // --- Unit: ETH happy path (receive) ---------------------------------------

    function test_receive_forwardsETH_andEmits() public {
        LoggingForwarder f = new LoggingForwarder(address(0), FINAL, TAG);

        uint256 beforeBal = FINAL.balance;

        vm.expectEmit(true, true, true, true, address(f));
        emit Forwarded(address(0), FINAL, 1 ether, TAG);

        (bool ok,) = address(f).call{ value: 1 ether }("");
        assertTrue(ok, "receive reverted unexpectedly");

        assertEq(FINAL.balance - beforeBal, 1 ether, "FINAL did not receive");
        assertEq(address(f).balance, 0, "forwarder should hold no residual");
    }

    // --- Unit: ERC20 happy path (flush) ---------------------------------------

    function test_flush_ERC20_forwardsAndEmits() public {
        ERC20Mock t = new ERC20Mock();
        LoggingForwarder f = new LoggingForwarder(address(t), FINAL, TAG);

        t.mint(address(f), 500 ether);

        vm.expectEmit(true, true, true, true, address(f));
        emit Forwarded(address(t), FINAL, 500 ether, TAG);

        f.flush();

        assertEq(t.balanceOf(FINAL), 500 ether);
        assertEq(t.balanceOf(address(f)), 0);
    }

    // --- Unit: ETH residual flush (selfdestruct 잔액 시나리오 모사) ---------

    function test_flush_ETH_residual_forwards() public {
        LoggingForwarder f = new LoggingForwarder(address(0), FINAL, TAG);

        // receive를 우회하여 어댑터에 ETH를 심는 가장 확실한 방법은
        // vm.deal — 실제 메인넷에서 selfdestruct 잔액이 receive를 타지 않고
        // 주소 잔액에 쌓이는 상황을 모사한다.
        vm.deal(address(f), 0.3 ether);

        uint256 beforeBal = FINAL.balance;

        vm.expectEmit(true, true, true, true, address(f));
        emit Forwarded(address(0), FINAL, 0.3 ether, TAG);

        f.flush();

        assertEq(FINAL.balance - beforeBal, 0.3 ether);
        assertEq(address(f).balance, 0);
    }

    // --- Error paths ----------------------------------------------------------

    function test_receive_reverts_WrongAssetMode_onERC20Instance() public {
        ERC20Mock t = new ERC20Mock();
        LoggingForwarder f = new LoggingForwarder(address(t), FINAL, TAG);

        vm.expectRevert(LoggingForwarder.WrongAssetMode.selector);
        (bool ok,) = address(f).call{ value: 1 ether }("");
        // ok 값은 expectRevert 후에는 true(revert가 캐치됨)지만, 의도 주석용.
        ok;
    }

    function test_flush_reverts_NoBalance_ETH() public {
        LoggingForwarder f = new LoggingForwarder(address(0), FINAL, TAG);
        vm.expectRevert(LoggingForwarder.NoBalance.selector);
        f.flush();
    }

    function test_flush_reverts_NoBalance_ERC20() public {
        ERC20Mock t = new ERC20Mock();
        LoggingForwarder f = new LoggingForwarder(address(t), FINAL, TAG);
        vm.expectRevert(LoggingForwarder.NoBalance.selector);
        f.flush();
    }

    function test_flush_reverts_TransferFailed_ERC20ReturnsFalse() public {
        ERC20Mock t = new ERC20Mock();
        LoggingForwarder f = new LoggingForwarder(address(t), FINAL, TAG);
        t.mint(address(f), 100 ether);
        t.setReturnsFalse(true);

        vm.expectRevert(LoggingForwarder.TransferFailed.selector);
        f.flush();
    }

    function test_receive_reverts_TransferFailed_whenRecipientReverts() public {
        RevertingReceiver bad = new RevertingReceiver();
        LoggingForwarder f = new LoggingForwarder(address(0), address(bad), TAG);

        vm.expectRevert(LoggingForwarder.TransferFailed.selector);
        (bool ok,) = address(f).call{ value: 1 ether }("");
        ok;
    }

    // -----------------------------------------------------------------------
    // E2E: PureMultisig 볼트가 TO=LoggingForwarder로 spend하는 전체 흐름
    // -----------------------------------------------------------------------
    // 이 블록이 있어야 `FOUNDRY_PROFILE=all forge test`의 의미가 살아난다.
    // 확장이 실제로 core와 조립되어 동작하는지 여기서 확인.
    //
    // 주의: E2E 흐름은 로컬 변수가 많아서 스택 오버플로가 자주 난다. 서명·
    // proof 생성을 내부 헬퍼로 뽑아내면 해소된다 — 다른 확장 테스트도
    // 이 패턴을 따를 것.

    /// @dev E2E 테스트 공통 준비. intent 파라미터를 받아 bundler를 경유한
    ///      CREATE2 예측 주소 · initCode · 서명 · Merkle proof 일체를 반환.
    function _prepareE2E(
        BundlerHelper bundler,
        address token,
        address to,
        uint256 amount,
        uint256 expiresAt,
        uint256 threshold,
        bytes32 salt
    )
        internal
        returns (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs)
    {
        VaultHarness.Signer[] memory signers = VaultHarness.makeSigners(vm, 5);
        bytes32[] memory leaves = VaultHarness.leavesFor(signers);
        bytes32[][] memory layers = MerkleHelper.buildTree(leaves);
        bytes32 root = MerkleHelper.root(layers);

        initCode = PureMultisigFactory.computeInitCode(token, to, amount, expiresAt, root, threshold);
        predicted = PureMultisigFactory.predictAddress(address(bundler), salt, initCode);

        VaultHarness.Intent memory intent = VaultHarness.Intent({
            token: token, to: to, amount: amount, expiresAt: expiresAt, signersRoot: root, threshold: threshold
        });

        bytes32 ds = VaultHarness.computeDomainSeparator(block.chainid, predicted);
        bytes32 d = VaultHarness.digest(intent, ds);

        sigs = new bytes[](threshold);
        proofs = new bytes32[][](threshold);
        for (uint256 i = 0; i < threshold; i++) {
            sigs[i] = VaultHarness.sign(vm, signers[i].pk, d);
            proofs[i] = MerkleHelper.proofFor(layers, i);
        }
    }

    function test_e2e_ETH_vault_to_loggingForwarder() public {
        LoggingForwarder f = new LoggingForwarder(address(0), FINAL, TAG);
        BundlerHelper bundler = new BundlerHelper();

        uint256 amount = 1.5 ether;
        bytes32 salt = keccak256("e2e.eth.loggingfwd");

        // TO = LoggingForwarder 주소. 서명자들이 이 주소에 대해 서명하는 것이
        // 곧 "이 어댑터의 행동을 인지하고 동의했다"는 의미가 된다.
        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) =
            _prepareE2E(bundler, address(0), address(f), amount, block.timestamp + 1 hours, 3, salt);

        vm.deal(predicted, amount);

        // 핵심 단언: 볼트의 spend 트랜잭션 안에서 LoggingForwarder가 이벤트를
        // 발행해야 한다. vm.expectEmit은 "이 tx 안에 이 이벤트가 포함되어야
        // 한다"는 의미이므로, 볼트의 내부 호출로 발생한 로그도 매칭된다.
        vm.expectEmit(true, true, true, true, address(f));
        emit Forwarded(address(0), FINAL, amount, TAG);

        uint256 beforeBal = FINAL.balance;
        bundler.deployAndSpend(salt, initCode, sigs, proofs);

        assertEq(FINAL.balance - beforeBal, amount, "FINAL did not receive ETH");
        assertEq(address(f).balance, 0, "forwarder should be drained");
    }

    function test_e2e_ERC20_vault_plus_flush() public {
        ERC20Mock token = new ERC20Mock();
        LoggingForwarder f = new LoggingForwarder(address(token), FINAL, TAG);
        BundlerHelper bundler = new BundlerHelper();

        uint256 amount = 250 ether;
        bytes32 salt = keccak256("e2e.erc20.loggingfwd");

        (address predicted, bytes memory initCode, bytes[] memory sigs, bytes32[][] memory proofs) =
            _prepareE2E(bundler, address(token), address(f), amount, block.timestamp + 1 hours, 3, salt);

        token.mint(predicted, amount);

        // ERC20 경로는 볼트의 transfer가 훅을 쏘지 않으므로, deployAndSpend
        // 호출만으로는 어댑터가 이벤트를 발행하지 않는다 — 여기서 기대 이벤트를
        // 걸지 않는 것이 포인트. 이후 flush()가 호출된 시점에 이벤트가 난다.
        bundler.deployAndSpend(salt, initCode, sigs, proofs);

        assertEq(token.balanceOf(address(f)), amount, "forwarder should hold ERC20");
        assertEq(token.balanceOf(FINAL), 0, "FINAL should not have ERC20 yet");

        vm.expectEmit(true, true, true, true, address(f));
        emit Forwarded(address(token), FINAL, amount, TAG);

        f.flush();

        assertEq(token.balanceOf(FINAL), amount, "FINAL did not receive ERC20");
        assertEq(token.balanceOf(address(f)), 0, "forwarder should be drained");
    }
}

/// @dev receive에서 revert하는 최소 스텁. TransferFailed 경로 검증용.
contract RevertingReceiver {
    receive() external payable {
        revert("nope");
    }
}
