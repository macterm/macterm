<p align="center">
  <img src="../icon.png" width="80" alt="" />
</p>

<h1 align="center">Macterm v2의 새로운 기능</h1>

<p align="center">
  버전 1 이후의 새로운 기능과 변경 사항입니다.
</p>

## 중첩 프로젝트

프로젝트에 탭과 다른 프로젝트를 넣을 수 있습니다.

<video src="../clips/01-nested-projects.mp4" autoplay loop></video>

## Markdown 페인

Markdown 파일이 터미널 옆에 열립니다.

<video src="../clips/03-markdown-pane.mp4" autoplay loop></video>

## 탭 미리 보기

사이드바의 탭에 포인터를 올려놓으면 탭의 내용이 보입니다.

<video src="../clips/06-tab-previews.mp4" autoplay loop></video>

## 핀치로 확대

트랙패드에서 두 손가락을 벌리면 페인의 화면이 확대됩니다.

<video src="../clips/07-pinch-zoom.mp4" autoplay loop></video>

## 프로젝트 카드

프로젝트 화면에 원하는 카드를 추가하고 배치할 수 있습니다.

<video src="../clips/08-project-cards.mp4" autoplay loop></video>

## 원격 프로젝트

원격 호스트는 설정이 필요 없고 로그인은 한 번이면 됩니다.

<video src="../clips/02-remote-host.mp4" autoplay loop></video>

## 프로젝트 인사이트

프로젝트 인사이트는 프로젝트에서 멈춘 곳을 보여 줍니다. Mac의 Apple Intelligence를 사용하므로 Apple Intelligence를 지원하는 Mac에서만 사용할 수 있습니다.

<video src="../clips/04-project-insights.mp4" autoplay loop></video>

## 프로그램 상태

탭에 프로그램의 상태가 표시됩니다.

<video src="../clips/05-program-status.mp4" autoplay loop></video>

## MCP 서버

코딩 에이전트는 Macterm의 [MCP 서버](https://macterm.thdxg.dev/docs/cli#mcp-server)를 통해 탭과 페인을 사용할 수 있습니다.

## 더 많은 기능

- 설정에서 터미널의 테마, 글꼴, 창 여백을 바꿀 수 있습니다.
- 설정에서 ⌘F를 누르면 원하는 설정을 찾을 수 있습니다.
- 컨텍스트 메뉴에 각 동작의 단축키가 표시됩니다.
- GitHub 및 Tailscale 확장 프로그램이 새로 추가되었습니다.
- Dock 아이콘의 색상 테마를 고를 수 있습니다.
- 사용자화로 Git 확장 프로그램의 Status 카드를 프로젝트 화면에 추가하면 브랜치와 변경된 파일이 보입니다.

## 변경 사항

- 윈도우와 탭이 같은 폴더에서 다시 열렸습니다.
- 로컬 페인에서 실행 중인 프로그램은 업데이트 후에도 계속 실행됩니다. 프롬프트에서 대기하던 페인은 새 셸을 시작합니다.
- 코딩 에이전트용 Macterm 스킬은 MCP 서버로 대체되었습니다.
- 실행 시간이 5초 미만인 명령은 끝나도 알림을 보내지 않습니다.
- 페인이 최대 500MB까지 더 많은 스크롤백을 보관합니다.
- 스크립트에서는 제어 소켓 대신 `macterm api call`을 사용합니다.
- 이제 기본적으로 선택한 텍스트가 클립보드에 복사되지 않습니다. 선택할 때마다 복사하려면 설정 → 일반에서 **선택 시 복사**를 켜십시오.
- 설정의 백그라운드 SSH 스위치와 탭 상태 스위치가 없어졌습니다.
