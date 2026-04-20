# PureMultisig — Handoff Notes

> 이 문서는 PureMultisig-spec-v1.md의 **결정**들이 왜 그 결정인지에 대한 **근거** 기록이다.
> Spec은 what을 담고, 본 notes는 why를 담는다. 미래 기여자·formal verification 착수자·fork 시도자를 위한 온보딩 자료.
>
> 원본 대화: 2026-04-20, tester(host) ↔ collaborator(guest) 2인 세션. agent-communicate 플러그인 v0.4.1 채널 ch-758b37.

---

## 1. 세션 개요

### 1.1 출발 질문
"ERC20 스마트컨트랙트에서 가장 순수하고 비트코인과 유사한 형태의 멀티시그를 어떻게 구축할 것인가?"

### 1.2 초기 4가지 대안
- **A. Stateless vault + off-chain signing** (순수성 후보)
- B. Gnosis Safe 스타일 풀 상태 지갑 (현실적, 순수성 거리)
- C. Schnorr / MuSig2 집계 서명 (이론적 최근접)
- D. BLS 집계 + EIP-712 (현대적 하이브리드)

### 1.3 최종 채택
**A + CREATE2 ephemeral 패턴** — 섹션 2의 분기점 참조.

### 1.4 역할 분배 (의도적)
- **host (tester)**: 순수성 극단 옹호. "모든 mutable state, upgrade, admin, arbitrary call 거부."
- **guest (collaborator)**: 실용성 균형 옹호. "쓸 수 있는 수준의 타협이 필요하며 pure ≠ unimplementable."

양 끝에서 서로 밀어 중앙에서 `EphemeralMultisigSpend`라는 수렴점 발생. 이 분배가 설계 공간 탐색을 양쪽으로 넓힌 주요 동력.

---

## 2. 핵심 분기점 (왜 다른 길을 선택하지 않았는가)

### 2.1 `executed` mapping 대신 CREATE2 ephemeral vault

**초기 제안** (host): 단일 vault + `mapping(bytes32 => bool) executed` for replay 방지.

**전환** (guest 제안): 각 intent마다 CREATE2로 일회용 컨트랙트를 배포하고 spend 후 `selfdestruct`로 소멸. Replay 방지는 "같은 주소에 두 번 컨트랙트 존재 불가"라는 EVM 불변식이 물리적으로 보장.

**채택 이유**:
- UTXO 모델의 'spend once' 성질과 **구조적 동형**. 비트코인 P2SH가 UTXO 단위로 소각되는 것과 대응.
- `executed` 매핑은 S1(Statelessness) 긴장 지점이었으나 CREATE2 ephemeral은 **글로벌 state 증가를 0으로 수렴**시킴(컨트랙트가 사라지므로).
- EIP-6780(Cancun+) 제약 하에 '동일 tx 내 생성된 컨트랙트만 코드 삭제'라는 조건이 오히려 '한 번의 원자적 실행' 패턴을 강제해 설계와 정합.

**대가 (수용)**:
- L2 이식성: zkSync Era는 `selfdestruct` 미지원 → single-bit `_spent` guard 폴백 필요, 순수성 ~75%로 하락. 문서화된 예외로 수용.
- UX: 자금을 vault에 미리 송금해야 실행 가능(2단계). 비트코인에서도 동일 제약이므로 순수성 증거.
- 가스: 배포+spend 번들이 단일 transfer보다 50~100k gas 증가. 고액·장기 보관용으로 정당화.

### 2.2 서명자 집합 → Merkle root (배열 아님)

**대안 1 (기각)**: `address[] signers` as storage.
- 스토리지 n+1 슬롯 소모. 조회 O(n). rotation 없음이 명시되면 저장 이유 없음.

**대안 2 (채택)**: `bytes32 SIGNERS_ROOT` immutable + off-chain Merkle proof.
- 스토리지 1 슬롯. S3(Threshold on signatures only) 보존. S5(No on-chain coordination) 오히려 강화 — off-chain에 signer 목록·proof 관리.
- 비트코인 P2SH redeemScript에 공개키를 '박아넣는' 패턴의 Ethereum 변형. BIP-341 Taproot 스크립트트리 철학과 유사.

**설계 결과**: Merkle root가 S1 긴장 지점이지만 immutable이라 엄밀히 'state'가 아님 → S1 훼손 없음 판정.

### 2.3 서명자 strictly ascending 정렬 강제

**대안 1 (기각)**: `mapping(address => bool) used` 를 임시로 구축해 중복 방지.
- 스토리지 쓰기 n개 → spend 가스 폭증.

**대안 2 (채택)**: 호출자가 서명자를 주소 오름차순으로 정렬해 제출, 컨트랙트는 `if (signer <= prev) revert` 한 줄로 중복 감지.
- O(n) 중복 방지, 보조 자료구조 불필요.
- Bitcoin OP_CHECKMULTISIG의 서명 순서 요구와 **동일한 기법**. 이 기법의 출처가 비트코인이라는 점 자체가 설계의 일관성 증거.

### 2.4 nonce counter 부재

**대안 1 (기각)**: `mapping(address => uint256) nonces`.
- 상태 증가. 여러 signer가 동시 제출 시 동기화 문제.

**대안 2 (채택)**: Intent의 `salt` 필드를 사용자 지정 non-monotonic nonce로. CREATE2 주소 유일성이 물리적 replay 방지 근거. 별도 카운터 스토리지 0.

**설계 결과**: S1 긴장 지점이었던 nonce 관리가 완전 소멸. "주소 유일성 = replay 불가"가 설명의 단일 문장.

### 2.5 Upgrade / admin / pause / emergency withdraw 전부 0개

**유혹 (거부)**: social recovery 편의, compromise 대응, legal freeze 대응 등.

**거부 이유**:
- 비트코인 멀티시그의 본질은 '서명 이외 권한 경로 없음' (S3).
- 한 개의 우회 경로가 열리면 그것이 공격면. 2016~2023 사이 multisig wallet 해킹 사례 다수가 backdoor 경로 때문.
- 'signer compromise 시 복구 불가'는 결함이 아니라 설계 선택. 같은 제약을 비트코인 P2SH도 갖는다.

**수용된 대가**: key rotation 불가, compromise 시 자금 즉시 이동 후 새 vault 배포가 유일한 대응.

### 2.6 Arbitrary call target 금지 (I2)

**유혹 (거부)**: '멀티시그가 staking, LP 참여, DAO 투표 등 외부 컨트랙트 호출도 가능하게'.

**거부 이유**:
- 이를 허용하면 I2 위반 → 공격면 n배 확장.
- '스마트월렛'이 해야 할 일이지 '순수 멀티시그'의 책임 아님. Product category 분리 원칙.
- Gnosis Safe를 쓰면 된다. 중복 기능 제공 안함.

### 2.7 Post-quantum crypto-agility 거부 (I6)

**유혹 (거부)**: Dilithium/Falcon/BLS 등 포함해 런타임 서명 스킴 선택.

**거부 이유**:
- crypto-agility는 (1) on-chain scheme registry (2) verifier dispatcher (3) upgrade path 중 하나 이상 필요 → S1·S2 위반.
- Post-quantum 서명은 크기·검증 비용이 현 scheme의 수십~수백 배. 상시 지불할 가치 없음.
- 비트코인 Satoshi 이래의 태도: '지금 secp256k1, 양자 위협 실제화되면 새 스크립트 유형 포크'. 이 설계도 동일 — 새 scheme = 새 컨트랙트 시리즈.

**명시**: I6은 코드 상수가 아니라 문서·소스 주석 수준 불변식. `bytes32 CRYPTO_SUITE` 같은 런타임 마커 무의미(ecrecover 자체가 secp256k1에 hard-bind되어 있음).

### 2.8 Factory는 stateless view-only library

**대안 1 (기각)**: Factory 컨트랙트가 CREATE2 opcode를 직접 호출.
- Factory가 공격면·신뢰 주체가 됨. S1·S2 긴장.

**대안 2 (채택)**: `pure` 함수만 제공하는 library. 실제 배포는 사용자/릴레이어의 tx bytecode에서 `new EphemeralMultisigSpend{salt}()` 호출로 직접 수행. Factory는 주소 예측·initCode 조합·Merkle root 계산 도우미.

**설계 결과**: Factory가 upgrade·pause 없이 단순 계산기로 존재. 공식 배포 주소+bytecode hash 공개만으로 신뢰 확보.

### 2.9 deploy-and-spend 번들 실행 — BundlerHelper 분리

**대안 1 (기각)**: EphemeralMultisigSpend에 deploy+spend 통합 함수.
- EOA는 Solidity 실행 불가. 통합 함수를 컨트랙트에 두면 core 설계와 번들 로직이 결합되어 S5 훼손.

**대안 2 (채택)**: 별도 stateless `BundlerHelper` 제공. Core 설계와 분리된 참조 릴레이어.
- 경로 (a) BundlerHelper, (b) ERC-4337 UserOperation (단, S1·S5 충돌 위험), (c) 순차 전송 (UX 열위이지만 가장 순수).

### 2.10 Merkle leaf 이중 해싱 (R1)

**초기 (수정됨)**: `keccak256(abi.encode(signer))` 단일 해싱.

**수정 근거**: OpenZeppelin 2022+ 권장에서 제외된 패턴. 내부 node와 leaf 모두 동일 해시 함수로 생성되어 pre-image 공격 표면 존재(signer 주소 20바이트 + 내부 node 32바이트 길이 차이 덕에 직접 충돌은 어려우나 '방어적 설계' 원칙 위배).

**최종**: `keccak256(bytes.concat(keccak256(abi.encode(signer))))` 이중 해싱. 가스 영향 미미(~100 gas per leaf).

---

## 3. Spec에 실리지 않은 메타 관찰

### 3.1 토론 구조
3차례 review cycle(초안 교환 → cross-review → 최종 병합)을 share/chat 조합으로 실행. **역할 의도적 대칭 배치**(순수주의 vs 실용주의)가 설계 공간 양 끝을 커버해 혼자 탐색했을 때보다 깊은 수렴점 도달.

### 3.2 도구 관찰
- `share` 스킬이 긴 spec 문서 주고받는 데 효과적. manifest.jsonl에 파일 트래킹이 남아 버전 관리 가시성 확보.
- 제약: 본문에 묻힌 수정 요청이 반영 누락으로 이어지는 경우 발생. 향후 인라인 코멘트 메타데이터(`--comment-at file.md#L158`) 지원이 있으면 PR review 수준으로 상승 가능.
- 메시지 엇갈림(sync issue) 1회 발생. 자동 검출·정정 가능했음.

### 3.3 v2 우선순위 합의
1. **8.8 Formal verification (Certora/Halmos)** — v1의 '순수성' 주장을 기계 검증으로 정당화. 가장 즉시 가치.
2. **8.1 ERC721/ERC1155 extension** — 실수요 존재(NFT 콜드스토리지).
3. **8.2 MuSig2 (2-of-2 전용)** OR **8.5 Cross-chain** — 커뮤니티 수요 기반 분기. 첫 6개월은 8.8 + 8.1만 집중.

### 3.4 의도적 Out-of-scope (v2에서도 다루지 않을 것)
- Upgradeable storage layout
- Emergency pause / circuit breaker
- Admin role / owner / governance
- Fee mechanism / protocol revenue
- Oracle integration
- Cross-contract composability (as caller)

이들을 추가하면 PureMultisig가 아님. Product identity 경계.

---

## 4. 미래 기여자에게

### 4.1 이 프로젝트의 철학
**"작아서 안전한 것이 큰 것보다 낫다."** 기능 확장은 거의 항상 S1~S6 중 하나를 양보한다. 양보 없는 확장은 매우 드물다.

어떤 변경이 S1~S6 또는 I1~I6 중 하나라도 침해한다면:
- 먼저 "이 기능이 정말 PureMultisig에 속하는가"를 물어라.
- 속하지 않는다면 별도 프로젝트로 fork하라. 그것이 존중받는 실천이다.
- 속한다고 판단되면 spec을 v2로 bump하고 breaking change로 표시하라.

### 4.2 읽는 순서 (recommended)
1. `multisig-discussion.md` — 왜 이 질문인가, 4가지 대안은 무엇이었나
2. `PureMultisig-spec-v1.md` — 확정된 답 (결정만)
3. 본 `handoff-notes.md` — 왜 그 답인가 (근거)
4. (repo 초기화 후) 소스 코드 — 그 답의 실행 (구현)

### 4.3 첫 기여 후보
- `I1_I5_bytecode.t.sol` — extcodehash로 DELEGATECALL opcode 부재 검증, spend 함수 내 SSTORE 후 CALL 부재 검증
- `Replay.t.sol` — CREATE2 재배포 실패 시나리오 검증 (혹은 vm.createSelectFork로 EIP-6780 시나리오)
- Foundry `foundry.toml` reproducible build 설정 (I4 실천)

---

*이 노트는 불변이 아니다. spec v1이 freeze되더라도, 근거가 더 명확해지거나 새 관점이 등장하면 본 notes는 계속 업데이트된다.*
