<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>스크린샷, 화면 녹화, 온디바이스 OCR, 클립보드 임시 보관함, AI 번역을 하나로 담은 무료 오픈소스 네이티브 macOS 메뉴 막대 앱(DMG 약 3.3 MB).</strong>
</p>

<p align="center">
  <a href="https://appseven.top">공식 웹사이트</a> ·
  <a href="https://github.com/crismakes/Seven/releases/latest">최신 릴리스 다운로드</a> ·
  <a href="https://github.com/crismakes/Seven/issues">버그 제보 / 기능 요청</a>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <strong>한국어</strong> · <a href="README.es.md">Español</a>
</p>

### 메뉴 막대 앱 4~5개를 가벼운 Swift 앱 하나로

| 일상 워크플로 | 대표적인 Mac 도구 | Seven (무료 · MIT) |
| --- | --- | --- |
| 스크린샷, 스크롤 캡처 및 MP4/GIF 녹화 | CleanShot X / Shottr / Snipaste / Kap / Xnip | 기본 내장 — 60fps 스크롤 캡처, 비파괴 주석, 녹화 중 주석 지원 |
| 클립보드 기록 및 화면 가장자리 임시 보관함 | Paste / Maccy / PastePal / Yoink / Dropover | 기본 내장 — 로컬 전용 클립보드 기록 + 기본 카드 및 빨랫줄 가장자리 임시 보관함 |
| 오프라인 OCR | TextSniper / OwlOCR / TRex / NormCap | 기본 내장 — Apple Vision 온디바이스 OCR, 다단 레이아웃 자동 정리 및 QR 코드 인식 |
| 앱 간 번역 및 이미지 내 번역 | DeepL / PopClip / Mate Translate / Easydict / Pot | 내장 — API 키 없이 바로 사용(Apple / Google / Youdao 및 오프라인 사전), OpenAI / Claude / Gemini / DeepSeek 등 BYOK 지원 |
| 화면 → AI Agent 전달 | 수동 가리기·저장 후 창 전환해 붙여넣기 | **자격 증명·이메일 오프라인 자동 가리기 + Claude, Cursor, 터미널로 원클릭 빠른 붙여넣기** |

## 설계 철학

Seven은 번역, 스크린샷, 주석, 화면 녹화, 화면 고정, 클립보드, OCR처럼 일상에서 자주 이어지는 화면 워크플로를 **가볍고 간결하며 절제된** 네이티브 macOS 도구 하나에 담았습니다. 기능을 점점 더 복잡하게 만드는 것이 아니라, 가장 중요한 일을 **더 간결하고 손에 익게** 만드는 것이 목표입니다.

AI가 점점 더 강력해지는 시대에 무겁고 복잡한 기능의 상당수는 더 이상 필요하지 않습니다. Seven은 화면 정보의 수집과 정리에 집중해 텍스트, 스크린샷, 영상을 **다른 앱이나 자신의 AI Agent**로 손쉽게 넘기고, 할 일을 마치면 조용히 물러납니다.

## 주요 기능

### 앱을 넘나드는 번역과 다듬기

- **선택 영역·입력·스크린샷 번역** — 어느 앱에서나 텍스트를 선택하고 단축키나 선택 사항인 마우스 선택으로 바로 번역합니다. 입력 창을 열거나 이미지와 자막을 영역으로 지정해 번역할 수도 있으며, 제1·제2 언어를 자동으로 전환합니다.
- **이미지 내 번역** — 번역문을 이미지의 원래 위치에 채워 넣고, 원본과 비교하며 복사, 저장하거나 계속 편집할 수 있습니다.
- **번역하여 바꾸기** — 채팅창이나 편집기에서 모국어로 쓴 초안을 한 번에 번역문으로 바꿉니다.
- **멀티 서비스·AI 프롬프트·기록** — Apple 번역, Youdao, Google과 오프라인 영중 사전을 기본 제공하며, OpenAI, Claude, Gemini, DeepSeek 등 호환 API를 연결해 사용자 지정 프롬프트, 읽어주기, 기록과 즐겨찾기를 사용할 수 있습니다.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="400" alt="선택 영역 번역 데모" /><br />
      <sub><b>선택 영역 번역</b> — 어느 앱에서나 텍스트를 선택하고 단축키로 즉시 번역</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="400" alt="스크린샷 번역 데모" /><br />
      <sub><b>스크린샷 번역</b> — 이미지나 자막 속 텍스트를 캡처해 온디바이스 인식 후 번역</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-image-translation.gif" width="400" alt="이미지 내 번역 데모" /><br />
      <sub><b>이미지 내 번역</b> — 이미지 위 텍스트를 제자리에 번역해 비교·복사·저장</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-translate-replace.gif" width="400" alt="번역하여 바꾸기 데모" /><br />
      <sub><b>번역하여 바꾸기</b> — 채팅창이나 입력란에 모국어로 작성하고 제자리에서 바로 번역문으로 교체</sub>
    </td>
  </tr>
</table>

### 캡처, 주석 및 화면 고정

- **영역, 창 및 스마트 선택** — 화면을 고정한 뒤 영역을 드래그하거나 창을 클릭하거나 컨트롤을 자동으로 감지합니다. 색상을 추출해 HEX 값을 복사할 수도 있습니다.
- **비파괴 주석** — 화살표, 도형, 번호, 텍스트, 모자이크, 스포트라이트를 추가하고 원본 해상도로 PNG / JPG를 내보내거나 macOS 공유로 보냅니다.
- **스크롤 캡처** — 스크롤하는 동안 이어 붙이며 미리 보고, 최대 60,000픽셀까지 바로 내보내거나 편집기에서 계속 주석을 달 수 있습니다.
- **화면 녹화** — 선택한 영역을 MP4 또는 GIF로 녹화하고, 녹화 중 주석과 일시 정지를 지원하며, 끝나면 미리 보기에서 다듬어 한 번에 복사, 저장하거나 다른 앱으로 보냅니다.
- **플로팅 핀(화면 고정)** — 스크린샷, 클립보드 이미지나 텍스트를 화면 맨 앞에 고정하고 크기와 투명도를 조절하거나 다시 주석을 달 수 있습니다.
- **최근 사용한 앱으로 보내기** — 도구 막대에 추가한 앱이 표시되며, 클릭하면 스크린샷이나 녹화를 해당 앱으로 보내 붙여 넣기를 시도합니다. [더 알아보기](https://appseven.top/features/#quick-paste)
- **민감 정보 가리기** — 자격 증명, 이메일 주소, 전화번호를 Mac에서 감지해 자동으로 가리고, 블록별로 조정하거나 ⌘Z로 한 번에 되돌릴 수 있습니다.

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
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="빠른 붙여넣기 데모" /><br />
      <sub><b>빠른 붙여넣기</b> — 도구 막대의 최근 사용한 앱 아이콘을 클릭해 대상 앱으로 한 번에 복사 및 붙여넣기</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="화면 녹화 데모" /><br />
      <sub><b>화면 녹화</b> — 영역을 선택해 녹화하고 녹화 중 주석을 추가한 뒤, 다듬어서 MP4 / GIF로 복사하거나 저장</sub>
    </td>
  </tr>
</table>

### 임시 보관함과 클립보드 관리

- **클립보드 기록** — 켜 두면 복사한 텍스트·링크·이미지·파일을 자동으로 모아 스크린샷, 녹화와 함께 보관합니다.
- **목록과 검색** — 내 목록에 정리하거나 스마트 목록으로 조건에 따라 자동 분류하고, 검색으로 다시 찾을 수 있습니다.
- **바로 꺼내 쓰기** — 화면 가장자리나 단축키로 열어 클릭으로 복사하고 드래그해 사용하며, 여러 개를 선택하거나 미리 볼 수 있습니다. 스크린샷은 오른쪽 클릭으로 OCR과 번역도 할 수 있습니다.
- **두 가지 스타일** — 기본 카드 또는 항목을 줄에 집어 거는 빨랫줄 중에서 고를 수 있습니다.

<p align="center">
  <img src="Docs/assets/demo-screenshot-history.gif" width="800" alt="임시 보관함과 클립보드 관리 데모" /><br />
  <sub><b>임시 보관함</b> — 복사한 내용과 스크린샷을 화면 가장자리에서 열어 여러 개를 드래그하고, 목록별로 보거나 빨랫줄 스타일로 전환</sub>
</p>

### 온디바이스 OCR 및 개인화 설정

- **온디바이스 OCR 및 스마트 정리** — Apple Vision으로 오프라인 인식하므로 인터넷이 필요 없습니다. 원본 이미지에서 바로 텍스트를 선택하고, 다단 레이아웃을 자동으로 정리하며, 결과를 한 번에 번역으로 보냅니다. 무음 OCR로 바로 복사하거나 QR 코드를 인식하고, Finder, 드래그 앤 드롭, 클립보드에서 이미지를 가져올 수도 있습니다.
- **AI 비전 OCR(선택 사항)** — 기기 내 인식 결과가 부족할 때 비전 모델을 연결해 다시 인식할 수 있습니다. 현재 이미지는 AI 소스로 전환하거나 다시 인식할 때만 선택한 서비스로 전송됩니다.
- **테마 및 기타 사용자 지정** — 라이트와 다크 모드에 각각 기본 제공 테마를 고르고, 메뉴 막대 아이콘은 네 가지 중에서 선택하거나 숨길 수 있습니다. 단축키, 번역과 OCR 서비스 순서, 스크린샷 도구 막대 버튼, 메뉴 막대에 표시할 명령을 직접 정할 수 있으며 인터페이스는 6개 언어를 지원합니다.
- **설정 가져오기 및 내보내기** — 설정, 단축키, 번역 및 OCR 서비스 구성을 JSON 파일로 백업하거나 다른 Mac으로 이전할 수 있으며, API 키 포함 여부도 선택할 수 있습니다.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-ocr.gif" width="400" alt="온디바이스 OCR 데모" /><br />
      <sub><b>온디바이스 OCR</b> — 원하는 영역에서 텍스트를 추출하고 원본 대조, 정리, 번역까지 한 번에</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-settings.gif" width="400" alt="설정 및 테마 데모" /><br />
      <sub><b>설정 및 테마</b> — 단축키, 번역·OCR 서비스, 도구 막대 및 외관을 취향대로 구성</sub>
    </td>
  </tr>
</table>

## URL 스킴과 외부 연동

| URL | 동작 |
| --- | --- |
| `seven://translate` | 입력 번역(`text`, `from`, `to` 선택 지정 가능) |
| `seven://translate-selection` | 선택 텍스트 번역 |
| `seven://translate-screenshot` | 스크린샷 번역 |
| `seven://ocr` | 영역 OCR |
| `seven://screenshot` | 영역 스크린샷 |
| `seven://long-screenshot` | 스크롤 스크린샷 |
| `seven://pin-clipboard` | 클립보드에서 고정 |
| `seven://settings` | 설정 열기 |

`text`는 UTF-8로 퍼센트 인코딩하세요. `from`과 `to`는 선택 항목이며 `en`, `zh-Hans`, `ja` 등 언어 코드나 `auto`를 지정합니다. 생략하면 현재 설정을 사용합니다.

- **PopClip** — 아래 4줄을 선택하거나 [Seven.popcliptxt](Tools/Seven.popcliptxt)를 내려받은 뒤 PopClip에서 확장을 설치합니다.

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — Quicklink를 만들고 `seven://ocr` 또는 `seven://translate?text={argument name="Text"}`를 입력합니다.
- **단축어** — **URL 열기** 동작을 추가하고 위 표의 `seven://` URL을 입력해 호출할 수 있습니다.

예시:

```sh
open 'seven://translate?text=Hello%20Seven&from=en&to=ja'
```

## 다운로드

Apple Silicon 및 Intel Mac의 **macOS 14.0(Sonoma) 이상**에서 실행됩니다.

**Homebrew로 설치:**

```sh
brew install --cask crismakes/tap/seven
```

**또는 직접 다운로드:**

1. **Assets**에서 `.dmg`를 내려받아 열거나 `.zip`을 내려받아 압축을 풉니다. [GitHub 최신 릴리스](https://github.com/crismakes/Seven/releases/latest)
2. **Seven**을 **Applications(응용 프로그램)** 폴더로 드래그한 뒤 실행합니다.

Seven은 업데이트를 자동으로 확인하며, **설정 → 앱 정보**에서 수동으로 확인할 수도 있습니다. 업데이트 피드: [Apple Silicon](appcast-arm64.xml), [Intel](appcast-x86_64.xml), [구 유니버설](appcast.xml).

처음 실행할 때 안내에 따라 권한을 허용하세요. 선택 번역, 번역하여 바꾸기, 스마트 선택에는 **손쉬운 사용**, 스크린샷, 화면 녹화, 스크린샷 OCR에는 **화면 기록** 권한이 필요합니다.

## 개인정보 보호

- **충돌 및 진단 정보를 자동으로 보내지 않음** — Seven에는 충돌 보고 기능이 없습니다. 문제가 생기면 **설정 → 앱 정보**에서 진단 패키지를 내보낼 수 있습니다. 원문, 번역문, 스크린샷, API 키 등은 포함되지 않으며 보낼지는 사용자가 결정합니다.
- **자격 증명은 Mac에만 보관** — API 키는 본인만 읽을 수 있는 로컬 파일에 저장되며 내보내기와 로그에 포함되지 않습니다.
- **클립보드 수집은 직접 켤 때만** — 기본으로 꺼져 있으며, 수집한 내용은 이 Mac에만 저장됩니다. 자동 수집은 암호 입력란에서 복사한 내용을 건너뛰고, 수집하지 않을 앱도 지정할 수 있습니다.
- **온디바이스 OCR 및 선택적 외부 전송** — 텍스트 인식은 기본적으로 Mac에서 처리합니다. 온라인 번역, 읽어주기 또는 선택한 AI 비전 서비스를 사용할 때만 해당 내용이 선택한 서비스로 전송됩니다. 언어를 판단하기 어려우면 최대 500자가 온라인 감지 서비스로 전송될 수 있으며, 설정에서 기기 내 감지만 사용하도록 바꿀 수 있습니다.
- **기술 진단 로그** — 로컬 로그에는 처리 시간, 크기 등 기술 지표만 기록되고 사용자 콘텐츠는 포함되지 않으며, 진단 패키지를 내보낼 때만 Mac 밖으로 나갑니다.

## 소스에서 빌드

<details>
<summary>Seven 빌드, 테스트 및 패키징</summary>

소스에서 빌드하고 패키징하려면 **Xcode 26 이상**이 필요합니다. 패키지 매니페스트는 Swift tools 5.9를 선언합니다.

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

첫 빌드 시 SwiftPM이 고정된 의존성을 내려받습니다. 패키징 스크립트는 `SEVEN_SIGN_IDENTITY`에 지정된 인증서 이름이나 SHA-1 지문을 우선 사용하며, 미지정 시 키체인의 Developer ID Application, 그다음 로컬 개발 서명으로 대체합니다. `--local-signing`으로 Developer ID 자동 감지를 건너뛰거나 `--arch arm64|x86_64`로 단일 아키텍처를 지정하거나 `--universal`로 Apple Silicon과 Intel 겸용 패키지를 만들 수 있습니다. 격리된 개발용 빌드는 `./build-app.sh release --variant dev`를 실행하세요.

자세한 내용은 [엔지니어링 가이드라인(중국어 간체)](AGENTS.md) 및 [메인테이너 릴리스 가이드(중국어 간체)](Docs/Release.md)를 참고하세요.

</details>

## 감사의 말

Seven은 앱 업데이트에 [Sparkle](https://sparkle-project.org/), 네이티브 Markdown 렌더링에 [swift-cmark](https://github.com/swiftlang/swift-cmark), 선택적 오프라인 영중 사전 데이터에 [ECDICT](https://github.com/skywind3000/ECDICT)를 사용합니다.

또한 Bob, Easydict, Snipaste 같은 훌륭한 macOS 유틸리티에서 많은 영감을 받았습니다.

커뮤니티 링크: [LINUX DO](https://linux.do/)

## 라이선스 및 피드백

Seven은 [MIT 라이선스](LICENSE)로 배포됩니다. 버그 제보 및 기능 제안은 [GitHub Issues](https://github.com/crismakes/Seven/issues), 사용자 지정 AI 프롬프트 공유와 질문은 [Discussions](https://github.com/crismakes/Seven/discussions)를 이용해 주세요. 비공개 보안 취약점 제보는 [SECURITY.md](SECURITY.md)를 참고하시기 바랍니다.
