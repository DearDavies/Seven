<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>AI 번역, 스크린샷 주석, 온디바이스 텍스트 인식을 하나로 묶은 네이티브 macOS 메뉴 막대 앱.</strong>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<h3 align="center"><a href="https://github.com/crismakes/Seven/releases/latest">최신 릴리스 다운로드</a></h3>

<p align="center">Apple 서명 및 공증 완료 · 앱 내 자동 업데이트 지원</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <strong>한국어</strong> · <a href="README.es.md">Español</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/ui-overview-dark.png" />
    <img src="Docs/assets/ui-overview.png" width="840" alt="Seven 기능 한눈에 보기: 멀티 서비스 번역, 기록 및 즐겨찾기, 원본 이미지 대조 OCR, 스크린샷 주석, 스크롤 캡처, 번역 서비스 설정." />
  </picture>
</p>

## 왜 Seven인가요

외국어 문서를 읽고, 다른 언어로 답장하고, 스크린샷에 주석을 다는 작업을 모두 하나의 메뉴 막대 앱에서 처리할 수 있습니다. Seven은 MIT 라이선스로 공개된 오픈소스이며 Apple 공증을 받았습니다.

## 주요 기능

### 앱을 넘나드는 번역과 다듬기

- **선택 영역 번역 및 입력 번역** — 다른 앱에서 텍스트를 선택한 뒤 단축키를 누르거나, 입력 단축키로 번역 패널을 바로 열 수 있습니다. 대상 언어를 직접 고르거나 자주 쓰는 두 언어 사이에서 자동으로 선택하게 할 수 있습니다.
- **스크린샷 번역** — 단축키를 눌러 이미지 속 글자나 자막처럼 드래그로 선택할 수 없는 영역을 지정하세요. Mac에서 텍스트를 인식해 번역 패널로 바로 전달합니다.
- **이미지 내 번역** — 스크린샷 번역과 같은 안내로 영역을 선택합니다. 스크린샷 도구 막대에서도 번역을 시작할 수 있습니다. 이미지 내 문자는 Mac에서 인식하며, 처리 중에는 스캔 효과가 선택 영역을 위에서 아래로 지나가며, 잠시 멈춘 뒤 반복됩니다. 번역 서비스의 초기 기본값은 번역 목록의 첫 항목입니다. 두 번 클릭 동작을 화면 고정으로 설정하면 빈 영역에서 현재 보이는 이미지를 고정할 수 있습니다.
- **번역하여 바꾸기** — 편집 가능한 입력란에서 텍스트를 선택한 뒤 단축키를 누르세요. Seven이 원래 입력란과 선택 영역을 확인한 후 번역문으로 제자리에 덮어씁니다. 메신저나 이메일 입력창에서 모국어로 초안을 작성한 뒤 바로 영어로 바꿀 수 있습니다.
- **번역 서비스와 음성 읽기** — Apple 번역, Youdao, Google 및 다운로드 가능한 오프라인 영중 사전을 지원합니다. API 키를 입력하면 OpenAI, Claude, Gemini, DeepSeek 등 스트리밍 서비스나 호환 엔드포인트도 연결할 수 있으며, 원문과 결과 모두 복사 및 음성 읽기가 가능합니다.
  자동 재시도 후에도 Google 번역의 액세스 제한이 표시되면 다른 네트워크나 프록시 서버로 전환한 후 다시 시도하세요.
- **사용자 지정 AI 프롬프트** — 번역 패널 안에서 요약, 재작성, 핵심 정리를 바로 실행하세요. 결과는 네이티브 Markdown으로 깔끔하게 표시되며 코드 블록은 원클릭으로 복사할 수 있습니다.
- **기록 및 즐겨찾기** — 원문과 번역문으로 여러 서비스의 기록을 검색하고, 자주 보는 항목을 즐겨찾기에 따로 모아 JSON이나 Markdown으로 내보낼 수 있습니다.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="380" alt="선택 영역 번역 데모" /><br />
      <sub><b>선택 영역 번역</b> — 어느 앱에서나 텍스트를 선택하고 단축키로 즉시 번역</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="380" alt="스크린샷 번역 데모" /><br />
      <sub><b>스크린샷 번역</b> — 이미지나 차트 속 텍스트를 캡처해 온디바이스 인식 후 번역</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="Docs/assets/demo-translate-replace.gif" width="680" alt="번역하여 바꾸기 데모" /><br />
  <sub><b>번역하여 바꾸기</b> — 채팅창이나 입력란에 모국어로 작성하고 제자리에서 바로 번역문으로 교체</sub>
</p>

### 캡처, 주석 및 화면 고정

- **영역, 창 및 스마트 선택** — 화면을 고정한 채 영역이나 창을 선택하고, 여러 창을 조합하거나 마지막 영역을 복원하고 HEX 색상 값을 복사할 수 있습니다. 스마트 선택을 켜면 창 안의 UI 요소도 직접 고를 수 있습니다.
- **비파괴 주석** — 화살표, 도형, 번호 말풍선, 텍스트, 모자이크, 스포트라이트를 추가할 수 있습니다. 실행 취소·다시 실행을 지원하며 원본 해상도 그대로 PNG/JPG 내보내기 또는 macOS 공유 메뉴로 전달할 수 있습니다. 팀원에게 수정이 필요한 버튼을 화살표로 짚어 줄 때 유용합니다.
- **스크롤 캡처** — 위나 아래로 스크롤하면 실시간 미리보기와 함께 긴 스크린샷을 이어 붙입니다. 완료 후 바로 주석, 복사, 저장, 공유, 화면 고정 또는 텍스트 추출을 이어갈 수 있습니다.
- **플로팅 핀(화면 고정)** — 스크린샷, 클립보드 이미지 또는 텍스트를 다른 창 위에 항상 띄워 둘 수 있습니다. 확대/축소와 불투명도를 조절하거나 고정된 상태에서 바로 다시 주석을 달 수 있어 디자인 작업 시 참고 이미지를 띄워 두기에 좋습니다.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-annotate.gif" width="400" alt="스크린샷 주석 데모" /><br />
      <sub><b>캡처 및 주석</b> — 비파괴 도구로 영역을 표시하고 깔끔하게 내보내기</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-scrolling-capture.gif" width="400" alt="스크롤 캡처 데모" /><br />
      <sub><b>스크롤 캡처</b> — 부드러운 60fps 이어 붙이기와 실시간 미리보기로 긴 페이지 캡처</sub>
    </td>
  </tr>
</table>

### Mac에서 바로 텍스트 추출

- **온디바이스 OCR 및 스마트 정리** — Apple Vision이 Mac에서 직접 문자를 인식합니다. 이미지 위에서 바로 텍스트를 선택하고, 옆 창에서 편집·단락 정리·번역·TXT 내보내기를 수행할 수 있습니다. 스캔 문서의 인용문을 원본과 대조해 교정한 뒤 노트로 복사해 보세요.
- **무음 OCR 및 이미지 가져오기** — 인식 결과를 클립보드로 바로 복사하거나 Finder의 「다음으로 열기」, 드래그 앤 드롭, 클립보드로 이미지를 OCR에 보낼 수 있습니다. 로컬 이미지를 바로 열어 주석을 다는 것도 가능합니다.

<p align="center">
  <img src="Docs/assets/demo-ocr.gif" width="680" alt="온디바이스 OCR 데모" /><br />
  <sub><b>온디바이스 OCR</b> — 원하는 영역에서 텍스트를 추출하고 원본 대조, 정리, 번역까지 한 번에</sub>
</p>

### 내 작업 흐름에 맞게 설정

- 설정에서 자주 쓰는 언어, 번역 서비스 순서, 전역 단축키, 스크린샷 도구 막대를 자유롭게 조정할 수 있습니다. 번역 패널은 커서를 따라오거나 마지막 위치를 기억하고, 화면에 고정해 둘 수도 있습니다.
- 색상 모드는 시스템, 라이트, 다크 중에서 썸네일로 결과를 미리 보며 고를 수 있고, 라이트와 다크에 각각 내장 테마를 지정할 수 있습니다. 테마는 번역 패널, 플로팅 핀, OCR 결과, 스크린샷 도구에 전체 적용되며, 설정 창은 macOS 외관을 유지하고 테마의 강조 색상만 반영합니다.
- 동작 줄이기(Reduce Motion)와 6개 인터페이스 언어(영어, 중국어 간체, 중국어 번체, 일본어, 한국어, 스페인어)를 지원합니다.

<p align="center">
  <img src="Docs/assets/demo-settings.gif" width="680" alt="설정 및 테마 데모" /><br />
  <sub><b>설정 및 테마</b> — 단축키, 번역·OCR 서비스, 도구 막대 및 외관을 취향대로 구성</sub>
</p>

## 다운로드

Apple Silicon 및 Intel Mac의 **macOS 14.0(Sonoma) 이상**에서 실행됩니다.

**Homebrew로 설치:**

```sh
brew install --cask crismakes/tap/seven
```

**또는 직접 다운로드:**

1. **Assets**에서 `.dmg`를 내려받아 열거나 `.zip`을 내려받아 압축을 풉니다. [GitHub 최신 릴리스](https://github.com/crismakes/Seven/releases/latest)
2. **Seven**을 **Applications(응용 프로그램)** 폴더로 드래그한 뒤 실행합니다.

Seven은 업데이트를 자동으로 확인합니다. **설정 → 앱 정보**에서 수동으로 확인하거나 **자동으로 다운로드 및 설치**를 켤 수 있습니다. 서명 및 공증된 릴리스는 [업데이트 피드](appcast.xml)에 게시됩니다.

앱 간 선택 번역, 번역하여 바꾸기, 선택적 스마트 요소 선택에는 **손쉬운 사용** 권한이 필요합니다. 스크린샷, 스크롤 캡처, 스크린샷 번역 및 화면 OCR에는 **화면 기록** 권한이 필요합니다.

<details>
<summary>기본 키보드 단축키</summary>

| 기능 | 기본 단축키 |
|---|---|
| 선택 영역 번역 | `⌥D` |
| 입력 번역 | `⌥A` |
| 스크린샷 번역 | `⌥S` |
| 번역하여 바꾸기 | `⌃⌥T` |
| 영역 스크린샷 | `⌃⌥S` |
| 영역 OCR | `⌃⌥O` |
| 기타 캡처, 이미지, OCR 및 화면 고정 동작 | 기본값 미지정 |

</details>

## 개인정보 보호

- **텔레메트리 없음** — Seven은 사용 통계를 수집하지 않습니다.
- **자격 증명은 Mac에만 보관** — API 키는 서비스 인스턴스별로 로컬 파일(`0700` 디렉터리 권한, `0600` 파일 권한)에 저장되며 내보내기 및 로그에서 제외됩니다.
- **온디바이스 OCR** — Apple Vision이 로컬에서 텍스트를 인식합니다. 온라인 번역 사용 시에만 선택한 서비스로 텍스트가 전송됩니다. 로컬 언어 감지가 불확실할 경우 선택한 온라인 감지기(기본값: Youdao)에 번역 입력 최대 500자가 전송될 수 있으며, 설정에서 온디바이스 감지만 사용하도록 바꿀 수 있습니다. 음성 합성은 기본적으로 Youdao를 사용하며 재생을 시작할 때만 오디오를 요청합니다.
- **기술 진단 로그** — 정식 릴리스에서는 진단 화면이 숨겨집니다. 개발 빌드 로그는 소요 시간·해상도 등 기술 지표만 기록하며 사용자 텍스트, 클립보드·OCR 내용, 이미지, 창 제목, 자격 증명은 기록하지 않습니다.

## 소스에서 빌드

<details>
<summary>Seven 빌드, 테스트 및 패키징</summary>

소스에서 빌드하고 패키징하려면 **Xcode 26 이상**이 필요합니다. 패키지 매니페스트는 Swift tools 5.9를 선언하지만, 고정된 Markdown 의존성이 **Swift 6.2 이상**(Xcode 26 포함)을 요구합니다.

```sh
git clone https://github.com/crismakes/Seven.git
cd Seven

swift build
swift test

# Developer ID Application 서명 인증서가 없는 경우 최초 1회 실행
./setup-local-signing.sh

./build-app.sh release
open Seven.app
```

첫 빌드 시 SwiftPM이 고정된 의존성을 내려받습니다. 패키징 스크립트는 `SEVEN_SIGN_IDENTITY`에 지정된 인증서 이름이나 SHA-1 지문을 우선 사용하며, 미지정 시 키체인의 Developer ID Application, 그다음 로컬 개발 서명으로 대체합니다. `--local-signing`으로 Developer ID 자동 감지를 건너뛰거나 `--universal`로 Apple Silicon과 Intel 겸용 패키지를 만들 수 있습니다. 격리된 개발용 빌드는 `./build-app.sh release --variant dev`를 실행하세요.

자세한 내용은 [엔지니어링 가이드라인(중국어 간체)](AGENTS.md) 및 [메인테이너 릴리스 가이드(중국어 간체)](Docs/Release.md)를 참고하세요.

</details>

## 감사의 말

Seven은 앱 업데이트에 [Sparkle](https://sparkle-project.org/), 네이티브 Markdown 렌더링에 [swift-markdown](https://github.com/swiftlang/swift-markdown), 선택적 오프라인 영중 사전 데이터에 [ECDICT](https://github.com/skywind3000/ECDICT)를 사용합니다.

또한 Bob, Easydict, Snipaste 같은 훌륭한 macOS 유틸리티에서 많은 영감을 받았습니다.

커뮤니티 링크: [LINUX DO](https://linux.do/)

## 라이선스 및 피드백

Seven은 [MIT 라이선스](LICENSE)로 배포됩니다. 버그 제보 및 기능 제안은 [GitHub Issues](https://github.com/crismakes/Seven/issues), 사용자 지정 AI 프롬프트 공유와 질문은 [Discussions](https://github.com/crismakes/Seven/discussions)를 이용해 주세요. 비공개 보안 취약점 제보는 [SECURITY.md](SECURITY.md)를 참고하시기 바랍니다.
