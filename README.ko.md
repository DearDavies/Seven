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

<p align="center">Apple 서명 및 공증 완료 · 앱 내 자동 업데이트 지원 · MIT 오픈소스</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <strong>한국어</strong> · <a href="README.es.md">Español</a>
</p>

## 설계 철학

Seven은 번역, 스크린샷, 주석, 화면 녹화, 화면 고정, OCR처럼 일상에서 자주 이어지는 화면 워크플로를 **가볍고 간결하며 절제된** 네이티브 macOS 도구 하나에 담았습니다. 기능을 점점 더 복잡하게 만드는 것이 아니라, 가장 중요한 일을 **더 간결하고 손에 익게** 만드는 것이 목표입니다.

AI가 점점 더 강력해지는 시대에 무겁고 복잡한 기능의 상당수는 더 이상 필요하지 않습니다. Seven은 화면 정보의 수집과 정리에 집중해 텍스트, 스크린샷, 영상을 **다른 앱이나 자신의 AI Agent**로 손쉽게 넘기고, 할 일을 마치면 조용히 물러납니다.

## 주요 기능

### 앱을 넘나드는 번역과 다듬기

- **선택 영역·입력·스크린샷 번역** — 어느 앱에서나 텍스트를 선택해 단축키나 마우스 선택 번역(텍스트 선택 후 번역 아이콘 표시, 클릭 또는 호버 실행, 더 많은 앱 호환, 제외할 앱 지원)으로 바로 번역하고, 입력 패널이나 이미지·자막 캡처 번역도 지원합니다. 자주 쓰는 두 언어 사이에서 대상 언어를 자동으로 전환합니다. 마우스 선택 번역의 앱 호환 기능은 기본적으로 꺼져 있습니다. 켜면 선택한 텍스트를 직접 읽지 못할 때 복사를 시도하므로 클립보드 내용이 바뀌거나 기록 앱에 텍스트가 저장될 수 있습니다. ‘제외할 앱’에서 ＋로 앱을 추가하세요. 앱을 선택하고 −를 누르면 해당 앱에서 번역 아이콘이 다시 표시됩니다.
- **이미지 내 번역** — 영역을 직접 지정하거나 스크린샷 도구 막대에서 실행해 번역문을 이미지 제자리에 겹쳐 표시합니다. 원본과 번역본 전환, 복사, 저장 및 추가 편집을 지원합니다.
- **번역하여 바꾸기** — 채팅창이나 입력란에서 모국어로 초안을 작성한 뒤 선택해 제자리에서 바로 번역문으로 교체합니다.
- **멀티 서비스·AI 프롬프트·기록** — Apple 번역, Youdao, Google, 다운로드 가능한 오프라인 영중 사전과 함께 OpenAI, Claude, Gemini, DeepSeek 등 호환 엔드포인트를 연결할 수 있으며, 사용자 지정 프롬프트, Markdown 렌더링, 음성 읽기, JSON/Markdown 내보내기를 지원합니다. 번역 설정 → 기록 및 즐겨찾기에서 기록 저장을 켜면 보관 한도를 설정할 수 있습니다. 꺼도 기존 기록과 즐겨찾기를 계속 볼 수 있습니다. 번역 설정에서 ‘기록 열기’에 단축키를 지정하거나 메뉴 막대에서 ‘기록’을 선택하세요.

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

- **영역, 창 및 스마트 선택** — 화면을 고정한 채 영역, 창 또는 UI 요소를 선택하고, 여러 창을 조합하거나 마지막 영역 복원 및 HEX 색상 복사를 지원합니다. ‘동작 및 표시’에서 캡처 영역에서 주석이 없는 곳을 이중 클릭할 때의 동작, 완료음, 십자선, 돋보기 및 그림자를 설정할 수 있습니다. 캡처 도구 막대 설정에서 각 단축키 오른쪽의 ‘표시’로 버튼을 표시하거나 숨깁니다. 영역 선택 중에는 단축키 힌트가 표시되며 포인터가 가까워지거나 선택 영역이 겹치면 숨겨집니다.
- **비파괴 주석** — 화살표, 도형, 번호 말풍선, 텍스트, 모자이크, 스포트라이트를 추가하며 실행 취소·다시 실행, 디스플레이 색상을 유지한 원본 해상도 PNG/JPG 내보내기 및 원본 해상도의 PNG 이미지 한 장을 복사할 수 있는 macOS 공유를 지원합니다. 스크롤 캡처 편집기에서 이미지를 스크롤하여 볼 수 있습니다. 선택 영역을 벗어난 주석은 편집 화면과 내보낸 이미지에서 잘립니다.
- **스크롤 캡처** — 위아래로 스크롤하며 긴 스크린샷을 이어 붙이며 실시간 미리보기와 픽셀 크기를 표시하며 최대 60,000픽셀 높이까지 이어 붙입니다. 미리보기가 선택 영역 오른쪽에 있으면 위쪽 가장자리를 맞추고, 선택 영역이 높으면 그 높이까지 커집니다. 「복사」「저장」 또는 앱 아이콘을 누르면 편집기 없이 바로 출력하고, 편집기를 열어 주석·화면 고정·텍스트 추출을 할 수도 있습니다.
- **화면 녹화** — 스크린샷 도구 막대에서 시작하거나 메뉴 막대의 ‘영역 녹화’ 또는 전용 단축키로 영역을 선택합니다. ‘화면 녹화 설정 → 저장 및 내보내기’에서 저장 위치, MP4 화질과 프레임률, GIF 화질을 설정합니다. 작은 영역은 최소 100 × 100 pt까지 자동으로 확장됩니다. 녹화 전에 크기와 위치를 미세 조정하고 MP4(15/24/30/60 fps) 또는 차분 압축 GIF를 고를 수 있습니다. 시스템 오디오와 지정 마이크의 단일 트랙 믹싱, 일시 정지 및 재개, 자동 페이드 실시간 주석, 클릭 파문 및 비밀번호 안전 단축키 표시를 지원합니다. 클릭 파문과 마우스 포인터 녹화를 모두 켜면 녹화 영상에서 마우스 버튼을 누를 때 포인터가 작아지고 놓으면 살짝 튕기며 돌아옵니다. 체크 표시를 누르거나 녹화 단축키를 다시 누르면 녹화를 끝내고 복사합니다. 바로 저장할 수도 있습니다. 녹화 완료 알림음을 켜면 복사 또는 저장에 성공할 때 별도의 macOS 시스템 사운드가 울립니다. MP4는 녹화 시간에 제한이 없습니다. GIF 프레임률은 화질에 따라 자동으로 조정됩니다. GIF 녹화 시 마지막 10초 동안 카운트다운이 표시되며, 60초가 되면 자동으로 녹화가 끝나고 편집 창이 열립니다. 가위 아이콘을 누르면 미리보기 오른쪽 위에 선택한 화질의 출력 해상도가 표시됩니다. 파일 크기는 자르기 막대 위의 선택 구간 길이 오른쪽에 표시됩니다. 재생과 자르기는 한 막대에서 조작합니다. 구간 길이는 초 단위로 반올림하고 1초보다 짧으면 ‘1초 미만’으로 표시하며, 자르기 정밀도는 유지됩니다. 0.5×~2× 재생 속도는 미리보기에만 적용됩니다. 화질은 녹화 전에 설정에서 선택합니다. 미리보기 왼쪽 아래에는 형식과 화질이 읽기 전용으로 표시됩니다. 처리 시간이 400밀리초를 넘으면 처리 중 표시가 나타납니다. 기다리는 동안 재생하거나 자르거나 창을 닫을 수 있습니다. 완료 후 macOS 공유(AirDrop), 복사, 저장 또는 최근 앱으로 바로 붙여넣기를 할 수 있습니다.
- **플로팅 핀(화면 고정)** — 스크린샷, 클립보드 이미지 또는 텍스트를 다른 창 위에 띄워 확대/축소, 불투명도 조절 및 제자리 재주석을 지원합니다. 가장자리나 모서리를 드래그하면 원래 비율을 유지하면서 크기를 조절할 수 있습니다. 스크린샷 편집기에서 화면에 고정할 때는 소리가 나지 않습니다. 고정 이미지의 ‘동작 및 표시’에서 휠 동작, 텍스트 선택 및 복사, 그림자를 설정할 수 있습니다.
- **임시 보관함** — 일반 스크린샷과 스크롤 캡처를 복사, 저장 또는 화면에 고정하거나 화면 녹화(MP4 또는 GIF)를 복사, 빠른 붙여넣기 또는 저장하면 결과물이 기본적으로 이 Mac에 저장됩니다. 메뉴 막대 또는 화면 상단·왼쪽·오른쪽 가장자리에서 열 수 있습니다. 카드에 캡처 시간과 픽셀 크기가 표시됩니다. 카드를 클릭하면 복사 후 닫히고, 드래그하면 PNG로 내보낼 수 있습니다. 카드 왼쪽 위의 원이나 ⌘-클릭으로 여러 개를 선택해 함께 드래그하거나 삭제할 수 있습니다. 우클릭하면 OCR, 이미지 번역, Finder에서 보기를 할 수 있습니다. 화면 녹화 카드에는 형식과 길이가 표시되며, 클릭하면 파일이 복사됩니다. 설정 → 임시 보관함에서 임시 보관함을 끄거나, 열리는 가장자리를 고르거나, 용량에서 스크린샷 한도와 화면 녹화 한도를 정하거나, 기록을 비울 수 있습니다.
- **최근 사용한 앱으로 보내기** — 설정 → 캡처 및 녹화 → 빠른 붙여넣기에서 켭니다. ＋로 실행 중인 앱을 추가하거나 ‘기타 앱…’에서 설치된 앱을 여러 개 선택하세요. 선택 후 −를 누르면 목록에서 제거됩니다. 도구 막대에는 실행 중인 대상 앱이 최근 사용 순서로 최대 3개 표시됩니다. 아이콘을 클릭하면 Seven이 스크린샷이나 녹화 파일을 복사하고 앱을 전환하여 붙여넣기를 시도합니다. 손쉬운 사용 권한이 없으면 ⌘V를 직접 누르세요. [더 알아보기](https://appseven.top/features/#quick-paste)
- **민감 정보 가리기** — 일반 스크린샷, 완료된 스크롤 캡처, 고정 이미지의 편집 화면에서 모자이크 옵션으로 실행합니다. 기기에서 일반적인 인증 정보, 이메일 주소, 전화번호를 인식하고 현재 픽셀화 또는 흐림을 적용합니다. 블록을 개별 조정하거나 삭제할 수 있으며, ⌘Z로 한꺼번에 취소할 수 있습니다.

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
      <img src="Docs/assets/demo-screenshot-history.gif" width="400" alt="임시 보관함 데모" /><br />
      <sub><b>임시 보관함</b> — 화면 가장자리에서 최근 캡처를 열어 복사, 드래그 내보내기, 다중 선택 및 OCR·번역 실행</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="빠른 붙여넣기 데모" /><br />
      <sub><b>빠른 붙여넣기</b> — 도구 막대의 최근 사용한 앱 아이콘을 클릭해 대상 앱으로 한 번에 복사 및 붙여넣기</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="화면 녹화 데모" /><br />
      <sub><b>화면 녹화</b> — 영역을 선택해 녹화하고 녹화 중 주석을 추가한 뒤, 다듬어서 MP4 / GIF로 복사하거나 저장</sub>
    </td>
  </tr>
</table>

### 온디바이스 OCR 및 개인화 설정

- **온디바이스 OCR 및 스마트 정리** — Apple Vision으로 오프라인 텍스트를 인식하며, 원본 이미지 위 직접 선택, 단락 자동 정리, 무음 클립보드 복사 및 Finder·드래그 앤 드롭·클립보드 이미지 가져오기를 지원합니다. OCR 설정에서 QR 코드 자동 인식, 결과 자동 복사, 원본 이미지의 텍스트 선택을 끌 수 있습니다. 스크린샷에 OCR 창을 포함할 수 있습니다. 단독 OCR을 시작하거나 로컬 이미지를 편집용으로 열 때는 고정된 OCR 창이 계속 표시됩니다. 인식 및 결과에서 무음 OCR 완료음을 설정하고 OCR → 서비스의 기기 내 OCR에서 인식 언어를 선택합니다.
- **AI 비전 OCR(선택 사항)** — 최초 인식과 무음 OCR은 항상 로컬 Apple Vision을 사용합니다. 설정에서 비전 모델을 추가할 수 있으며, 사용자가 원격 AI 서비스로 직접 전환하거나 다시 인식을 실행할 때만 현재 이미지가 선택한 엔드포인트로 전송됩니다.
- **테마 및 사용자 지정** — 전역 단축키, 번역·OCR 서비스 순서, 도구 막대와 6개 인터페이스 언어를 자유롭게 설정합니다. 라이트/다크별 내장 테마를 지정할 수 있으며, 설정 창은 macOS 기본 외관을 유지하며 Seven 설정 대화상자의 기본 버튼에도 테마 강조 색상이 적용됩니다. ‘기본’에서 네 가지 메뉴 막대 아이콘 중 하나를 선택하거나 숨길 수 있습니다. 번역, 캡처, 녹화 및 OCR 단축키 설정의 ‘메뉴 막대’ 열에서 단축키를 바꾸지 않고 각 명령을 표시하거나 숨길 수 있습니다. 번역 창을 포인터가 있는 디스플레이의 중앙에 열 수도 있습니다. 스크린샷과 녹화의 저장 위치 및 완료음을 따로 설정할 수 있습니다. 번역 설정의 ‘대상 언어 자동 선택’에서 감지 방식과 두 언어를 선택합니다.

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

`text`는 UTF-8로 퍼센트 인코딩하세요. 디코딩한 텍스트는 최대 20,000바이트까지 허용됩니다. 선택 항목인 `from`과 `to`에는 `en`, `zh-Hans`, `zh-Hant`, `ja` 등 지원되는 언어 코드나 `auto`를 지정할 수 있습니다. 생략한 쪽은 현재 언어를 사용합니다. 지정한 값은 현재 윈도우 세션에 적용되며 저장된 언어 설정은 그대로 유지됩니다.

- **PopClip** — 아래 4줄을 직접 선택하거나 [Seven.popcliptxt](Tools/Seven.popcliptxt)를 내려받은 뒤 PopClip에서 확장 설치를 선택합니다. 확장이 선택한 텍스트를 URL 인코딩해 Seven으로 보냅니다. [PopClip](https://www.popclip.app/dev/url-actions)

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — Raycast에서 Create Quicklink를 엽니다. 스크린샷 OCR에는 `seven://ocr`을, Raycast에서 번역할 텍스트를 입력하려면 `seven://translate?text={argument name="Text"}`를 사용합니다. [Raycast Quicklinks](https://manual.raycast.com/quicklinks)
- **단축어** — **URL 열기** 동작을 추가하고 위 표의 `seven://` URL을 입력해 호출할 수 있습니다.

터미널에서 다음 예를 실행합니다. `--variant <name>`으로 빌드한 체험판은 `seven-<name>://`를 사용합니다.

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

Seven은 업데이트를 자동으로 확인합니다. **설정 → 앱 정보**에서 수동으로 확인하거나 **자동으로 다운로드 및 설치**를 켤 수 있습니다. 서명 및 공증된 릴리스는 업데이트 피드([Apple Silicon](appcast-arm64.xml), [Intel](appcast-x86_64.xml), [구 유니버설](appcast.xml))에 게시됩니다.

Seven을 처음 열면 권한과 로그인 시 실행 여부를 설정하거나 바로 ‘계속’을 클릭할 수 있습니다. ‘빠른 시작’에서 번역, 스크린샷, 화면 녹화 및 텍스트 인식 단축키를 확인하세요. ‘완료’를 클릭한 후에는 메뉴 막대에서 Seven을 열 수 있습니다.

앱 간 선택 번역, 번역하여 바꾸기, 스마트 요소 선택에는 **손쉬운 사용** 권한이 필요합니다. 스크린샷, 스크롤 캡처, 화면 녹화, 스크린샷 번역 및 스크린샷 OCR에는 **화면 기록** 권한이 필요합니다. 손쉬운 사용 권한을 허용하면 영역 선택 시 컨트롤을 자동으로 감지합니다. 권한이 없어도 직접 영역을 지정하거나 창 전체를 선택할 수 있습니다.

## 개인정보 보호

- **충돌 및 진단 정보를 자동으로 보내지 않음** — Seven에는 충돌 보고 서비스가 내장되어 있지 않습니다. 문제가 생기면 **설정 → 앱 정보**에서 진단 정보 ZIP(버전 및 시스템 정보, 최근 동작 로그, 충돌 요약)을 내보내고, 개발자에게 보낼지는 직접 결정합니다. 내보낸 내용에는 원문, 번역, 클립보드·OCR 내용, 스크린샷, 창 제목, API 키 및 로컬 사용자 이름이 포함된 경로가 들어가지 않으며, 직접 추가한 서비스의 호스트는 `custom`으로 기록됩니다. Seven이 예기치 않게 종료되면 다음 실행 시 해당 시스템 충돌 보고서를 찾은 경우 한 번 내보내기를 안내합니다.
- **자격 증명은 Mac에만 보관** — API 키는 서비스 인스턴스별로 로컬 파일(`0700` 디렉터리 권한, `0600` 파일 권한)에 저장되며 내보내기 및 로그에서 제외됩니다.
- **온디바이스 OCR 및 선택적 외부 전송** — 최초 인식과 무음 OCR은 항상 Apple Vision이 로컬에서 처리하며, 사용자가 원격 AI 비전 OCR 서비스를 직접 선택하거나 다시 인식할 때만 현재 이미지가 선택한 엔드포인트로 전송됩니다. 온라인 번역 사용 시에만 선택한 서비스로 텍스트가 전송됩니다. 로컬 언어 감지가 불확실할 경우 선택한 온라인 감지기(기본값: Youdao)에 번역 입력 최대 500자가 전송될 수 있으며, 설정에서 온디바이스 감지만 사용하도록 바꿀 수 있습니다. 음성 합성은 기본적으로 Youdao를 사용하며 재생을 시작할 때만 오디오를 요청합니다.
- **기술 진단 로그** — 이 Mac의 동작 로그는 소요 시간·해상도 등 기술 지표만 기록하며 사용자 텍스트, 클립보드·OCR 내용, 이미지, 창 제목, 자격 증명은 기록하지 않습니다. 진단 정보를 내보낼 때만 Mac 밖으로 나갑니다.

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
