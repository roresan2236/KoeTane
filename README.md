[![KoeTane — 声を、作品のタネに。Mac版をダウンロード](docs/banner.png)](https://github.com/roresan2236/KoeTane/releases/download/v0.11.0/KoeTane-0.11.0-arm64.dmg)

KoeTane（こえたね）は、Mac で話した言葉をカーソル位置に入力する無料アプリです。
音声認識は Mac 内で完結し、広告やアカウント登録はありません。
任意の [AI 文章補正](docs/guide.md#ai-で文章を整える任意)には外部サービスの契約が必要です。

**[Mac 版をダウンロード](https://github.com/roresan2236/KoeTane/releases/download/v0.11.0/KoeTane-0.11.0-arm64.dmg)**　·　[使い方と権限](docs/guide.md)　·　[MIT ライセンス](LICENSE)

Apple Silicon 搭載 Mac、macOS 14 以降に対応。
日本語モデル Haas を同梱し、macOS 15 以降なら初回からオフラインで使えます。
小声やささやき声で入力するときは、設定の「リアルタイム認識」で「Haas v1.5  ·  日本語（ささやき声）」を選べます。
ささやき声用では小さな声を自動で増幅します。
「マイクゲイン」で認識モデルごとに増幅量を調整できます。
配布版は Apple 未公証です。

## 使い方

- `⌃ ⇧ Space` で録音開始。もう一度押すと全文をコピー。
  `⌘V` で貼り付けます。
  自動貼り付けも設定できます。
- `⌥ ⇧ V` で履歴を検索。履歴の保存はオフにできます。
- 録音したまま、バーの文章をクリックして声やキーボードで編集できます。
  文字を選んで話すと、その部分だけを置き換えます。

[自由にフォーク](https://github.com/roresan2236/KoeTane/fork)して、好きな AI ツールで[自分用にカスタマイズ](docs/guide.md#fork)してください。
