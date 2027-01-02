<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>スクリーンショット、画面収録、オンデバイス OCR、クリップボード一時保管棚、AI 翻訳をひとつにまとめた無料・オープンソースのネイティブ macOS メニューバーアプリ（DMG 約 3.3 MB）。</strong>
</p>

<p align="center">
  <a href="https://appseven.top">公式サイト</a> ·
  <a href="https://github.com/crismakes/Seven/releases/latest">最新リリースをダウンロード</a> ·
  <a href="https://github.com/crismakes/Seven/issues">不具合報告 / 機能リクエスト</a>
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
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <strong>日本語</strong> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

### 4〜5 個のメニューバーツールを、軽快な Swift アプリ 1 つに

| 日常のワークフロー | 一般的な Mac ツール | Seven（無料 · MIT） |
| --- | --- | --- |
| スクリーンショット・スクロールキャプチャ・MP4/GIF 収録 | CleanShot X / Shottr / Snipaste / Kap / Xnip | 内蔵 —— 60fps スクロールキャプチャ、非破壊注釈、収録中の注釈に対応 |
| クリップボード履歴と画面端の一時保管棚 | Paste / Maccy / PastePal / Yoink / Dropover | 内蔵 —— ローカル完結のクリップボード履歴 + 標準カード＆物干しロープ式の一時保管棚 |
| オフライン OCR | TextSniper / OwlOCR / TRex / NormCap | 内蔵 —— Apple Vision によるオンデバイス OCR（段組み自動整形・QR コード認識対応） |
| アプリ横断翻訳・画像内翻訳 | DeepL / PopClip / Mate Translate / Easydict / Pot | 内蔵 — API キー不要ですぐ使える（Apple / Google / Youdao・オフライン辞書）、OpenAI / Claude / Gemini / DeepSeek 等の BYOK にも対応 |
| 画面 → AI Agent への受け渡し | 手動ぼかし・保存・ウィンドウ切替 | **認証情報・メールアドレスのオフライン自動マスク + Claude・Cursor・ターミナルへのワンクリック クイック貼り付け** |

## 設計思想

Seven は、翻訳、スクリーンショット、注釈、画面収録、ピン留め、クリップボード、OCR といった日常で自然につながる画面ワークフローを、**軽量・簡潔・節度ある**ネイティブ macOS ツールひとつにまとめたアプリです。機能を複雑にしていくのではなく、最も大切なことを**よりシンプルで心地よく**することを目指しています。

AI がますます強力になる時代、重く複雑な機能の多くはもはや必要ありません。Seven は画面上の情報の取得と整理に集中し、テキストやスクリーンショット、動画を**ほかのアプリや自分の AI Agent** へ手軽に手渡して、使い終わったら静かに身を引きます。

## 主な機能

### アプリを横断した翻訳・リライト

- **選択範囲・入力・スクリーンショット翻訳** —— どのアプリでもテキストを選択し、ショートカットかオプションのマウス選択で翻訳。入力パネルを開いたり、画像や字幕を範囲選択して翻訳したりもでき、第 1・第 2 言語を自動で切り替えます。
- **画像内翻訳** —— 訳文を画像内の元の位置に重ねて表示し、原画像と見比べながらコピー、保存、編集を続けられます。
- **翻訳して置換** —— チャット欄やエディタで母語の下書きを選択し、ショートカット一つで訳文に置き換えます。
- **マルチサービス・AI プロンプト・履歴** —— Apple 翻訳、Youdao、Google とオフライン英中辞書を内蔵。OpenAI、Claude、Gemini、DeepSeek などの互換 API に接続でき、カスタムプロンプト、読み上げ、履歴とお気に入りに対応します。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="400" alt="選択範囲翻訳のデモ" /><br />
      <sub><b>選択範囲を翻訳</b> —— どのアプリでもテキストを選ぶだけで即座に翻訳</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="400" alt="スクリーンショット翻訳のデモ" /><br />
      <sub><b>スクリーンショットを翻訳</b> —— 画像や字幕の文字を囲み、端末内で文字を認識して選択したサービスで翻訳</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-image-translation.gif" width="400" alt="画像内翻訳のデモ" /><br />
      <sub><b>画像内翻訳</b> —— 画像内の文字をその場で翻訳して重ね合わせ、切り替えや書き出しに対応</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-translate-replace.gif" width="400" alt="翻訳して置換のデモ" /><br />
      <sub><b>翻訳して置換</b> —— チャットや入力欄に母語で下書きし、その場で訳文に置き換え</sub>
    </td>
  </tr>
</table>

### キャプチャ・注釈・ピン留め

- **範囲・ウィンドウ・スマート選択** —— 画面を固定して範囲をドラッグ、ウィンドウをクリック、またはコントロールを自動検出。色を取得して HEX をコピーすることもできます。
- **非破壊注釈** —— 矢印、図形、番号、テキスト、モザイク、スポットライトを追加し、元の解像度で PNG / JPG に書き出すか macOS の共有へ送れます。
- **スクロールキャプチャ** —— スクロールしながらつなぎ合わせてプレビュー。最大 60,000 ピクセルで、そのまま出力するかエディタで注釈を続けられます。
- **画面収録** —— 範囲を選んで MP4 または GIF で収録。収録中に注釈や一時停止ができ、終了後はプレビューでトリミングして、ワンクリックでコピー、保存、他のアプリへ送信できます。
- **フローティングピン** —— スクリーンショット、クリップボードの画像やテキストを最前面に固定し、拡大縮小、透明度の調整、再注釈ができます。
- **最近使ったアプリに送信** —— ツールバーに追加したアプリが表示され、クリックするとスクリーンショットや収録をそのアプリに送って貼り付けを試みます。[詳しく見る](https://appseven.top/features/#quick-paste)
- **機密情報を隠す** —— 認証情報、メールアドレス、電話番号を Mac 上で検出して自動でモザイクをかけ、ブロックごとに調整したり一括で取り消したりできます。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-annotate.gif" width="400" alt="スクリーンショット注釈のデモ" /><br />
      <sub><b>キャプチャ＆注釈</b> —— 非破壊ツールで自由に注釈を入れてそのまま書き出し</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-scrolling-capture.gif" width="400" alt="スクロールキャプチャのデモ" /><br />
      <sub><b>スクロールキャプチャ</b> —— 滑らかな 60fps 結合とリアルタイムプレビューで長いページを撮影</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="クイック貼り付けのデモ" /><br />
      <sub><b>クイック貼り付け</b> —— ツールバーの最近使ったアプリアイコンをクリックし、ワンクリックで対象アプリへコピー＆貼り付け</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="画面収録のデモ" /><br />
      <sub><b>画面収録</b> —— 範囲を選んで収録し、収録中に注釈を加え、トリミングして MP4 / GIF でコピーまたは保存</sub>
    </td>
  </tr>
</table>

### 一時保管棚とクリップボード管理

- **クリップボード履歴** —— オンにすると、コピーしたテキスト・リンク・画像・ファイルを自動で収集し、スクリーンショットや収録と一緒に保管します。
- **リストと検索** —— 自分のリストに整理したり、スマートリストで条件別に自動分類したりでき、検索ですぐに見つかります。
- **すぐに取り出せる** —— 画面の端やショートカットで呼び出し、クリックでコピー、ドラッグで書き出し。複数選択やプレビューもでき、スクリーンショットは右クリックで OCR・翻訳もできます。
- **2 つのスタイル** —— 標準カードと、項目をロープに吊るす物干しロープから選べます。

<p align="center">
  <img src="Docs/assets/demo-screenshot-history.gif" width="800" alt="一時保管棚とクリップボード管理のデモ" /><br />
  <sub><b>一時保管棚</b> —— コピーした内容やスクリーンショットを画面の端から呼び出し、まとめてドラッグ、リスト別に表示、物干しロープへの切り替えも可能</sub>
</p>

### オンデバイス OCR とカスタマイズ

- **オンデバイス OCR とスマート整形** —— Apple Vision によるオフライン認識で、ネット接続は不要です。元画像の上で直接テキストを選択でき、段組みを自動で整形し、結果はワンクリックで翻訳へ。サイレント OCR での直接コピー、QR コード認識、Finder・ドラッグ＆ドロップ・クリップボードからの画像読み込みにも対応します。
- **AI ビジョン OCR（オプション）** —— オンデバイスの結果が不十分なときは、ビジョンモデルに接続して再認識できます。画像を選んだサービスに送るのは、AI の認識元に切り替えたときか再認識したときだけです。
- **テーマとその他の設定** —— ライトとダークでそれぞれ内蔵テーマを選べ、メニューバーアイコンは 4 種類から選ぶか非表示にできます。ショートカット、翻訳と OCR のサービス順、スクリーンショットのツールバーボタン、メニューバーに表示するコマンドを自由に設定でき、インターフェイスは 6 言語に対応します。
- **設定のインポートとエクスポート** —— 設定、ショートカット、翻訳と OCR のサービス構成を JSON ファイルでバックアップまたは移行でき、API Key を含めることも選べます。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-ocr.gif" width="400" alt="オンデバイスOCRのデモ" /><br />
      <sub><b>オンデバイス OCR</b> —— 任意の範囲からテキストを抽出し、元画像と見比べながら編集・整形・翻訳</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-settings.gif" width="400" alt="設定とカスタマイズのデモ" /><br />
      <sub><b>設定とテーマ</b> —— ショートカット、翻訳・OCR サービス、ツールバー、外観を自在にカスタマイズ</sub>
    </td>
  </tr>
</table>

## URL スキームと外部連携

| URL | 操作 |
| --- | --- |
| `seven://translate` | 入力翻訳（`text`、`from`、`to` を任意で指定可能） |
| `seven://translate-selection` | 選択テキスト翻訳 |
| `seven://translate-screenshot` | スクリーンショット翻訳 |
| `seven://ocr` | 範囲指定 OCR |
| `seven://screenshot` | 範囲スクリーンショット |
| `seven://long-screenshot` | スクロールスクリーンショット |
| `seven://pin-clipboard` | クリップボードからピン留め |
| `seven://settings` | 設定を開く |

`text` は UTF-8 でパーセントエンコードしてください。`from` と `to` は省略可能で、`en`、`zh-Hans`、`ja` などの言語コードか `auto` を指定します。省略すると現在の設定が使われます。

- **PopClip** — 下の 4 行を選択する（または [Seven.popcliptxt](Tools/Seven.popcliptxt) をダウンロードする）と、PopClip から拡張機能をインストールできます。

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — Quicklink を作成し、`seven://ocr` または `seven://translate?text={argument name="Text"}` を指定します。
- **ショートカット** — 「URL を開く」アクションを追加し、上の `seven://` URL を指定して呼び出せます。

例：

```sh
open 'seven://translate?text=Hello%20Seven&from=en&to=ja'
```

## ダウンロード

**macOS 14.0（Sonoma）以降**の Apple シリコンおよび Intel Mac に対応しています。

**Homebrew でインストール：**

```sh
brew install --cask crismakes/tap/seven
```

**または直接ダウンロード：**

1. **Assets** から `.dmg` をダウンロードして開くか、`.zip` をダウンロードして展開します。[GitHub 最新リリース](https://github.com/crismakes/Seven/releases/latest)
2. **Seven** を **Applications（アプリケーション）** フォルダへドラッグし、そこから起動します。

Seven はアップデートを自動確認し、「設定 → 概要」から手動でも確認できます。アップデートフィード：[Apple シリコン](appcast-arm64.xml)、[Intel](appcast-x86_64.xml)、[旧ユニバーサル版](appcast.xml)。

初回起動時のガイドに従って権限を許可してください。選択翻訳、「翻訳して置換」、スマート選択には**アクセシビリティ**、スクリーンショット、画面収録、スクリーンショット OCR には**画面収録**の権限が必要です。

## プライバシー

- **クラッシュ情報や診断情報は自動送信しません** —— Seven にはクラッシュレポート機能がありません。問題が起きたときは「設定 → 概要」から診断パッケージを書き出せます。原文、訳文、スクリーンショット、API キーなどは含まれず、送るかどうかはあなたが決めます。
- **認証情報はローカル保存** —— API キーは本人だけが読めるローカルファイルに保存され、書き出しやログには含まれません。
- **クリップボードの収集は自分でオンに** —— 初期設定ではオフで、収集した内容はこの Mac にのみ保存されます。自動収集ではパスワード欄でのコピーを除外し、収集しないアプリも指定できます。
- **オンデバイス OCR と明示的な外部送信** —— 文字認識は標準で Mac 上で行います。オンライン翻訳、読み上げ、選択した AI ビジョンサービスを使うときだけ、その内容が選んだサービスに送られます。言語の判定が難しい場合は最大 500 文字がオンライン判定サービスに送られることがあり、設定でオンデバイス判定のみに変更できます。
- **技術診断ログ** —— ローカルのログには処理時間やサイズなどの技術指標のみを記録し、あなたの内容は含みません。診断パッケージを書き出したときだけ Mac の外に出ます。

## ソースからビルド

<details>
<summary>Seven のビルド・テスト・パッケージング</summary>

ソースからのビルドとパッケージングには **Xcode 26 以降**を使用してください。パッケージの Swift ツールバージョン宣言は 5.9 です。

```sh
git clone https://github.com/crismakes/Seven.git
cd Seven

swift build
swift test

# Developer ID Application 署名証明書がない場合は初回のみ実行
./setup-local-signing.sh

./build-app.sh release
open Seven.app
```

初回ビルド時に SwiftPM が固定された依存関係を取得します。パッケージスクリプトは `SEVEN_SIGN_IDENTITY` で指定された証明書名または SHA-1 フィンガープリントを優先し、未指定時はキーチェーンの Developer ID Application、次にローカル開発署名を使用します。`--local-signing` で Developer ID の自動検出をスキップでき、`--arch arm64|x86_64` で単一アーキテクチャ指定、`--universal` で Apple シリコン／Intel 両対応ビルドを作成できます。分離された開発試用ビルドには `./build-app.sh release --variant dev` を使用してください。

詳しくは[開発ガイドライン（簡体字中国語）](AGENTS.md)および[メンテナー向けリリースガイド（簡体字中国語）](Docs/Release.md)を参照してください。

</details>

## 謝辞

Seven はアプリアップデートに [Sparkle](https://sparkle-project.org/)、ネイティブ Markdown レンダリングに [swift-cmark](https://github.com/swiftlang/swift-cmark)、オプションのオフライン英中辞書データに [ECDICT](https://github.com/skywind3000/ECDICT) を使用しています。

また、Bob、Easydict、Snipaste といった優れた macOS ユーティリティからも多くの着想を得ています。

コミュニティリンク：[LINUX DO](https://linux.do/)

## ライセンスとフィードバック

Seven は [MIT ライセンス](LICENSE)のもとで公開されています。バグ報告や機能提案は [GitHub Issues](https://github.com/crismakes/Seven/issues)、カスタム AI プロンプトの共有や質問は [Discussions](https://github.com/crismakes/Seven/discussions) へどうぞ。セキュリティに関する非公開の報告手順は [SECURITY.md](SECURITY.md) をご覧ください。
