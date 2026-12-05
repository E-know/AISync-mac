# AGENTS.md

## 작업 원칙

- 답변과 작업 보고는 반드시 한국어로 작성한다.
- 구현 전에 가정과 성공 조건을 명시한다. 해석이 여러 가지이거나 결과에 영향을 주는 요구가 불명확하면 차이를 설명하고 확인한다.
- 여러 단계의 작업은 짧은 계획과 단계별 검증 방법을 먼저 제시한다.
- 요청을 해결하는 최소한의 코드를 작성한다. 요청하지 않은 기능, 추상화, 설정 옵션, 발생할 수 없는 상황의 예외 처리를 추가하지 않는다.
- 기존 스타일을 유지하고 관련 없는 코드·주석·서식을 수정하지 않는다. 이번 변경으로 불필요해진 코드만 정리한다.
- 기존 사용자 변경을 보존한다. 모든 변경은 요청과 직접 연결되어야 한다.
- 완료 보고에는 변경 내용, 실제로 수행한 검증, 남은 한계를 명시한다. 실행하지 않은 검증을 통과했다고 말하지 않는다.

## 프로젝트와 구조

AISync는 같은 공급자의 Codex·Claude Code 사용자 설정을 여러 Mac 사이에서 GitHub 저장소로 동기화하는 SwiftUI 앱이다. 공급자 간 규칙 번역은 하지 않는다.

- 최소 실행 버전은 macOS 26.0이며, Tuist가 단일 앱 모듈과 테스트 타깃을 생성한다.
- `Project.swift`가 타깃·scheme·빌드 설정·외부 패키지의 기준이다. Swift 언어 모드는 6.0이고 Tuist 버전은 `.mise.toml`에 고정되어 있다.
- TOML 처리는 `Project.swift`에 특정 커밋으로 고정된 TOMLKit을 사용한다.

| 경로 | 역할 |
| --- | --- |
| `AISync/Sources/App/` | 앱 진입점, `AppModel`, 서비스 구성 |
| `AISync/Sources/Features/` | 연결·설정·변경 검토·충돌 해결 SwiftUI 화면 |
| `AISync/Sources/Sync/` | 동기화 모델, 비교 계획, 적용·복구 조정, 저널 |
| `AISync/Sources/Providers/` | Codex·Claude 설정 변환, 경로, 플러그인 설치 |
| `AISync/Sources/GitHub/` | Device Flow 인증, API, 저장소 선택·생성·저장 |
| `AISync/Sources/Storage/` | 안전한 파일 쓰기, 백업, 기준 상태, Keychain, 원본 연결 |
| `AISync/Tests/` | XCTest 단위·통합 테스트 |
| `AISync/UITests/` | fixture 기반 네이티브 UI 테스트 |
| `Tests/Fixtures/` | 합성 설정·응답 예제; 사용 전 해당 README 확인 |

## 생성·빌드·테스트

저장소 루트에서 실행한다. macOS 26 SDK를 지원하는 Xcode와 mise가 필요하다.

```sh
mise install
Scripts/generate.sh
xcodebuild -workspace AISync.xcworkspace -scheme AISync -destination 'platform=macOS' -derivedDataPath .build/DerivedData build
Scripts/test.sh
```

- `Scripts/generate.sh`는 `tuist generate --no-open`을 실행하고 캐시를 `.build/` 아래에 둔다. Tuist가 PATH에 없으면 `mise exec -- Scripts/generate.sh`를 사용한다.
- `Scripts/test.sh`는 `AISync` scheme의 `AISyncTests`를 실행하며 추가 `xcodebuild` 인자를 전달한다. 예: `Scripts/test.sh -only-testing:AISyncTests/SyncPlannerTests`.
- UI 변경은 필요에 따라 별도의 `AISyncUI` scheme으로 확인한다.

```sh
xcodebuild -workspace AISync.xcworkspace -scheme AISyncUI -destination 'platform=macOS' -derivedDataPath .build/DerivedData test
```

- 생성된 `.xcodeproj`·`.xcworkspace`를 직접 수정하거나 커밋하지 않는다. 프로젝트 설정은 `Project.swift`에서 수정한다. 빌드·테스트 결과도 커밋하지 않는다.
- 버그 수정에는 재현 테스트를 추가하고, 영향을 받는 테스트부터 실행한다. 동기화·저장소·파일 처리처럼 여러 흐름에 영향을 주는 변경은 전체 단위·통합 테스트도 실행한다.
- 문서만 바꾼 경우에는 경로·명령·내용의 일치 여부를 확인한다. 불필요한 테스트나 기존 구현을 그대로 되풀이하는 테스트는 추가하지 않는다.

## 동기화 구현 시 유지할 조건

- 사용자 수준의 선택된 설정만 동기화한다. 계정 토큰, 프로젝트 trust 상태, 대화 기록, 캐시, `.env`는 원격 대상에 넣지 않는다. MCP 비밀값과 기기별 경로는 로컬 바인딩으로 유지한다.
- UI 상태의 `@MainActor`와 서비스의 actor 격리를 유지한다. 기존 의존성 주입·fixture 방식을 활용하여 파일·네트워크 동작을 검증한다.
- 최초 동기화나 읽기 실패를 삭제로 추정하지 않는다. 충돌·삭제의 사용자 선택, 적용 전 원본 재확인, 백업·저널·부분 실패 복구를 우회하지 않는다.
- 심볼릭 링크·공유 원본을 다룰 때 기존 경로 검증과 `SourceBinding` 검사를 유지한다. 같은 원본에 서로 다른 변경을 적용하지 않는다.
- 플러그인 캐시를 복사하지 않는다. 설치 의도를 저장하고 승인된 계획의 CLI 명령만 실행하는 기존 흐름을 유지한다.
- 자동 검증에는 합성 데이터와 격리된 임시 디렉터리를 사용한다. 실제 사용자 설정·GitHub 계정에 대한 쓰기는 요청 범위에 포함된 경우에만 수행하고 fixture 검증과 구분하여 보고한다.
