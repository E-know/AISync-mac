---
name: AISync
description: "Ultraviolet을 macOS SwiftUI 작업 화면에 맞춘 설정 동기화 도구"
colors:
  accent-light: "#6544C0"
  accent-dark: "#B39AF4"
  canvas-light: "#FAF9FC"
  canvas-dark: "#1C1A22"
  sidebar-light: "#EEEBF5"
  sidebar-dark: "#25212E"
  surface-light: "#F0EDF6"
  surface-dark: "#292530"
  field-light: "#FDFCFE"
  field-dark: "#211E28"
  separator-light: "#DCD7E6"
  separator-dark: "#48404F"
  ink-light: "#282332"
  ink-dark: "#F0ECF6"
  muted-light: "#696174"
  muted-dark: "#BBB2C8"
  success-light: "#2D7058"
  success-dark: "#8BCBAE"
  warning-light: "#926017"
  warning-dark: "#E4BC78"
  danger-light: "#AF3E51"
  danger-dark: "#EEA0AA"
  removed-light: "#FAE9ED"
  removed-dark: "#432B34"
  added-light: "#E6F2EB"
  added-dark: "#223C31"
  selected-ink: "#FFFFFF"
typography:
  page-title:
    fontFamily: "SF Pro (macOS system)"
    fontSize: "30pt"
    fontWeight: 600
  section-title:
    fontFamily: "SF Pro (macOS system)"
    fontSize: "18pt"
    fontWeight: 600
  body:
    fontFamily: "SF Pro (macOS system)"
    fontSize: "15pt"
    fontWeight: 400
  caption:
    fontFamily: "SF Pro (macOS system)"
    fontSize: "13pt"
    fontWeight: 400
  code:
    fontFamily: "SF Mono (macOS system monospaced)"
    fontSize: "14pt"
    fontWeight: 400
  brand-title:
    fontFamily: "SF Pro (macOS system)"
    fontSize: "22pt"
    fontWeight: 600
  brand-symbol:
    fontFamily: "SF Pro (macOS system symbol metrics)"
    fontSize: "30pt"
    fontWeight: 500
rounded:
  panel: "12pt"
  control: "7pt"
spacing:
  comparison-gap: "12pt"
  section-content-gap: "16pt"
  panel-inset: "20pt"
  page: "28pt"
components:
  page-heading:
    textColor: "{colors.ink-light}"
    typography: "{typography.page-title}"
  page-heading-dark:
    textColor: "{colors.ink-dark}"
    typography: "{typography.page-title}"
  settings-section:
    backgroundColor: "{colors.surface-light}"
    textColor: "{colors.ink-light}"
    rounded: "{rounded.panel}"
    padding: "{spacing.panel-inset}"
  settings-section-dark:
    backgroundColor: "{colors.surface-dark}"
    textColor: "{colors.ink-dark}"
    rounded: "{rounded.panel}"
    padding: "{spacing.panel-inset}"
  comparison-column:
    backgroundColor: "{colors.field-light}"
    rounded: "{rounded.panel}"
    typography: "{typography.code}"
  comparison-column-dark:
    backgroundColor: "{colors.field-dark}"
    rounded: "{rounded.panel}"
    typography: "{typography.code}"
  comparison-header:
    backgroundColor: "{colors.surface-light}"
    padding: "12pt"
  comparison-header-dark:
    backgroundColor: "{colors.surface-dark}"
    padding: "12pt"
  comparison-added-line:
    backgroundColor: "{colors.added-light}"
    typography: "{typography.code}"
    padding: "4pt 8pt"
  comparison-added-line-dark:
    backgroundColor: "{colors.added-dark}"
    typography: "{typography.code}"
    padding: "4pt 8pt"
  comparison-removed-line:
    backgroundColor: "{colors.removed-light}"
    typography: "{typography.code}"
    padding: "4pt 8pt"
  comparison-removed-line-dark:
    backgroundColor: "{colors.removed-dark}"
    typography: "{typography.code}"
    padding: "4pt 8pt"
  status-ready:
    textColor: "{colors.success-light}"
    typography: "{typography.caption}"
  status-ready-dark:
    textColor: "{colors.success-dark}"
    typography: "{typography.caption}"
  status-conflict:
    textColor: "{colors.danger-light}"
    typography: "{typography.caption}"
  status-conflict-dark:
    textColor: "{colors.danger-dark}"
    typography: "{typography.caption}"
  button-primary:
    typography: "{typography.body}"
  path-field:
    typography: "{typography.code}"
---

# Design System: AISync

## Overview

**Creative North Star: "Ultraviolet 검토 작업대"**

옅은 라벤더 표면과 보라 강조색을 사용해 파일 검토에 집중하는 macOS 작업 공간을 만든다. Hallmark의 Ultraviolet 색과 표면 재료를 네이티브 SwiftUI에 맞추고, 시스템 글꼴과 컨트롤로 익숙한 탐색·선택·확인 동작을 유지한다.

읽기 영역은 중립 표면, 상태는 글자와 기호, 주요 동작은 보라 tint로 구분한다. AISync 이름과 앱 아이콘을 사용하고, 공급자는 이름과 시스템 기호로 표시한다. 이 문서는 현재 SwiftUI 소스에서 추출한 체계이며, 렌더링·접근성 검증의 결과는 별도 작업 보고에서 확인한다.

**Key Characteristics:**

- 밝기 모드에 따라 전환되는 라벤더·차콜 표면
- 시스템 산세리프와 코드용 고정폭 글꼴
- 같은 구조의 Mac·GitHub 파일 비교 영역
- 설명·기호·색을 함께 사용하는 상태 표시
- 네이티브 탐색·키보드·확인 컨트롤

기준 소스는 `AISync/Sources/App/AppTheme.swift`와 `AISync/Sources/App/AISyncApp.swift`, `AISync/Sources/Features/` 아래 SwiftUI 화면이다. 모든 크기는 macOS 논리 포인트(pt)이며, frontmatter의 `-light`와 `-dark`는 하나의 동적 AppTheme 색을 구성하는 실제 두 값이다.

## Colors

차분한 라벤더와 차콜을 바탕으로 보라 강조색과 의미가 분명한 상태 색을 사용한다. 정확한 sRGB 값은 frontmatter가 기준이며, AppTheme는 현재 AppKit appearance에 따라 light/dark 값을 선택한다.

### Primary

- **바이올렛 강조 (`accent`)**: 앱 tint, 제목 옆 브랜드 심볼, 활성 파일 목록 tint, 충돌 해결 선택과 GitHub 일회용 코드에 사용한다.

### Secondary

- **침착한 녹색 (`success`)**: 준비 완료, 연결 성공, GitHub에서 추가된 줄의 `+` 기호에 사용한다.
- **앰버 경고 (`warning`)**: 검사하지 못한 항목, 실행 파일 안내, fixture 표시와 오류 배너 기호에 사용한다. 오류 배너 배경은 이 색의 12% 불투명도다.
- **로즈 위험 (`danger`)**: 충돌, 삭제, 인증 오류와 이 Mac에서 달라진 줄의 `−` 기호에 사용한다.
- **연한 추가 표면 (`added`) / 연한 제거 표면 (`removed`)**: 바뀐 코드 줄의 배경이다. 일반 본문과 줄 번호의 색은 별도로 유지한다.

### Neutral

- **작업 배경 (`canvas`)**: 상세 화면과 확인 시트의 바탕이다.
- **사이드바 라벤더 (`sidebar`)**: 주 탐색과 계정·저장소 정보 영역이다.
- **보조 표면 (`surface`)**: 설정 섹션, 비교 헤더, 충돌 선택, 적용 바를 묶는다.
- **코드 표면 (`field`)**: 코드 비교와 사용자 편집 내용을 담는다.
- **구분선 (`separator`)**: 명시적인 설정 구분선과 편집기 외곽선에 사용한다. 다른 `Divider`는 SwiftUI 기본 표현을 따른다.
- **본문 (`ink`) / 보조 글자 (`muted`)**: 주요 정보와 설명·메타데이터를 구분한다.
- **활성 선택 글자 (`selected-ink`)**: 파일 목록이 포커스를 가지고 창이 활성인 선택 행의 글자·상태 기호에 사용한다. 선택 배경은 네이티브 List가 관리한다.

네이티브 컨트롤의 시스템 색, 기본 `secondary` 글자색, 포커스와 비활성 표현을 임의의 고정 색으로 치환하지 않는다.

**The 상태 동반 표시 Rule.** 충돌·완료·미검사 상태에는 텍스트와 SF Symbol을 함께 두고, 코드 변경에는 줄 번호와 `−`·`+` 표시를 유지한다.

## Typography

**Display / Body Font:** macOS 시스템 글꼴(SF Pro 계열), SwiftUI `Font.system`.

**Code Font:** macOS 시스템 고정폭 글꼴(SF Mono 계열), SwiftUI `.monospaced`.

**Character:** 제목과 섹션의 굵기로 위계를 만들고 본문은 담백하게 유지한다. 외부 폰트와 웹 폰트는 사용하지 않는다. 행간과 자간을 별도로 지정하지 않은 역할은 시스템 기본값을 따른다.

### Hierarchy

| 토큰 | SwiftUI 정의 | 사용처 |
| --- | --- | --- |
| `page-title` | system, semibold | 페이지·확인 시트 제목 |
| `section-title` | system, semibold | 설정 섹션과 선택 파일 제목 |
| `body` | system, regular | 설명, 버튼, 일반 정보 |
| `caption` | system, regular | 상태, 경로 라벨, 검사 결과 |
| `code` | system monospaced, regular | 코드 비교, 경로 입력, 편집기 |
| `brand-title` | system, semibold | 사이드바 AISync 이름 |
| `brand-symbol` | system, medium | 사이드바 SF Symbol 크기·굵기 |

정확한 크기와 굵기는 frontmatter를 따른다. 일회용 인증 코드는 `page-title`의 고정폭 변형이며 숫자 개수는 필요한 곳에서 `monospacedDigit`을 적용한다.

## Layout

`NavigationSplitView` 안에서 사이드바와 상세 화면을 나눈다. 기본 창은 1100×760pt, 최소 창은 820×600pt다. 사이드바 너비는 최소 190pt·기본 210pt·최대 250pt이며 사용자가 네이티브 분할 동작으로 조절한다.

상세 화면의 공통 바깥 여백은 `spacing.page`다. Connection과 Settings는 최대 800pt 폭의 콘텐츠를 스크롤하고, 설정 섹션은 `spacing.panel-inset`으로 내용을 감싼다. Changes의 파일 목록은 `HSplitView` 안에서 최소 230pt·기본 250pt·최대 280pt이며, 비교 영역의 최소 너비는 300pt다. 적용 준비 상태와 주요 적용 동작은 Changes 하단에, 저장 동작은 Settings 하단에 놓인다.

비교 영역 너비가 460pt 미만이면 두 코드 영역과 파일 헤더를 세로로 쌓는다. 각 코드 영역의 가로·세로 스크롤을 유지하고, 비교 영역 전체도 세로로 스크롤한다. Connection 계정 동작, 충돌 선택과 삭제 선택은 `ViewThatFits`로 가로에서 세로 배치로 전환한다. 창 너비와 비교 영역 너비의 기준을 혼용하지 않는다.

복구 화면에서는 최대 520pt 폭 안에 오류 내용, 재개·복원 버튼, 백업 안내를 순서대로 놓는다. 오류가 길면 이 영역을 스크롤한다.

확인 시트는 네이티브 sheet다. 저장소 선택은 610×540pt, 적용 검토는 650×590pt, 복구 확인은 520×320pt, 사용자 편집은 620×470pt다. GitHub 로그인 시트는 너비 540pt에 콘텐츠 높이를 사용한다. 긴 안내는 본문 안에서 스크롤하고 취소와 확인 버튼은 하단에 둔다. 별도 Settings 창은 640×620pt다.

## Elevation & Depth

앱이 그리는 표면은 `canvas`·`surface`·`field`의 밝기 차, 구분선과 둥근 외곽으로 구분한다. 현재 UI에는 커스텀 shadow나 animation·transition 토큰이 없다. sheet, popover, 포커스와 진행 표시는 macOS·SwiftUI의 기존 표현을 따른다.

## Shapes

설정 섹션과 코드 비교 영역은 `rounded.panel`을 사용한다. 사용자 편집 미리보기와 편집기 외곽에는 `rounded.control`을 사용한다. 네이티브 `.roundedBorder` 입력 필드와 `.bordered`·`.borderedProminent` 버튼의 크기·모서리·포커스는 시스템이 결정한다. 앱 표면의 모서리 값을 시스템 컨트롤에 일괄 적용하지 않는다.

## Components

### PageHeading

제목 아래 보조 설명을 두며 간격은 8pt다. 제목은 `page-title`과 `ink`, 설명은 `body`와 `muted`를 사용한다. 설명은 필요한 높이로 줄바꿈한다.

### SettingsSection

`surface` 배경과 panel 모서리로 관련 설정을 묶는다. SF Symbol과 `section-title`로 제목을 구성하고 내용 간 간격은 `spacing.section-content-gap`을 사용한다. 내부 패딩은 `spacing.panel-inset`이다.

### Buttons

주요 확인·저장·연결 동작은 네이티브 `.borderedProminent`와 `accent` tint를 사용한다. 화면에 지정된 `.controlSize(.large)`를 유지한다. 일반·보조 동작은 현재 화면의 시스템 버튼 스타일을 따른다. 파괴적 동작의 `.destructive` 역할, 비활성 조건, Return·Escape 키 동작을 보존한다. frontmatter는 실제 고정한 글꼴만 기록하며 시스템 버튼의 배경·패딩을 추정하지 않는다.

### Inputs / Fields

경로는 `code` 글꼴의 `.roundedBorder` TextField와 네이티브 파일 선택 버튼으로 구성한다. 비밀값에는 SecureField를 사용한다. 사용자 병합용 TextEditor는 `field` 배경, control 모서리와 separator 외곽선을 사용한다. 포커스와 텍스트 편집은 네이티브 동작을 유지한다.

### Navigation / File List

주 탐색은 `.sidebar` List, 변경 목록은 `.inset` List다. 변경 행은 동기화 포함 여부를 위한 checkbox와 검토할 파일 선택을 분리한다. 카테고리와 스킬 폴더의 펼침 상태를 유지한다. 파일 목록의 활성 선택 행에만 `selected-ink`를 적용하고, 다른 상태의 글자는 `ink`·`muted`·상태 색을 사용한다.

### Paired Comparison

동일한 헤더 구조를 가진 This Mac·GitHub 영역으로 비교한다. 헤더는 `surface`, 내용은 `field`, 코드 글꼴은 `code`를 사용한다. 줄 번호에는 양쪽에서 가장 긴 번호에 맞춰 최소 세 자리 폭을 확보하고, 변경 기호에는 한 글자 폭을 둔다. 각 줄에 가로 8pt·세로 4pt 패딩을 적용한다. 코드 본문을 선택할 수 있으며 줄 번호와 장식 기호는 본문 선택에서 구분한다. narrow 배치는 Layout의 비교 영역 기준을 따른다.

### Status / Confirmation

준비 완료는 `success`, 충돌과 삭제는 `danger`, 미검사·미관리 항목은 `warning`을 사용한다. 상태는 Label과 실제 문구를 유지하며 선택 행에서는 네이티브 선택의 가독성을 위해 글자색을 전환한다. 충돌 해결·삭제 선택과 별도의 적용 검토 시트를 유지한다.

### ProviderLabel

공급자별 시스템 기호를 16×16pt로 표시하고 공급자 이름과 7pt 간격으로 배치한다. 기호는 장식 이미지로 접근성 읽기에서 제외하고 공급자 이름을 전달한다.

## Do's and Don'ts

### Do:

- **Do** AppTheme의 실제 light/dark 쌍과 macOS appearance 전환을 함께 사용한다.
- **Do** SF 시스템 글꼴과 포인트 단위, 네이티브 컨트롤의 포커스·키보드 동작을 유지한다.
- **Do** 비교의 양쪽 헤더 구조, 줄 번호, 변경 기호와 읽기·선택 가능한 본문을 유지한다.
- **Do** 주요 상태를 설명과 기호로 전달하고 충돌·삭제·적용 확인의 선택 단계를 보존한다.
- **Do** AISync 앱 아이콘을 사용하고 Codex·Claude Code는 이름과 시스템 기호로 표시한다.

### Don't:

- **Don't** 문서의 light/dark 색을 합성 tonal ramp나 추정한 시스템 컨트롤 색으로 바꾼다.
- **Don't** 코드 비교를 고정 가로 배치로 만들거나 창 너비와 비교 영역 너비의 임계값을 혼용한다.
- **Don't** 네이티브 버튼·입력 필드를 웹 스타일의 크기·포커스·모서리로 덮어쓴다.
- **Don't** 사용하지 않는 색이나 존재하지 않는 shadow·motion 정책을 문서 토큰에 추가한다.
