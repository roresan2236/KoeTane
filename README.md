# KoeTane（こえたね）

**話した言葉を、いまカーソルがある場所へ**
KoeTane は Mac 用のローカル音声入力アプリです。
表示言語は日本語と英語、音声認識は日本語・英語・韓国語・中国語・フランス語・スペイン語・ドイツ語に対応します。
録音中は画面下で認識結果を確認でき、止めると文章がクリップボードに入り、入力欄に貼り付けられます。

全機能を無料で使えます。
自由にフォークして、好きな AI コーディングツールで自分用にカスタマイズできます。
アカウント登録も API キーも不要です。
入力した文章に広告や購入案内は入りません。

[Mac 版をダウンロード](https://github.com/roresan2236/KoeTane/releases/latest) · [自分でビルドする](#build) · [フォークして自分用に変える](#fork)

## 使い始める

**Apple Silicon 搭載の Mac と macOS 14 以降**が必要です。
標準の音声入力には、選んだ言語で Apple のオンデバイス音声認識が使える環境が必要です。

使える認識言語は Mac のオンデバイス対応状況により異なります。

1. [Releases](https://github.com/roresan2236/KoeTane/releases) から `KoeTane-0.1.0-arm64.dmg` をダウンロードします。
2. DMG を開き、`KoeTane.app` を `アプリケーション` にドラッグして起動します。
3. 初回起動時に表示言語、音声認識の言語、録音と履歴のショートカット、履歴保存の有無を選んで `使い始める` を押します。
4. 初めて録音するときに `音声認識` と `マイク` を許可します。
5. 他のアプリへの自動貼り付けや修飾キーだけのショートカットを使う場合は、`システム設定` → `プライバシーとセキュリティ` → `アクセシビリティ` で KoeTane を許可します。

配布版はアドホック署名で、Apple の公証を受けていません。
macOS が起動を制限する場合があります。
入手元を確認し、[Apple の案内](https://support.apple.com/ja-jp/102445)をお読みください。

<details>
<summary>ダウンロードしたファイルの整合性を確認する</summary>

同じリリースの `KoeTane-0.1.0-arm64.dmg.sha256` を DMG と同じフォルダに保存し、そこで実行します。

```sh
shasum -a 256 -c KoeTane-0.1.0-arm64.dmg.sha256
```

`OK` と表示されれば、ファイルの内容が配布元のチェックサムと一致しています。

</details>

## 録音・貼り付け・履歴

| やりたいこと | 操作 |
| --- | --- |
| 話した内容を入力する | 入力欄で録音ショートカットを押し、話し終えたらもう一度押します。 |
| 録音を破棄する | 録音バーの `キャンセル` を押すと、履歴もクリップボードも変更せずに終了します。 |
| 録音中にマイクを切り替える | 録音バーのマイク一覧から入力元を選びます。 |
| 過去の文章を再利用する | 履歴ショートカットで開き、本文やアプリ名で検索して `↑` `↓` で選び、`Return` で貼り付けます。 |
| 誤変換を減らす | `辞書` に「ぷるりく → プルリク」のような置換ルールを登録します。 |

メニューバーのマイクから設定を開けます。
録音中の文章表示は `非表示`、`1行`、`3行`、`全文` から選べます。
自動貼り付けができなかったときは、入力欄に戻って `⌘V` で貼り付けられます。

## Whisper を追加する（任意）

録音バーの `補正` をオンにすると、Apple のリアルタイム表示を使いながら、停止後に録音全体を Mac 上の Whisper で再認識します。
長い文章の入力に便利です。
待ち時間を短くしたいときは `補正` をオフにします。

[Homebrew](https://brew.sh/ja/) と、このリポジトリのソースが必要です。
ソースのルートで次のコマンドを実行します。

```sh
brew install uv ffmpeg
zsh Scripts/setup-whisper.sh
```

セットアップ時に Python 環境、関連パッケージ、[Whisper large-v3-turbo の MLX 版](https://huggingface.co/mlx-community/whisper-large-v3-turbo) をダウンロードします。
完了したら設定を開き直し、認識モデルで Whisper を選んでください。

## プライバシー

- 音声認識は Mac 上で行います。
  KoeTane は録音を音声ファイルとして保存せず、文字起こしのために外部サーバーへ送りません。
- 確定した文章は、自動貼り付けをオフにしてもシステムのクリップボードにコピーされます。
  クリップボード管理アプリや、ほかの Apple デバイスとの共有設定にもご注意ください。
- 履歴保存がオンの場合、本文、日時、アプリ名、モデル名、録音時間を **平文の JSON** で保存します。
  設定で保存をオフにできます。
  既存の履歴は別途、一括消去できます。
- 履歴・設定・辞書の保存先は `~/Library/Application Support/KoeTane/` です。
  履歴を消去しても辞書やクリップボードの内容は残ります。

<a id="build"></a>
## 自分でビルドする

Xcode または Xcode Command Line Tools を用意し、ターミナルで実行します。

```sh
git clone https://github.com/roresan2236/KoeTane.git
cd KoeTane
zsh build.sh
open build/KoeTane.app
```

基本テストは `zsh Scripts/test.sh` で実行できます。
Whisper を導入済みなら `zsh Scripts/test.sh --whisper` で無音と日本語の合成音声も確認できます。

<a id="fork"></a>
## フォークして自分用に変える

[自由にフォーク](https://github.com/roresan2236/KoeTane/fork)して、好きな AI コーディングツールと一緒にカスタマイズしてください。
たとえば「録音バーの幅はそのままに、波形をミント色にして」と頼んでみてください。

| 変えたいところ | 最初に見るファイル |
| --- | --- |
| 初回設定と画面デザイン | [FirstRun.swift](Sources/FirstRun.swift)・[Design.swift](Sources/Design.swift) |
| 録音バーと波形 | [VoiceHUD.swift](Sources/VoiceHUD.swift) |
| ショートカットと貼り付け | [VoiceInput.swift](Sources/VoiceInput.swift) |
| 音声認識と無音判定 | [SpeechCapture.swift](Sources/SpeechCapture.swift) |
| 履歴と検索 | [VoiceHistoryView.swift](Sources/VoiceHistoryView.swift) |
| 設定と単語置換 | [VoicePreferencesView.swift](Sources/VoicePreferencesView.swift)・[VoiceData.swift](Sources/VoiceData.swift) |

AI への入力や不具合報告には架空の例文を使い、実際の音声、履歴、辞書、個人情報、機密情報を含めないでください。

## 開発を応援する

支援は任意です。
気に入った機能や改善案を [Issues](https://github.com/roresan2236/KoeTane/issues) で教えていただけると、次の開発に役立ちます。

KoeTane のソースコードは [MIT ライセンス](LICENSE) で公開しています。
別途導入するツール、ライブラリ、モデルにはそれぞれの利用条件が適用されます。
