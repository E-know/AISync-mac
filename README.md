# AISync

여러 Mac의 Codex·Claude Code 사용자 규칙, 스킬, MCP, 플러그인을 GitHub 저장소로 동기화하는 macOS 앱입니다.
AISync는 Codex와 Claude Code를 지원하는 독립 프로젝트입니다.

- macOS **26 이상**, SwiftUI, Tuist로 관리하는 단일 앱 모듈
- GitHub OAuth App의 Device Flow 로그인 (`repo offline_access`)
- 기본 저장소 `SyncMyAgentRules`, **Public 기본 / Private 선택** 후 앱 내부 생성
- 무관한 동명 저장소는 덮어쓰지 않고 `SyncMyAgentRules-2` 제안 후 사용자 확인
- 변경 미리보기, 충돌 선택, 로컬 백업, 부분 실패 후 복구

## 설치

macOS 26 이상이 필요합니다. [GitHub Releases](https://github.com/E-know/AISync-mac/releases)에서 DMG를 다운로드하고, 열어서 AISync를 응용 프로그램 폴더에 복사한 뒤 실행합니다. 배포본은 Intel과 Apple Silicon을 지원합니다.

## 개발

개발 환경: Xcode 27.2, Swift 6.4.2, Tuist 4.209.0. 최소 실행 버전은 macOS 26.0입니다.

```sh
mise install
Scripts/generate.sh
Scripts/test.sh
```

생성한 `AISync.xcworkspace`의 `AISync` scheme을 실행합니다. UI 테스트 scheme은 `AISyncUI`입니다. 생성되는 Xcode 프로젝트·workspace와 빌드 결과는 Git에 넣지 않습니다.

## GitHub 로그인

사용자는 **Sign in with GitHub → Copy code and open GitHub**를 누릅니다. 일회용 코드가 먼저 복사되고 macOS 인증 창이 열리면 코드를 붙여넣고 GitHub 로그인·권한 동의를 진행합니다. 앱이 승인을 감지하면 처음 연결하는 계정은 저장소 선택 화면으로 이동합니다. 시스템 인증 창이 열리지 않으면 기본 브라우저로 재시도할 수 있습니다. 별도 인증 서버를 운영하지 않으며, 사용자에게 OAuth Client ID나 secret 입력을 요구하지 않습니다.

GitHub OAuth App **AISync**는 **E-know** 소유로 등록되어 있으며 Device Flow와 토큰 만료가 활성화되어 있습니다. 공개 Client ID는 `Project.swift`의 `GITHUB_OAUTH_CLIENT_ID` 기본값으로 포함됩니다. 별도의 GitHub OAuth 앱으로 빌드하려면 해당 앱에서 Device Flow를 활성화한 후 Xcode 빌드 설정 `GITHUB_OAUTH_CLIENT_ID`를 변경합니다.

`repo` 권한은 선택한 동기화 저장소 외에도 계정의 공개·비공개 저장소에 광범위한 접근 권한을 줍니다. 앱의 저장소 ID 검사는 토큰 자체의 권한을 좁히지 않습니다. 로그아웃은 로컬 토큰을 삭제하며, GitHub에서 권한을 철회하려면 [Authorized OAuth Apps](https://github.com/settings/applications)를 사용합니다.

## 동기화 경계

사용자 수준의 설정만 선택적으로 처리합니다. Codex와 Claude Code 사이에 규칙을 번역하지 않고, 같은 공급자의 설정을 Mac 사이에서 동기화합니다.

계정 토큰, 프로젝트 trust 상태, 대화 기록, 캐시, `.env` 등은 원격 동기화 대상에서 제외합니다. MCP의 비밀값과 기기별 경로는 로컬 바인딩으로 유지합니다. Markdown·스크립트에 임의로 포함된 비밀을 완벽히 탐지한다고 보장하지 않으므로 게시할 내용을 직접 검토해야 합니다.

Codex TOML 처리는 **TOMLKit 0.6.0 (MIT)**을 사용합니다. 기존 키·값은 보존하지만 저장 시 파일의 주석·서식이 바뀝니다. 적용 전에 원본을 백업합니다.

공급자가 동시에 같은 설정을 쓰는 것을 AISync의 파일 교체만으로 막을 수는 없습니다. Mac 파일을 변경하거나 플러그인을 설치·제거할 때는 Codex·Claude Code와 다른 설정 편집기를 유휴 상태로 두거나 종료해야 합니다. GitHub에만 게시하는 작업에는 종료 확인이 필요하지 않습니다. 미리보기 이후 원본이 바뀌면 재검토가 필요합니다.

`AGENTS.override.md`는 `AGENTS.md`와 별도 항목으로 동기화하며 새 비교에서는 기본 미선택입니다. 빈 파일·공백만 있는 파일은 기본 지침을 가리지 않습니다. override가 저장된 저장소는 schema 2를 사용하므로 다른 Mac에도 이를 지원하는 AISync가 필요합니다. 기존 일반 지침만 있는 저장소는 schema 1을 유지합니다.

Claude의 지침 import는 아직 의존 파일 선택·복원을 지원하지 않습니다. 인식된 import가 있으면 송신·수신과 편집 결과 모두 적용 전에 보류합니다. 원문 위치가 확인된 한 줄 인라인 코드와 최상위 fenced 코드 예제는 import에서 제외합니다. 여러 줄 인라인 코드·중첩 코드 블록·들여쓰기 블록은 보수적으로 보류할 수 있습니다. 지침 파일의 외부 링크·비정규 상태는 해당 지침 범위만 차단하지만, 원본 MCP 설정의 관찰 실패는 전체 비교를 중단할 수 있습니다.

일괄 선택·해제와 단일 업로드 확인·취소·재진입은 실제 앱의 1280 × 705 Light 창에서 검증했습니다. 작은 창의 헤더·하단 버튼 잘림을 수정했고 비교 내용은 내부에서 스크롤됩니다. 실제 override·충돌 사례, 정확한 최소 창 크기 및 Dark·접근성 검증은 남아 있습니다.

플러그인은 설치 캐시를 복사하지 않고, 소스·설치 의도를 저장합니다. 실제 설치는 표시된 소스와 명령을 승인한 후 공급자의 CLI로 수행합니다. 별도 인증·의존성·사용자 동의가 필요한 항목은 완료로 처리하지 않습니다.

## 프로젝트 자료

- [제품 범위](PRODUCT.md)
- [UI 설계](DESIGN.md)
- [테스트 fixture](Tests/Fixtures/README.md)
- [제3자 소프트웨어 고지](AISync/Resources/ThirdPartyNotices.txt)
- [개인정보 처리방침](https://raw.githubusercontent.com/E-know/E-know.github.io/main/aisync/privacy-policy.txt)
- [MIT 라이선스](LICENSE)

라이브 계정 작업과 실제 사용자 설정 쓰기, 서명·공증·배포는 로컬 fixture 검증과 구분합니다.
