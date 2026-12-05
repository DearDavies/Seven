<p align="center">
  <img src="Resources/Seven.png" width="96" height="96" alt="Seven" />
</p>

<h1 align="center">Seven</h1>

<p align="center">
  <strong>AI翻訳・スクリーンショット注釈・オンデバイスOCRをひとつにまとめた、ネイティブ macOS メニューバーアプリ。</strong>
</p>

<p align="center">
  <a href="https://github.com/crismakes/Seven/releases/latest"><img src="https://img.shields.io/github/v/release/crismakes/Seven?label=Latest%20Release" alt="Latest Release" /></a>
  <a href="https://github.com/crismakes/Seven/releases"><img src="https://img.shields.io/github/downloads/crismakes/Seven/total?label=Downloads" alt="Downloads" /></a>
  <img src="https://img.shields.io/badge/macOS_14%2B-Apple_Silicon_%26_Intel-000000?logo=apple&amp;logoColor=white" alt="macOS 14+ (Apple Silicon &amp; Intel)" />
  <img src="https://img.shields.io/badge/Apple-Notarized-2ea44f" alt="Apple Notarized" />
  <a href="https://github.com/crismakes/Seven/actions/workflows/ci.yml"><img src="https://github.com/crismakes/Seven/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

<h3 align="center"><a href="https://github.com/crismakes/Seven/releases/latest">最新リリースをダウンロード</a></h3>

<p align="center">Apple 署名・公証済み · アプリ内自動アップデート対応</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <strong>日本語</strong> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/assets/ui-overview-dark.png" />
    <img src="Docs/assets/ui-overview.png" width="840" alt="Seven の機能一覧：マルチサービス翻訳、履歴とお気に入り、元画像付きのOCR、スクリーンショット注釈、スクロールキャプチャ、翻訳サービス設定。" />
  </picture>
</p>

## Seven を選ぶ理由

外国語のドキュメントを読む、他言語で返信する、スクリーンショットに注釈を入れる——そのすべてを1つのメニューバーアプリで完結できます。Seven は MIT ライセンスのオープンソースソフトウェアで、Apple による公証を取得しています。

## 主な機能

### アプリを横断した翻訳・リライト

- **選択範囲翻訳・入力翻訳** —— 他のアプリでテキストを選択してショートカットを押すだけで翻訳でき、入力用ショートカットからパネルを開くこともできます。翻訳先言語は手動で選ぶほか、設定した第1・第2言語から自動判定させることも可能です。
- **スクリーンショット翻訳** —— ショートカットを押して、画像内の文字や字幕など選択できないテキストを囲むだけ。Mac 上で文字を認識し、そのまま翻訳パネルに送ります。
- **画像内翻訳** —— スクリーンショット翻訳と同じガイドで範囲を選択できます。スクリーンショットのツールバーからも翻訳できます。画像内の文字は Mac 上で認識し、処理中はスキャンのアニメーションが選択範囲を上から下へ走り、少し間を置いて繰り返します。翻訳サービスの初期設定は翻訳一覧の先頭です。ダブルクリック時の操作にピン留めを設定すると、空白部分をダブルクリックして表示中の画像をピン留めできます。
- **翻訳して置換** —— 編集可能な入力欄でテキストを選択してショートカットを押すと、元の入力欄と選択範囲を確認したうえで訳文をその場に書き戻します。チャット欄で母語の下書きを書き、送信前にそのまま英語へ置き換えるといった使い方ができます。
- **翻訳サービスと読み上げ** —— Apple 翻訳、Youdao、Google、ダウンロード可能なオフライン英中辞書に対応。API キーを設定すれば OpenAI、Claude、Gemini、DeepSeek や互換エンドポイントのストリーミング翻訳も利用できます。原文・訳文ともにコピーと音声読み上げに対応しています。
  自動で再試行しても Google 翻訳のアクセス制限が表示される場合は、別のネットワークまたはプロキシサーバーに切り替えて、もう一度お試しください。
- **カスタム AI プロンプト** —— 翻訳パネル内で要約・リライト・要点抽出を行えます。結果はネイティブ Markdown で見やすく表示され、コードブロックはワンクリックでコピーできます。
- **履歴とお気に入り** —— 原文・訳文から複数サービスの履歴を検索でき、よく使う結果を別コレクションとしてお気に入り保存可能。いずれも JSON または Markdown 形式で書き出せます。

<table>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-selection-translate.gif" width="380" alt="選択範囲翻訳のデモ" /><br />
      <sub><b>選択範囲を翻訳</b> —— どのアプリでもテキストを選ぶだけで即座に翻訳</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screenshot-translate.gif" width="380" alt="スクリーンショット翻訳のデモ" /><br />
      <sub><b>スクリーンショットを翻訳</b> —— 画像や図表の文字を囲んでオンデバイス認識・翻訳</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="Docs/assets/demo-translate-replace.gif" width="680" alt="翻訳して置換のデモ" /><br />
  <sub><b>翻訳して置換</b> —— チャットや入力欄に母語で下書きし、その場で訳文に置き換え</sub>
</p>

### キャプチャ・注釈・ピン留め

- **範囲・ウィンドウ・スマート選択** —— 画面をフリーズして範囲やウィンドウを選択でき、複数ウィンドウの結合、前回の選択範囲の復元、HEX カラーコードのコピーにも対応。スマート選択を有効にするとウィンドウ内のUI要素を直接選べます。
- **非破壊注釈** —— 矢印、図形、番号付きコールアウト、テキスト、モザイク、スポットライトを追加できます。取り消し／やり直しに対応し、元の解像度のまま PNG／JPG 書き出しや macOS の共有メニューからの送信が可能です。チームメンバーに修正してほしいボタンを矢印で示すといった用途に便利です。
- **スクロールキャプチャ** —— 上下にスクロールするだけでリアルタイムプレビュー付きの長尺スクリーンショットを結合します。完了後はそのまま注釈・コピー・保存・共有・ピン留め・文字抽出ができます。
- **フローティングピン** —— スクリーンショットやクリップボードの画像・テキストを他ウィンドウの最前面に固定表示できます。拡大縮小や不透明度の調整、その場での再注釈にも対応し、デザイン作業中の参考画像表示に最適です。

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
</table>

### Mac 上で完結するテキスト抽出

- **オンデバイス OCR とスマート整形** —— Apple Vision が Mac 上で文字を認識します。元画像から直接テキストを選択できるほか、隣のペインで編集・段落整形・翻訳・TXT 書き出しが可能。スキャン資料の引用箇所を元画像と見比べながら校正してメモへコピーできます。
- **サイレント OCR と画像インポート** —— 認識結果をそのままクリップボードへコピーできるほか、Finder の「このアプリケーションで開く」、ドラッグ＆ドロップ、クリップボードから画像を OCR に送れます。ローカル画像を直接開いて注釈を付けることも可能です。

<p align="center">
  <img src="Docs/assets/demo-ocr.gif" width="680" alt="オンデバイスOCRのデモ" /><br />
  <sub><b>オンデバイス OCR</b> —— 任意の範囲からテキストを抽出し、元画像と見比べながら編集・整形・翻訳</sub>
</p>

### 自分好みにカスタマイズ

- 設定画面でよく使う言語、翻訳サービスの並び順、グローバルショートカット、スクリーンショットツールバーを細かく調整できます。翻訳パネルはポインタ追従・位置記憶・ピン留めに対応します。
- カラーモードはシステム・ライト・ダークからサムネイルで結果を確認しながら選べ、ライトとダークそれぞれに内蔵テーマを設定できます。テーマは翻訳パネル、フローティングピン、OCR 結果、スクリーンショットツールに全面的に適用され、設定ウインドウは macOS の外観のままテーマのアクセントカラーだけを反映します。
- 「視差効果を減らす」への配慮と、6つのUI言語（英語、簡体字中国語、繁体字中国語、日本語、韓国語、スペイン語）をサポートしています。

<p align="center">
  <img src="Docs/assets/demo-settings.gif" width="680" alt="設定とカスタマイズのデモ" /><br />
  <sub><b>設定とテーマ</b> —— ショートカット、翻訳・OCR サービス、ツールバー、外観を自在にカスタマイズ</sub>
</p>

## ダウンロード

**macOS 14.0（Sonoma）以降**の Apple シリコンおよび Intel Mac に対応しています。

**Homebrew でインストール：**

```sh
brew install --cask crismakes/tap/seven
```

**または直接ダウンロード：**

1. **Assets** から `.dmg` をダウンロードして開くか、`.zip` をダウンロードして展開します。[GitHub 最新リリース](https://github.com/crismakes/Seven/releases/latest)
2. **Seven** を **Applications（アプリケーション）** フォルダへドラッグし、そこから起動します。

Seven はアップデートを自動確認します。「設定 → 概要」から手動確認したり、「自動でダウンロードしてインストール」を有効にすることもできます。署名・公証済みリリースは[アップデートフィード](appcast.xml)で公開されています。

アプリ横断の選択翻訳・「翻訳して置換」・オプションのスマート選択には**アクセシビリティ**権限が必要です。スクリーンショット・スクロールキャプチャ・スクリーンショット翻訳・画面 OCR には**画面収録**権限が必要です。

<details>
<summary>デフォルトのキーボードショートカット</summary>

| 機能 | デフォルトのショートカット |
|---|---|
| 選択範囲を翻訳 | `⌥D` |
| 入力して翻訳 | `⌥A` |
| スクリーンショットを翻訳 | `⌥S` |
| 翻訳して置換 | `⌃⌥T` |
| 範囲スクリーンショット | `⌃⌥S` |
| 範囲 OCR | `⌃⌥O` |
| その他のキャプチャ・画像・OCR・ピン操作 | デフォルトでは未割り当て |

</details>

## プライバシー

- **テレメトリゼロ** —— 利用統計やトラッキングデータは一切収集しません。
- **認証情報はローカル保存** —— API キーはサービスインスタンスごとにローカルファイル（ディレクトリ権限 `0700`、ファイル権限 `0600`）へ保存され、エクスポートやログには含まれません。
- **オンデバイス OCR** —— Apple Vision が文字認識を端末内で処理します。オンライン翻訳利用時のみ選択したプロバイダへテキストを送信します。ローカル言語判定が不確かな場合、選択中のオンライン判定サービス（デフォルトは Youdao）へ最大 500 文字を送信することがありますが、設定でオンデバイス判定のみに切り替えられます。音声読み上げのデフォルトは Youdao で、再生を開始したときだけ音声を取得します。
- **技術診断ログ** —— 正式リリースでは診断画面を非表示にしています。開発ビルドのログには処理時間やサイズなどの技術指標のみを記録し、原文・訳文・クリップボードや OCR の内容・画像・ウィンドウタイトル・認証情報は記録しません。

## ソースからビルド

<details>
<summary>Seven のビルド・テスト・パッケージング</summary>

ソースからのビルドとパッケージングには **Xcode 26 以降**を使用してください。パッケージの Swift ツールバージョン宣言は 5.9 ですが、固定された Markdown 依存パッケージが **Swift 6.2 以降**（Xcode 26 に同梱）を必要とします。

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

初回ビルド時に SwiftPM が固定された依存関係を取得します。パッケージスクリプトは `SEVEN_SIGN_IDENTITY` で指定された証明書名または SHA-1 フィンガープリントを優先し、未指定時はキーチェーンの Developer ID Application、次にローカル開発署名を使用します。`--local-signing` で Developer ID の自動検出をスキップでき、`--universal` で Apple シリコン／Intel 両対応ビルドを作成できます。分離された開発試用ビルドには `./build-app.sh release --variant dev` を使用してください。

詳しくは[開発ガイドライン（簡体字中国語）](AGENTS.md)および[メンテナー向けリリースガイド（簡体字中国語）](Docs/Release.md)を参照してください。

</details>

## 謝辞

Seven はアプリアップデートに [Sparkle](https://sparkle-project.org/)、ネイティブ Markdown レンダリングに [swift-markdown](https://github.com/swiftlang/swift-markdown)、オプションのオフライン英中辞書データに [ECDICT](https://github.com/skywind3000/ECDICT) を使用しています。

また、Bob、Easydict、Snipaste といった優れた macOS ユーティリティからも多くの着想を得ています。

コミュニティリンク：[LINUX DO](https://linux.do/)

## ライセンスとフィードバック

Seven は [MIT ライセンス](LICENSE)のもとで公開されています。バグ報告や機能提案は [GitHub Issues](https://github.com/crismakes/Seven/issues)、カスタム AI プロンプトの共有や質問は [Discussions](https://github.com/crismakes/Seven/discussions) へどうぞ。セキュリティに関する非公開の報告手順は [SECURITY.md](SECURITY.md) をご覧ください。
