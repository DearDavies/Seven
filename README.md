<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>A native macOS menu bar utility for AI translation, screenshot annotation, and on-device OCR.</strong>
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

<p align="center">Signed &amp; Notarized by Apple · Auto-updates built in · Open source (MIT)</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

## Philosophy

Seven brings the everyday screen workflows that naturally connect—translation, screenshots, annotations, screen recording, pinning, and OCR—into one **lightweight, clean, and restrained** native macOS app. The goal is not to make features more complex, but to make the most important ones **simpler and more effortless**.

As AI grows more capable, many heavy, complex features are no longer needed. Seven focuses on capturing and organizing what is on your screen so you can hand text, screenshots, or video smoothly to **other apps or your AI Agent**, then get out of your way.

## Features

### Translate and rewrite across apps

- **Selection, input, and screenshot translation** — Highlight text in any app using a shortcut or optional Mouse Selection (shows a translate icon on selection with click or hover trigger, clipboard compatibility mode, and disabled apps), open the input panel, or capture text from images and subtitles, with automatic switching between your two preferred languages. Clipboard compatibility for mouse selection is off by default. When enabled, Seven may copy selected text if it cannot read it directly. This can change the clipboard and clipboard managers may record the text. In Mouse Selection → Disabled Apps, use ＋ to add an app. Select it and click − to show the translation icon in that app again.
- **Translate in place** — Select a region directly or start from the screenshot toolbar to overlay translations back onto the image; switch between original and translated views, then copy, save, or keep editing.
- **Translate & Replace** — Select text in a chat or editor field and replace it in place, so you can draft in your native language and send in another.
- **Multiple services, AI prompts, and history** — Built-in Apple Translation, Youdao, Google, and a downloadable offline English–Chinese dictionary, plus OpenAI, Claude, Gemini, DeepSeek, or compatible endpoints with custom prompts, Markdown rendering, read-aloud, and JSON/Markdown export. In Translation Settings → History and Favorites, turn on Save History to choose a retention limit. Turning it off keeps existing history and favorites available. Assign a shortcut to Open History in Translation Settings or choose History from the menu bar.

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

- **Regions, windows, and smart selection** — Freeze the screen to select an area, window, or UI control, combine multiple windows, restore the last region, or copy HEX colors. In Actions and Display, choose what happens when you double-click an unannotated part of the selection. You can also adjust the completion sound, crosshairs, magnifier and shadow settings. In Screenshot Toolbar, use Show to the right of each shortcut to control button visibility. Shortcut hints appear during selection and hide when the pointer approaches or the selection overlaps them.
- **Non-destructive annotation** — Add arrows, shapes, numbered callouts, text, pixelation, or a spotlight with undo/redo, full-resolution PNG/JPG export in the display's own colors, and macOS Share with Copy for a single full-resolution PNG. The long screenshot editor lets you scroll through the image. Annotations are clipped to the selection in the editor and in exports.
- **Scrolling capture** — Scroll up or down to stitch a long screenshot with a live preview and pixel dimensions, up to 60,000 pixels tall. The preview aligns with the top of the selection when it fits on the right and can grow to match a tall selection. Copy, Save, or an app icon outputs the image directly without the editor, or open the editor to annotate, pin, or extract text.
- **Screen recording** — Start from the screenshot toolbar, or choose Record Area from the menu bar or with a global shortcut. In Screen Recording Settings → Save and Export, choose the save location, MP4 quality and frame rate, and GIF quality. Regions smaller than 100 × 100 pt expand automatically. Adjust the region, choose MP4 (15/24/30/60 fps) or sparse GIF, and optionally mix system audio with a chosen microphone, pause/resume, draw auto-fading live annotations, or show click ripples and a password-safe shortcut HUD. With click ripples and pointer capture enabled, the recorded pointer shrinks on press and gently springs back on release. Click the checkmark or press the recording shortcut again to stop and copy, or save directly. When the recording completion sound is enabled, a distinct macOS system sound confirms a successful copy or save. MP4 has no time limit. GIF frame rate follows the quality setting. GIF recordings show a countdown for the last 10 seconds, then stop and open in the editor at 60 seconds. Click the scissors to preview and trim. The top right shows the output dimensions in pixels for the selected quality. File size appears to the right of the selected duration above the trim bar. Playback and trimming share one control bar. The duration rounds to the nearest second or shows “< 1 s” for shorter clips. Trimming retains full precision. Playback speeds from 0.5× to 2× apply only to the preview. Choose quality in Settings before recording. The preview shows the recorded format and quality as read-only text. After 400 ms, a processing indicator appears. You can still play, trim or close the preview. When ready, share via macOS (AirDrop), save, copy, or send straight to recent apps.
- **Floating pins** — Keep a screenshot, clipboard image, or text above other windows with zoom, opacity controls, and in-place re-annotation. Drag any edge or corner to resize the pin proportionally. Pinning from the screenshot editor is silent. In Pins → Actions and Display, adjust wheel controls, text selection and copying, and shadows.
- **Shelf** — Seven keeps finished regular and scrolling screenshots on this Mac after you copy, save, or pin them, and screen recordings (MP4 or GIF) after you copy, quick-paste, or save them. Open the Shelf from the menu bar or the top, left, or right screen edge. Cards show when each screenshot was taken and its pixel size. Click a card to copy it and close the panel, drag it out as a PNG, click a card's corner circle or ⌘-click to select several and drag or delete them together, or right-click to run OCR, translate the image, or show it in Finder. Recording cards show the format and length; clicking one copies the file. In Settings → Shelf, you can turn the Shelf off, choose which screen edge opens it, choose how many screenshots to keep and how much space recordings may use, or clear the Shelf.
- **Send to recent apps** — Enable Quick Paste in Settings → Capture & Recording. Use ＋ to add a running app or choose Other Apps… to select multiple installed apps. Select a destination and press − to remove it. The toolbar shows up to three running destinations in order of recent use. Click an icon to copy your screenshot or recording, switch apps and try to paste. Without Accessibility permission, press ⌘V manually. [Learn more](https://appseven.top/features/#quick-paste)
- **Redact sensitive info** — In the mosaic tool options for regular or finished scrolling screenshots and pin edits, run on-device detection to cover common credentials, email addresses, and phone numbers using the current pixelation or blur. Adjust or remove individual blocks, or undo the whole batch with ⌘Z.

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
      <img src="Docs/assets/demo-screenshot-history.gif" width="400" alt="Shelf demo" /><br />
      <sub><b>Shelf</b> — slide open recent captures from the screen edge to copy, drag out, multi-select, or run OCR / translate</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="Quick Paste demo" /><br />
      <sub><b>Quick Paste</b> — click a recent app icon on the toolbar to copy and paste captures straight into it</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="Screen recording demo" /><br />
      <sub><b>Screen recording</b> — record a selected area, annotate while recording, then trim and copy or save as MP4 / GIF</sub>
    </td>
  </tr>
</table>

### On-device OCR and customization

- **On-device OCR and smart layout** — Apple Vision recognizes text offline, with direct selection on the original image, smart paragraph reflow, silent copy to clipboard, and image import via Finder, drag and drop, or clipboard. In OCR settings, you can turn off automatic QR detection, automatic copying of results, or text selection on the original image. Screenshots can include the OCR window. Starting standalone OCR or opening a local image for editing keeps a pinned OCR window visible. Set the silent OCR sound in Recognition and Results. Choose the recognition language under OCR → Service → On-Device OCR.
- **Optional AI vision OCR** — Initial recognition and silent OCR always use on-device Apple Vision; you can also add vision-capable models in Settings and switch to them on demand, sending the current image to the chosen endpoint only when you explicitly select or rerun that service.
- **Themes and preferences** — Configure global shortcuts, translation and OCR service order, screenshot toolbars, and six interface languages; pick separate built-in themes for light and dark while Settings keeps the native macOS look with your theme's accent color, including primary buttons in custom settings dialogs; center the translation window on the pointer’s display. Choose one of four menu bar icons or hide the icon in Basics. Use the Menu Bar column in the shortcut settings for translation, screenshots, recording and OCR to show or hide commands without changing their shortcuts. Screenshots and recordings have separate save locations and completion sounds. Choose the detection method and both languages under Automatic Target Language in Translation Settings.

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

Percent-encode `text` as UTF-8. Seven accepts up to 20,000 decoded bytes. Optional `from` and `to` values accept supported language codes such as `en`, `zh-Hans`, `zh-Hant`, `ja`, or `auto`. Omit either to use the current language for that side. The values apply to the current window session and leave saved language preferences intact.

- **PopClip** — Select the snippet below (or download [Seven.popcliptxt](Tools/Seven.popcliptxt)) and choose Install Extension in PopClip. It URL-encodes the selected text and sends it to Seven. [PopClip](https://www.popclip.app/dev/url-actions)

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — Open Create Quicklink. Use `seven://ocr` to start screenshot OCR or `seven://translate?text={argument name="Text"}` to enter text in Raycast. [Raycast Quicklinks](https://manual.raycast.com/quicklinks)
- **Shortcuts** — Add an **Open URLs** action with any `seven://` URL above.

Run the example in Terminal. A build made with `--variant <name>` uses `seven-<name>://`.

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

Seven checks for updates automatically. In **Settings → About**, you can check manually or turn on **Automatically Download and Install**. Signed, notarized releases are listed in the update feeds ([Apple Silicon](appcast-arm64.xml), [Intel](appcast-x86_64.xml), [legacy universal](appcast.xml)).

The first time you open Seven, you can set permissions and choose whether to launch at login, or click Continue right away. Quick Start shows shortcuts for translation, screenshots, recording, and OCR. Click Done to close the guide and access Seven from the menu bar.

Grant **Accessibility** for cross-app selection, Translate & Replace, and smart element selection. Grant **Screen Recording** for screenshots, scroll capture, recording, screenshot translation, and screenshot OCR. With Accessibility access, Seven automatically detects controls during area selection. Without it you can still drag to select an area or choose a whole window.

## Privacy

- **No automatic crash uploads** — Seven includes no crash-reporting service. When something goes wrong, export a diagnostics ZIP from **Settings → About** (version and system details, the recent activity log and crash summaries) and decide yourself whether to send it. Exports exclude text, translations, clipboard and OCR content, screenshots, window titles, API keys, and paths containing your user name; hosts of services you added yourself appear as `custom`. After Seven quits unexpectedly, the next launch offers the export once if it finds the matching system crash report.
- **Credentials stay on your Mac** — API keys are stored per service instance in a local file with `0700` directory and `0600` file permissions. Keys are excluded from exports and logs.
- **On-device OCR & opt-in cloud requests** — Initial recognition and silent OCR always run locally with Apple Vision; the current image is sent to a remote endpoint only when you explicitly switch to an AI vision OCR service or rerun it. Online translation sends text to the chosen provider. If local language detection is uncertain, the selected online detector (Youdao by default) can receive up to 500 characters of translation input. You can choose on-device detection in Settings. Speech synthesis defaults to Youdao and requests audio only when you start playback.
- **Technical diagnostics** — The local activity log records only technical events and metrics such as timings and dimensions. It excludes user text, clipboard and OCR content, images, window titles, and credentials, and leaves your Mac only when you export diagnostics.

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
