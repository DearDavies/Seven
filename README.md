<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>A native macOS menu bar app for AI translation, screenshot annotation, and on-device text recognition.</strong>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<h3 align="center"><a href="https://github.com/crismakes/Seven/releases/latest">Download Latest Release</a></h3>

<p align="center">Signed &amp; Notarized by Apple · Auto-updates built in</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/ui-overview-dark.png" />
    <img src="Docs/assets/ui-overview.png" width="840" alt="Seven at a glance: multi-service translation, history and favorites, OCR with the original image, screenshot annotation, scrolling capture, and translation service settings." />
  </picture>
</p>

## Why Seven

Read a foreign-language document, reply in another language, or mark up a screenshot from the same menu bar app. Seven is open source under MIT and notarized by Apple.

## Features

### Translate and rewrite across apps

- **Selection and input translation** — Select text in another app and press the shortcut to translate it, or use the input shortcut to open the panel. Choose a target language directly or let Seven pick between your two preferred languages.
- **Screenshot translation** — Press the shortcut and draw a box around text you can't highlight, such as text in an image or subtitles. Seven recognizes the text on your Mac and passes it to the translation panel.
- **Translate in place** — Select a region with the same on-screen guidance as screenshot translation, or start from the screenshot toolbar. Image text is recognized on your Mac, with a sweep that moves down the selection, pausing briefly before each pass, while translating. The translation service initially follows the first entry in its own list. Switch between the original and translated images, then copy, save, pin with the configured double-click action, or open the image in the editor.
- **Translate & Replace** — Select text in an editable field and press the shortcut. Seven verifies the original field and selection before writing the translation back. For example, draft a WeChat or Telegram reply in Chinese, then turn it into English in the message field.
- **Translation services and read-aloud** — Use Apple Translation, Youdao, Google, or a downloadable offline English–Chinese dictionary. Bring an API key for streaming services such as OpenAI, Claude, Gemini, and DeepSeek, or use a compatible endpoint. Copy or listen to the input and results.
  If Google Translate reports an access restriction after retrying, switch to a different network or proxy server and try again.
- **Custom AI prompts** — Summarize, rewrite, or pull out key points in the translation panel, with readable Markdown results and one-click code copying.
- **History and favorites** — Search original text and translations across services, keep favorites in a separate collection, and export either collection as JSON or Markdown.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="380" alt="Selection translation demo" /><br />
      <sub><b>Selection translation</b> — highlight text in any app and translate instantly</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="380" alt="Screenshot translation demo" /><br />
      <sub><b>Screenshot translation</b> — capture unselectable text from images or charts</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="Docs/assets/demo-translate-replace.gif" width="680" alt="Translate and replace demo" /><br />
  <sub><b>Translate &amp; Replace</b> — draft in your native language and replace it in place inside chat or input fields</sub>
</p>

### Capture, annotate, and pin

- **Regions, windows, and smart selection** — Freeze the screen to select an area or window, combine multiple windows, restore the last region, or copy a HEX color. Enable smart selection to pick controls inside windows.
- **Non-destructive annotation** — Add arrows, shapes, numbered callouts, text, pixelation, or a spotlight. Undo or redo edits, export PNG or JPG at the original resolution, or use the macOS Share menu. For example, point an arrow at the button you want a teammate to change.
- **Scrolling capture** — Scroll up or down to stitch a long screenshot with a live preview. Annotate, copy, save, share, pin, or extract text from the result.
- **Floating pins** — Keep a screenshot, clipboard image, or text above other windows. Adjust zoom and opacity or annotate the pin in place. Pin a reference image to keep it visible while you work on a design.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-annotate.gif" width="400" alt="Screenshot annotation demo" /><br />
      <sub><b>Capture &amp; annotate</b> — mark up regions with non-destructive tools and export cleanly</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-scrolling-capture.gif" width="400" alt="Scrolling capture demo" /><br />
      <sub><b>Scrolling capture</b> — smooth 60fps stitching with live preview across long pages</sub>
    </td>
  </tr>
</table>

### Extract text on your Mac

- **On-device OCR and smart layout** — Apple Vision recognizes text on your Mac. Select text directly on the image and use the adjacent pane to edit, reflow paragraphs, translate, or export it as TXT. You can check a quote against a scanned page before copying it into your notes.
- **Silent OCR and image import** — Copy recognition results straight to the clipboard, or send an image to OCR from Finder's Open With menu, drag and drop, or the clipboard. You can also open local images for annotation.

<p align="center">
  <img src="Docs/assets/demo-ocr.gif" width="680" alt="On-device OCR demo" /><br />
  <sub><b>On-device OCR</b> — capture any region to extract, edit, reflow, or translate text</sub>
</p>

### Make it yours

- Set common languages, translation service order, global shortcuts, and screenshot toolbar actions. The translation panel can follow the pointer, remember its position, or stay pinned.
- Pick System, Light, or Dark color mode from thumbnails that preview the result, and choose a built-in theme separately for light and dark. Themes fully style the translation panel, pins, OCR results, and screenshot tools; Settings keeps the macOS appearance and takes only the theme's accent color.
- Supports Reduce Motion and six interface languages (English, Simplified Chinese, Traditional Chinese, Japanese, Korean, and Spanish).

<p align="center">
  <img src="Docs/assets/demo-settings.gif" width="680" alt="Settings and customization demo" /><br />
  <sub><b>Settings &amp; themes</b> — configure shortcuts, services, toolbars, and appearance</sub>
</p>

## Download

Seven runs on **macOS 14.0 (Sonoma) or later** on Apple Silicon and Intel.

**Install with Homebrew:**

```sh
brew install --cask crismakes/tap/seven
```

**Or download directly:**

1. Under **Assets**, download and open the `.dmg`, or download and unzip the `.zip`. [Latest GitHub Release](https://github.com/crismakes/Seven/releases/latest)
2. Drag **Seven** into **Applications**, then open it from there.

Seven checks for updates automatically. In **Settings → About**, you can check manually or turn on **Automatically Download and Install**. Signed, notarized releases are listed in the [update feed](appcast.xml).

Grant **Accessibility** for cross-app selection, Translate & Replace, and optional smart element selection. Grant **Screen Recording** for screenshots, scroll capture, screenshot translation, and screen OCR.

<details>
<summary>Default keyboard shortcuts</summary>

| Action | Default shortcut |
|---|---|
| Selection Translate | `⌥D` |
| Input Translate | `⌥A` |
| Screenshot Translate | `⌥S` |
| Translate & Replace | `⌃⌥T` |
| Region Screenshot | `⌃⌥S` |
| Region OCR | `⌃⌥O` |
| Other capture, image, OCR, and pin actions | Unassigned by default |

</details>

## Privacy

- **Zero telemetry** — Seven collects no usage analytics.
- **Credentials stay on your Mac** — API keys are stored per service instance in a local file with `0700` directory and `0600` file permissions. Keys are excluded from exports and logs.
- **On-device OCR** — Apple Vision recognizes text locally. Online translation sends text to the chosen provider. If local language detection is uncertain, the selected online detector (Youdao by default) can receive up to 500 characters of translation input. You can choose on-device detection in Settings. Speech synthesis defaults to Youdao and requests audio only when you start playback.
- **Technical diagnostics** — The diagnostics pane is hidden in official releases. Development logs record technical events and metrics such as timings and dimensions. They exclude user text, clipboard and OCR content, images, window titles, and credentials.

## Build from source

<details>
<summary>Build, test, and package Seven</summary>

Use **Xcode 26 or later** to build and package Seven. The package declares Swift tools 5.9, and the pinned Markdown dependency requires **Swift 6.2 or later**, which Xcode 26 includes.

```sh
git clone https://github.com/crismakes/Seven.git
cd Seven

swift build
swift test

# Run once if you don't have a Developer ID Application signing identity
./setup-local-signing.sh

./build-app.sh release
open Seven.app
```

SwiftPM fetches the pinned dependencies on the first build. The packaging script uses the certificate name or SHA-1 fingerprint in `SEVEN_SIGN_IDENTITY` when set. Otherwise, it looks for Developer ID Application in the keychain search list, then falls back to the local signing identity. Use `--local-signing` to skip Developer ID auto-detection or `--universal` to package for both Apple Silicon and Intel. For an isolated development build, run `./build-app.sh release --variant dev`.

See [engineering guidelines](AGENTS.md) and the [maintainer release guide (Simplified Chinese)](Docs/Release.md).

</details>

## Acknowledgments

Seven is built with [Sparkle](https://sparkle-project.org/) for app updates, [swift-markdown](https://github.com/swiftlang/swift-markdown) for native Markdown rendering, and [ECDICT](https://github.com/skywind3000/ECDICT) for the optional offline English–Chinese dictionary.

Its workflow is also inspired by great macOS utilities such as Bob, Easydict, and Snipaste.

Community link: [LINUX DO](https://linux.do/).

## License & Feedback

Seven is open source under the [MIT License](LICENSE). Report bugs or request features on [GitHub Issues](https://github.com/crismakes/Seven/issues), share custom AI prompts and questions in [Discussions](https://github.com/crismakes/Seven/discussions), or see [SECURITY.md](SECURITY.md) for private security reporting.
