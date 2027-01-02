<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>One free, open-source native macOS menu bar app (~3.3 MB DMG) for screenshots, screen recording, on-device OCR, clipboard shelf, and AI translation.</strong>
</p>

<p align="center">
  <a href="https://appseven.top">Website</a> ·
  <a href="https://github.com/crismakes/Seven/releases/latest">Download Latest Release</a> ·
  <a href="https://github.com/crismakes/Seven/issues">Report Bug / Request Feature</a>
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
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

### One lightweight Swift app instead of 4–5 menu bar tools

| Everyday workflow | Common Mac tools | Seven (Free · MIT) |
| --- | --- | --- |
| Screenshots, scrolling capture &amp; MP4/GIF recording | CleanShot X / Shottr / Snipaste / Kap / Xnip | Built in — 60fps scrolling capture, non-destructive annotations, annotate while recording |
| Clipboard history &amp; screen-edge shelf | Paste / Maccy / PastePal / Yoink / Dropover | Built in — local-only clipboard history + Standard &amp; Clothesline edge shelf |
| Offline OCR | TextSniper / OwlOCR / TRex / NormCap | Built in — on-device Apple Vision OCR with multi-column layout |
| Cross-app &amp; in-place image translation | DeepL / PopClip / Mate Translate / Easydict / Pot | Built in — no API key needed (Apple, Google, Youdao & offline dictionary), plus BYOK OpenAI, Claude, Gemini, DeepSeek |
| Screen → AI Agent handoff | Manual blur, save, and switch windows | **Offline auto-redaction of credentials/emails + 1-click Quick Paste to Claude, Cursor, or Terminal** |

## Philosophy

Seven brings the everyday screen workflows that naturally connect—translation, screenshots, annotations, screen recording, pinning, clipboard, and OCR—into one **lightweight, clean, and restrained** native macOS app. The goal is not to make features more complex, but to make the most important ones **simpler and more effortless**.

As AI grows more capable, many heavy, complex features are no longer needed. Seven focuses on capturing and organizing what is on your screen so you can hand text, screenshots, or video smoothly to **other apps or your AI Agent**, then get out of your way.

## Features

### Translate and rewrite across apps

- **Selection, input, and screenshot translation** — Select text in any app and translate it with a shortcut or optional Mouse Selection. You can also open the input panel or capture text from images and subtitles, with automatic switching between your two preferred languages.
- **Translate in place** — Put the translation back into the image in place, compare it with the original, then copy, save, or keep editing.
- **Translate & Replace** — Draft in your own language in a chat or editor, then replace it with the translation in one step.
- **Multiple services, AI prompts, and history** — Apple Translation, Youdao, Google, and an offline English–Chinese dictionary are built in. Connect OpenAI, Claude, Gemini, DeepSeek, and other compatible APIs, with custom prompts, read-aloud, history, and favorites.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="400" alt="Selection translation demo" /><br />
      <sub><b>Selection translation</b> — highlight text in any app and translate instantly</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="400" alt="Screenshot translation demo" /><br />
      <sub><b>Screenshot translation</b> — capture text from images or subtitles on your Mac</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-image-translation.gif" width="400" alt="Translate in place demo" /><br />
      <sub><b>Translate in place</b> — overlay translations onto images, compare, and export</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-translate-replace.gif" width="400" alt="Translate and replace demo" /><br />
      <sub><b>Translate &amp; Replace</b> — draft in your native language and replace it in place</sub>
    </td>
  </tr>
</table>

### Capture, annotate, and pin

- **Regions, windows, and smart selection** — Freeze the screen, then drag an area, click a window, or let Seven detect controls automatically. You can also pick a color and copy its HEX value.
- **Non-destructive annotation** — Arrows, shapes, numbered steps, text, mosaic, and spotlight, exported at full resolution as PNG / JPG or through the macOS share sheet.
- **Scrolling capture** — Stitch and preview as you scroll, up to 60,000 pixels, then output directly or keep annotating in the editor.
- **Screen recording** — Record a selected area as MP4 or GIF, annotate or pause while recording, then trim in the preview and copy, save, or send it to another app in one click.
- **Floating pins** — Keep screenshots, clipboard images, or text on top of every window, with resizing, opacity, and re-annotation.
- **Send to recent apps** — The toolbar shows the apps you added. Click one to send your screenshot or recording to it and try to paste. [Learn more](https://appseven.top/features/#quick-paste)
- **Redact sensitive info** — Detect credentials, email addresses, and phone numbers on your Mac and mask them automatically, then adjust each block or press ⌘Z to undo the whole batch.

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
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="Quick Paste demo" /><br />
      <sub><b>Quick Paste</b> — click a recent app icon on the toolbar to copy and paste captures straight into it</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="Screen recording demo" /><br />
      <sub><b>Screen recording</b> — record a selected area, annotate while recording, then trim and copy or save as MP4 / GIF</sub>
    </td>
  </tr>
</table>

### Shelf and clipboard management

- **Clipboard history** — Turn it on to collect the text, links, images, and files you copy, alongside your screenshots and recordings.
- **Lists and search** — Keep items in your own lists, let smart lists sort them by condition, and find them again with search.
- **Always within reach** — Open the shelf from a screen edge or with a shortcut, click to copy, drag out to use, multi-select, or preview; screenshots also offer OCR and translation from the right-click menu.
- **Two styles** — Choose Standard Cards, or Clothesline, which pegs your items to a line.

<p align="center">
  <img src="Docs/assets/demo-screenshot-history.gif" width="800" alt="Shelf and clipboard management demo" /><br />
  <sub><b>Shelf</b> — open copied items and captures from the screen edge, drag out several at once, browse by list, or switch to the Clothesline style</sub>
</p>

### On-device OCR and customization

- **On-device OCR and smart layout** — Apple Vision recognizes text offline, no internet needed. Select text directly on the original image, get multi-column layouts sorted automatically, and send the result to translation in one click. Silent OCR copies straight to the clipboard, QR codes are recognized, and images can come from Finder, drag and drop, or the clipboard.
- **Optional AI vision OCR** — When on-device results fall short, connect a vision model to recognize again. The current image is sent to the chosen service only when you switch to an AI source or run recognition again.
- **Themes and other preferences** — Choose separate built-in themes for Light and Dark, and pick one of four menu bar icons or hide it. Set your own shortcuts, translation and OCR service order, screenshot toolbar buttons, and menu bar commands, in any of six interface languages.
- **Configuration import and export** — Back up or migrate settings, shortcuts, and translation and OCR service configurations as a JSON file, optionally including API keys.

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-ocr.gif" width="400" alt="On-device OCR demo" /><br />
      <sub><b>On-device OCR</b> — capture any region to extract, edit, reflow, or translate text</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-settings.gif" width="400" alt="Settings and customization demo" /><br />
      <sub><b>Settings &amp; themes</b> — configure shortcuts, services, toolbars, and appearance</sub>
    </td>
  </tr>
</table>

## URL scheme and integrations

| URL | Action |
| --- | --- |
| `seven://translate` | Input Translate (optionally pass `text`, `from`, `to`) |
| `seven://translate-selection` | Selection Translate |
| `seven://translate-screenshot` | Screenshot Translate |
| `seven://ocr` | Region OCR |
| `seven://screenshot` | Region Screenshot |
| `seven://long-screenshot` | Scrolling Screenshot |
| `seven://pin-clipboard` | Pin from Clipboard |
| `seven://settings` | Open Settings |

Percent-encode `text` as UTF-8. `from` and `to` are optional and accept language codes such as `en`, `zh-Hans`, `ja`, or `auto`; omit them to use your current settings.

- **PopClip** — Select the snippet below (or download [Seven.popcliptxt](Tools/Seven.popcliptxt)) and install the extension in PopClip.

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — Create a Quicklink with `seven://ocr` or `seven://translate?text={argument name="Text"}`.
- **Shortcuts** — Add an **Open URLs** action with any `seven://` URL above.

Example:

```sh
open 'seven://translate?text=Hello%20Seven&from=en&to=ja'
```

## Download

Seven runs on **macOS 14.0 (Sonoma) or later** on Apple Silicon and Intel.

**Install with Homebrew:**

```sh
brew install --cask crismakes/tap/seven
```

**Or download directly:**

1. Under **Assets**, download and open the `.dmg`, or download and unzip the `.zip`. [Latest GitHub Release](https://github.com/crismakes/Seven/releases/latest)
2. Drag **Seven** into **Applications**, then open it from there.

Seven checks for updates automatically, or you can check manually in **Settings → About**. Update feeds: [Apple Silicon](appcast-arm64.xml), [Intel](appcast-x86_64.xml), [legacy universal](appcast.xml).

Follow the first-launch guide to grant permissions: selection translation, Translate & Replace, and smart selection need **Accessibility**; screenshots, recording, and screenshot OCR need **Screen Recording**.

## Privacy

- **No automatic crash uploads** — Seven has no crash reporting. If something goes wrong, export a diagnostics package from **Settings → About**. It contains no source text, translations, screenshots, or API keys, and you decide whether to send it.
- **Credentials stay on your Mac** — API keys are stored in local files only you can read and never appear in exports or logs.
- **Clipboard collection is up to you** — It is off by default, and collected items are stored only on your Mac. Automatic collection skips password fields, and you can exclude apps.
- **On-device OCR & opt-in cloud requests** — Text recognition runs on your Mac by default. Content is sent only to the services you choose for online translation, read-aloud, or AI vision. When the language is hard to tell, up to 500 characters may go to the online detection service; you can switch to on-device detection in Settings.
- **Technical diagnostics** — The local log records only technical metrics such as timing and sizes, never your content, and leaves your Mac only when you export diagnostics.

## Build from source

<details>
<summary>Build, test, and package Seven</summary>

Use **Xcode 26 or later** to build and package Seven. The package declares Swift tools 5.9.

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

SwiftPM fetches the pinned dependencies on the first build. The packaging script uses the certificate name or SHA-1 fingerprint in `SEVEN_SIGN_IDENTITY` when set. Otherwise, it looks for Developer ID Application in the keychain search list, then falls back to the local signing identity. Use `--local-signing` to skip Developer ID auto-detection, `--arch arm64|x86_64` to target a single architecture, or `--universal` to package for both Apple Silicon and Intel. For an isolated development build, run `./build-app.sh release --variant dev`.

See [engineering guidelines](AGENTS.md) and the [maintainer release guide (Simplified Chinese)](Docs/Release.md).

</details>

## Acknowledgments

Seven is built with [Sparkle](https://sparkle-project.org/) for app updates, [swift-cmark](https://github.com/swiftlang/swift-cmark) for native Markdown rendering, and [ECDICT](https://github.com/skywind3000/ECDICT) for the optional offline English–Chinese dictionary.

Its workflow is also inspired by great macOS utilities such as Bob, Easydict, and Snipaste.

Community link: [LINUX DO](https://linux.do/).

## License & Feedback

Seven is open source under the [MIT License](LICENSE). Report bugs or request features on [GitHub Issues](https://github.com/crismakes/Seven/issues), share custom AI prompts and questions in [Discussions](https://github.com/crismakes/Seven/discussions), or see [SECURITY.md](SECURITY.md) for private security reporting.
