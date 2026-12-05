# AISync

<!-- impeccable:product-schema 1 -->

## Platform

Native macOS, SwiftUI. Minimum macOS 26.0.

## Users

여러 Mac에서 Codex 또는 Claude Code를 사용하는 개발자. 저장소와 기존 UI를 근거로 한 작업 대상이며, 사용자는 전체 UI 리모델링의 방향 결정을 위임했다.

## Product Purpose

같은 공급자의 사용자 규칙, 스킬, MCP, 플러그인 설치 의도를 GitHub 저장소를 통해 Mac 사이에서 선택적으로 동기화한다. 공급자 간 설정을 번역하지 않는다.

## Operating Context

GitHub Device Flow 로그인과 저장소 연결 후 변경을 확인한다. 파일별 비교, 충돌과 삭제 선택, 적용 검토를 거쳐 동기화한다. 로컬 백업과 부분 실패 복구가 있다.

## Capabilities and Constraints

- 토큰, 대화 기록, 캐시, 프로젝트 trust 상태, `.env`는 동기화하지 않는다.
- 비밀값과 기기별 경로는 로컬 바인딩으로 유지한다.
- 원본 재확인, 충돌·삭제 확인, 백업과 복구를 유지한다.
- UI는 기존 영문 문구와 접근성 식별자, 네이티브 컨트롤을 보존한다.
- 실제 사용자 설정과 GitHub 쓰기는 UI 검증에 사용하지 않는다.

## Brand Commitments

AISync 이름과 앱 아이콘을 사용한다. 공급자는 이름과 시스템 기호로 표시한다.

## Evidence on Hand

SwiftUI 구현, XCTest 및 UI fixture, AISync 앱 아이콘. 별도의 사진, 고객 수치, 추천사는 없으며 만들지 않는다.

## Product Principles

- 적용 전에 양쪽 내용을 읽고 선택할 수 있어야 한다.
- 연결 상태와 적용 준비 상태를 쉽게 구분한다.
- 중요한 확인은 설명과 함께 유지한다.
- macOS 키보드와 접근성 관례를 따른다.
