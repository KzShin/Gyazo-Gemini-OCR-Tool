# Gyazo Gemini OCR to Markdown

Gyazoにアップロードした画像のURLをクリップボードにコピーした状態で実行すると、Google Gemini API (v1beta) を使用して画像をOCR（文字起こし）し、Markdown形式でクリップボードに格納するPowerShellスクリプトです。

また、指定したフォルダ（ObsidianのDaily Noteなど）のMarkdownファイルに、結果を自動的に追記することも可能です。

## 特徴

* **高精度OCR**: Gemini 2.0 Flash (デフォルト) を使用し、日本語の縦書き・横書きを高精度に認識します。
* **Markdown整形**: 画像プレビュー付きの引用形式でMarkdownを出力します。
* **自動追記**: 設定したフォルダ内の「今日の日付」のファイルに自動で追記します（ファイルがなければ新規作成）。
* **ログ機能**: 実行結果やOCRの生JSONデータを `logs/` フォルダに保存します。

## 必要要件

* Windows 10 / 11
* PowerShell 5.1 以上
* [Google Gemini API Key](https://aistudio.google.com/app/apikey)

## インストールと設定

1.  このリポジトリをクローンまたはダウンロードします。
2.  `config.sample.json` をコピーして、名前を `config.json` に変更します。
3.  `config.json` をテキストエディタで開き、環境に合わせて設定を変更します。

    ```json
    {
      "SaveDirectory": "C:\\Users\\Username\\Documents\\Obsidian Vault\\DailyNotes",
      "DateFormat": "yyMMdd",
      "FileNameSuffix": "_ReadingBook.md",
      "ModelName": "models/gemini-2.0-flash",
      "ApiKey": "" 
    }
    ```

    * `SaveDirectory`: 追記したいMarkdownファイルがあるフォルダのフルパス
    * `DateFormat`: 日付フォーマット (例: `yyMMdd` -> `260207`)
    * `FileNameSuffix`: 日付の後ろに付くファイル名
    * `ModelName`: 使用するGeminiモデル
    * `ApiKey`: (オプション) ここにAPIキーを記述することもできますが、環境変数の利用を推奨します。

## APIキーの設定

セキュリティのため、APIキーは環境変数での設定を推奨します。

Powershellで以下を実行して設定してください（永続化されます）。

```powershell
[System.Environment]::SetEnvironmentVariable("GEMINI_API_KEY", "あなたのAPIキー", "User")
```

※ `config.json` の `ApiKey` 項目に直接書くことも可能ですが、その場合は `config.json` をGitにコミットしないよう注意してください（`.gitignore` に設定済み）。

## 使い方
1. [Gyazo アプリ](https://gyazo.com/download?lang=ja)などでスクリーンショットを撮り、画像URLがクリップボードにある状態にします。

2. スクリプトを実行します。
    ``` PowerShell
    .\gyazo_gemini_ocr.ps1
    ```

3. 処理が完了すると、OCR結果がクリップボードにコピーされ、指定したファイル（Obsidian等）にも追記されます。

## ログ
実行ログはスクリプトと同じ階層の `logs/` フォルダ内に `yyMMdd.log` という形式で保存されます。 エラー時や、Geminiからの生のレスポンス（JSON）を確認したい場合に便利です。

## AutoHotkeyによる自動化 (オプション)
同梱の `GyazoMarkdown.sample.ahk` を使用すると、GyazoのURLをコピーした瞬間に、起動しているアプリケーションに応じて自動処理を行うことができます 。

### 動作ロジック
`GyazoMarkdown.sample.ahk` は、MarkdownエディタとしてVS codeを使用している場合、Obsidianで読書ノートを付けている場合で、動作を分ける場合の見本です。

1. VS Code が起動している場合 (最優先) 
   * Gemini OCR は実行しません。
    * クリップボード内のURLを即座にMarkdown形式の画像リンク（`[![Image...](url.png)](url.png)`）に変換します 。

2. Obsidian が起動している場合 
    * PowerShellスクリプトをバックグラウンドで呼び出し、Gemini OCR とファイルへの追記を実行します 。

### 設定手順
1. [AutoHotkey v2.0](https://www.autohotkey.com/) をインストールします 。
2. `GyazoMarkdown.sample.ahk` をコピーして、名前を `GyazoMarkdown.ahk` に変更します。
3. `GyazoMarkdown.ahk` をテキストエディタで開き、`PS_SCRIPT` のパスを実際の `gyazo_gemini_ocr.ps1` のフルパスに書き換えます 。
    ``` AutoHotkey
    ; 修正前
    PS_SCRIPT := "C:\Path\To\Your\Scripts\gyazo_gemini_ocr.ps1"

    ; 修正例
    PS_SCRIPT := "C:\Users\Username\Scripts\gyazo_gemini_ocr.ps1"
    ```
4. `GyazoMarkdown.ahk` をダブルクリックして実行します（常駐します）。
    

## ライセンス
MIT License
