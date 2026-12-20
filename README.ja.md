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

<p align="center">Apple 署名・公証済み · アプリ内自動アップデート対応 · MIT オープンソース</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <strong>日本語</strong> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a>
</p>

## 設計思想

Seven は、翻訳、スクリーンショット、注釈、画面収録、ピン留め、OCR といった日常で自然につながる画面ワークフローを、**軽量・簡潔・節度ある**ネイティブ macOS ツールひとつにまとめたアプリです。機能を複雑にしていくのではなく、最も大切なことを**よりシンプルで心地よく**することを目指しています。

AI がますます強力になる時代、重く複雑な機能の多くはもはや必要ありません。Seven は画面上の情報の取得と整理に集中し、テキストやスクリーンショット、動画を**ほかのアプリや自分の AI Agent** へ手軽に手渡して、使い終わったら静かに身を引きます。

## 主な機能

### アプリを横断した翻訳・リライト

- **選択範囲・入力・スクリーンショット翻訳** —— 任意のアプリでテキストを選択し、ショートカットまたはマウス選択翻訳（選択後に翻訳アイコンを表示、クリック／ホバー起動、クリップボード互換、アプリ別無効化に対応）で即座に翻訳。入力パネルや画像・字幕のキャプチャにも対応し、第1・第2言語から翻訳先を自動判定できます。マウス選択翻訳のクリップボード互換機能は初期状態ではオフです。有効にすると、選択したテキストを直接読み取れない場合にコピーを試みます。クリップボードの内容が変わったり、履歴アプリに記録されたりすることがあります。「無効にするアプリ」で ＋ を押してアプリを追加します。アプリを選んで − を押すと、翻訳アイコンが再び表示されます。
- **画像内翻訳** —— 範囲を直接選択するかスクリーンショットのツールバーから開始し、訳文を画像上の元の位置へ自然に配置。元画像と訳画像の切り替え、コピー、保存、編集に対応します。
- **翻訳して置換** —— チャット欄やエディタで選択した文章をその場で訳文へ置き換え。母語で下書きしてそのまま外国語で送信できます。
- **マルチサービス・AI プロンプト・履歴** —— Apple 翻訳、Youdao、Google、ダウンロード可能なオフライン英中辞書に加え、OpenAI・Claude・Gemini・DeepSeek や互換エンドポイントに対応。カスタムプロンプト、Markdown 表示、読み上げ、履歴とお気に入りの JSON／Markdown 書き出しを備えます。「翻訳設定 → 履歴とお気に入り」で履歴の保存をオンにすると、保存上限を設定できます。オフにしても既存の履歴とお気に入りは引き続き閲覧できます。「翻訳設定」で「履歴を開く」にショートカットを割り当てるか、メニューバーの「履歴」から開けます。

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

- **範囲・ウィンドウ・スマート選択** —— 画面をフリーズして範囲・ウィンドウ・UI 要素を選択でき、複数ウィンドウの結合、前回の選択範囲の復元、HEX カラーコードのコピーにも対応します。「操作と表示」で選択範囲内の注釈がない場所をダブルクリックしたときの動作、完了音、十字線、拡大鏡、影を設定できます。撮影ツールバーの設定では、各ショートカットの右側にある「表示」でボタンの表示を切り替えます。範囲選択中はショートカットのヒントが表示され、ポインタが近づいたり選択範囲が重なると非表示になります。
- **非破壊注釈** —— 矢印、図形、番号付きコールアウト、テキスト、モザイク、スポットライトを追加でき、取り消し／やり直し、ディスプレイの色を保った元解像度での PNG／JPG 書き出し、macOS 共有（「コピー」で元の解像度の PNG 画像を 1 枚コピー）に対応します。 スクロールキャプチャの編集画面では、画像をスクロールして確認できます。 選択範囲外の注釈は編集画面でも書き出しでも切り取られます。
- **スクロールキャプチャ** —— 上下にスクロールしながら長尺画像を結合してプレビューとピクセル寸法をリアルタイムで表示します。高さは最大 60,000 ピクセルです。プレビューが選択範囲の右側にある場合は上端がそろい、縦長の選択範囲ではその高さまで広がります。「コピー」「保存」またはアプリのアイコンで編集画面を開かずに直接出力でき、編集画面を開いて注釈・ピン留め・文字抽出もできます。
- **画面収録** —— スクリーンショットのツールバー、メニューバーの「範囲を収録」、または専用ショートカットから収録できます。「画面収録設定 → 保存と書き出し」で保存先、MP4 の画質とフレームレート、GIF の画質を設定します。小さな選択範囲は最小 100 × 100 pt まで自動で広がります。収録前に枠を微調整して MP4（15/24/30/60 fps）または差分圧縮 GIF を選択できます。システム音声と指定マイクの単一トラック合成、一時停止／再開、自動フェードするライブ注釈、クリック波紋やパスワード非記録のショートカット表示に対応し、チェックマークをクリックするか収録ショートカットをもう一度押すと、収録を終了してコピーします。直接保存することもできます。クリック波紋とポインタの収録を両方オンにすると、収録映像のポインタはマウスボタンを押すと小さくなり、離すと軽く弾んで戻ります。収録完了サウンドを有効にすると、コピーや保存に成功した際に専用の macOS システムサウンドが鳴ります。MP4 に時間制限はありません。GIF のフレームレートは画質に応じて自動で決まります。GIF は最後の 10 秒間にカウントダウンを表示し、60 秒で収録を自動停止して編集画面を開きます。はさみのアイコンをクリックしてプレビューを開くと、右上に選択した画質での書き出しサイズ（ピクセル）が表示されます。ファイルサイズはトリミングバーの上にある選択区間の長さの右側に表示されます。再生とトリミングは同じバーで操作できます。選択区間の長さは秒単位に四捨五入し、1 秒未満なら「1秒未満」と表示します。トリミングの精度は変わりません。0.5×〜2× の再生速度はプレビューにのみ適用されます。画質は収録前に設定で選択します。プレビュー左下の形式と画質は表示専用です。処理が 400 ミリ秒を超えると処理中の表示が出ます。処理中も再生、トリミング、プレビューの終了が可能です。完了後は macOS 共有（AirDrop）、コピー・保存・最近のアプリへのクイック貼り付けができます。
- **フローティングピン** —— スクリーンショットやクリップボードの画像・テキストを最前面に固定し、拡大縮小・不透明度調整やその場での再注釈を行えます。辺や角をドラッグすると、縦横比を保ったまま拡大縮小できます。スクリーンショットの編集画面からピン留めするときは無音です。ピン留めの「操作と表示」でホイール操作、文字の選択とコピー、影を設定できます。
- **一時保管棚** —— 通常のスクリーンショットとスクロールキャプチャは、コピー・保存・ピン留めに成功すると、画面収録（MP4 または GIF）はコピー・クイック貼り付け・保存に成功すると、この Mac に保存されます。メニューバーまたは画面の上端・左端・右端から開けます。カードには撮影時刻とピクセルサイズが表示されます。カードをクリックするとコピーして閉じ、ドラッグすると PNG を書き出せます。カード左上の丸か ⌘ クリックで複数選択し、まとめてドラッグまたは削除できます。右クリックで OCR、画像翻訳、Finder での表示ができます。画面収録のカードには形式と長さが表示され、クリックするとファイルをコピーします。「設定 → 一時保管棚」では機能のオフ、開く画面端の選択、「容量」でのスクリーンショットの上限と画面収録の上限の設定、履歴の消去ができます。
- **最近使ったアプリに送信** —— 「設定 → キャプチャと収録 → クイック貼り付け」で有効にします。＋で起動中のアプリを追加し、「その他のアプリ…」から複数のアプリを選べます。選択して−で削除します。ツールバーには起動中の貼り付け先が最近使用した順に最大3件表示されます。アイコンをクリックすると撮影画像や収録ファイルをコピーし、アプリを切り替えて貼り付けを試みます。アクセシビリティ権限がない場合は手動で ⌘V を押してください。[詳しく見る](https://appseven.top/features/#quick-paste)
- **機密情報を隠す** —— 通常のスクリーンショット、結合済みのスクロールキャプチャ、ピン留め画像の編集で、モザイクのオプションから実行できます。一般的な認証情報、メールアドレス、電話番号を端末内で認識し、現在のモザイクやぼかしを適用します。個別に調整・削除でき、⌘Z でまとめて取り消せます。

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
      <img src="Docs/assets/demo-screenshot-history.gif" width="400" alt="一時保管棚のデモ" /><br />
      <sub><b>一時保管棚</b> —— 画面端から最近のキャプチャを呼び出し、コピー・ドラッグ書き出し・複数選択・OCR／翻訳に対応</sub>
    </td>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-quick-paste.gif" width="400" alt="クイック貼り付けのデモ" /><br />
      <sub><b>クイック貼り付け</b> —— ツールバーの最近使ったアプリアイコンをクリックし、ワンクリックで対象アプリへコピー＆貼り付け</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="Docs/assets/demo-screen-recording.gif" width="400" alt="画面収録のデモ" /><br />
      <sub><b>画面収録</b> —— 範囲を選んで収録し、収録中に注釈を加え、トリミングして MP4 / GIF でコピーまたは保存</sub>
    </td>
  </tr>
</table>

### オンデバイス OCR とカスタマイズ

- **オンデバイス OCR とスマート整形** —— Apple Vision によるオフライン文字認識。元画像からの直接選択、段組みの自動整形、サイレントコピー、Finder・ドラッグ＆ドロップ・クリップボードからの画像取り込みに対応します。 OCR 設定で QR コードの自動認識、結果の自動コピー、元画像の文字選択をオフにできます。 スクリーンショットには OCR ウインドウも含められます。単独で OCR を起動するか、ローカル画像を編集用に開いたときも、ピン留めした OCR ウインドウは表示されたままです。「認識と結果」でサイレント OCR の完了音を設定し、「OCR → サービス」のオンデバイス OCR で認識言語を選択できます。
- **AI ビジョン OCR（オプション）** —— 初回認識とサイレント OCR は常に端末内の Apple Vision を使用します。設定からビジョン対応モデルを追加でき、認識ソースを手動で切り替えるか再認識を実行したときのみ現在の画像を選択したエンドポイントへ送信します。
- **テーマと各種設定** —— ショートカット、翻訳・OCR サービスの並び順、ツールバー、6つの UI 言語を自由に設定可能。ライト／ダークそれぞれに内蔵テーマを選べ、設定ウィンドウは macOS の外観を保ち、Seven の設定ダイアログの主ボタンにもテーマのアクセントカラーが反映されます。「基本」でメニューバーのアイコンを4種類から選ぶか、非表示にできます。翻訳、撮影、収録、OCR のショートカット設定の「メニューバー」列で、キーを変えずに各コマンドの表示を切り替えられます。ポインタのある画面の中央に翻訳ウィンドウを開くこともできます。撮影と収録の保存先と完了音は別々に設定できます。「翻訳設定」の「翻訳先の自動選択」で、検出方法と第1・第2言語を選択できます。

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

`text` は UTF-8 でパーセントエンコードしてください。デコード後の上限は 20,000 バイトです。`from` と `to` には `en`、`zh-Hans`、`zh-Hant`、`ja` などの対応言語コードや `auto` を指定できます。省略した側には現在の言語が使われます。設定は現在のウィンドウセッションに適用され、保存済みの言語設定はそのままです。

- **PopClip** — 下の 4 行を選択する（または [Seven.popcliptxt](Tools/Seven.popcliptxt) をダウンロードする）と、PopClip から拡張機能をインストールできます。選択したテキストは URL エンコードされ、Seven に渡されます。 [PopClip](https://www.popclip.app/dev/url-actions)

  ```yaml
  #popclip
  name: Seven
  icon: circle filled 7
  url: "seven://translate?text=***"
  ```

- **Raycast** — Raycast の Create Quicklink で、スクリーンショット OCR には `seven://ocr`、Raycast で翻訳するテキストを入力するには `seven://translate?text={argument name="Text"}` を指定します。 [Raycast Quicklinks](https://manual.raycast.com/quicklinks)
- **ショートカット** — 「URL を開く」アクションを追加し、上の `seven://` URL を指定して呼び出せます。

ターミナルで次の例を実行します。`--variant <name>` でビルドした試用版では `seven-<name>://` を使います。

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

Seven はアップデートを自動確認します。「設定 → 概要」から手動確認したり、「自動でダウンロードしてインストール」を有効にすることもできます。署名・公証済みリリースはアップデートフィード（[Apple シリコン](appcast-arm64.xml)、[Intel](appcast-x86_64.xml)、[旧ユニバーサル版](appcast.xml)）で公開されています。

Seven の初回起動時に権限とログイン時の起動を設定できます。そのまま「続ける」をクリックしてもかまいません。「クイックスタート」では翻訳、スクリーンショット、画面収録、文字認識のショートカットを確認できます。「完了」をクリックした後は、メニューバーから Seven を開けます。

アプリ横断の選択翻訳・「翻訳して置換」・スマート選択には**アクセシビリティ**権限が必要です。スクリーンショット・スクロールキャプチャ・画面収録・スクリーンショット翻訳・スクリーンショット OCR には**画面収録**権限が必要です。アクセシビリティを許可すると、範囲選択時にコントロールが自動検出されます。許可しなくても手動で範囲やウインドウ全体を選べます。

## プライバシー

- **クラッシュ情報や診断情報は自動送信しません** —— Seven はクラッシュ報告サービスを内蔵していません。問題が起きたときは「設定 → 概要」から診断情報の ZIP（バージョンとシステム情報、最近の動作ログ、クラッシュの概要）を書き出し、開発者に送るかどうかはあなたが決めます。書き出す内容には原文・訳文・クリップボード・OCR 結果・スクリーンショット・ウィンドウタイトル・API キー・ローカルユーザー名を含むパスは含まれず、あなたが追加したサービスのホスト名は `custom` と記録されます。Seven が予期せず終了した場合、次回起動時に対応するシステムのクラッシュレポートが見つかれば、一度だけ書き出しを案内します。
- **認証情報はローカル保存** —— API キーはサービスインスタンスごとにローカルファイル（ディレクトリ権限 `0700`、ファイル権限 `0600`）へ保存され、エクスポートやログには含まれません。
- **オンデバイス OCR と明示的な外部送信** —— 初回認識とサイレント OCR は常に Apple Vision が端末内で処理します。リモートの AI ビジョン OCR サービスを手動で選択するか再認識したときのみ、現在の画像が選択したエンドポイントへ送信されます。オンライン翻訳利用時のみ選択したプロバイダへテキストを送信します。ローカル言語判定が不確かな場合、選択中のオンライン判定サービス（デフォルトは Youdao）へ最大 500 文字を送信することがありますが、設定でオンデバイス判定のみに切り替えられます。音声読み上げのデフォルトは Youdao で、再生を開始したときだけ音声を取得します。
- **技術診断ログ** —— 本機の動作ログには処理時間やサイズなどの技術指標のみを記録し、原文・訳文・クリップボードや OCR の内容・画像・ウィンドウタイトル・認証情報は記録しません。診断情報を書き出したときだけ Mac の外に出ます。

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
