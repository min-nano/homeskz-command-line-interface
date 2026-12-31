# 開発への参加

issue・pull request を歓迎します（日本語・英語のどちらでも構いません）。

## はじめに守ること

- **ホームズ君構造EX のファイル・画面のスクリーンショット・帳票を、リポジトリや issue に含めないでください。** 製品の一部や、利用者の物件の情報を含みうるためです。再現手順は文章で記述してください。テストに使う IFC などのデータは、自作したものに限ります。
- **ネイティブ形式（.HK5）は、読み取りは可、直接の書き換え・生成は原則しません。** 直接書き換えると、画面からの入力なら働くチェックや関連データの連動を通らず、計算に不整合などが生じるおそれがあるためです（[設計](docs/design.md)）。
  - 自分の物件の .HK5 をテキストとして読み、位置や寸法の確認に使うことは構いません。並びの意味は公開された仕様ではなく推定なので、結果は図面・帳票・IFC と照合してください。
  - .HK5 を書き換える・生成するコードは受け付けません。
  - .HK5 を読み取るコードを本リポジトリに加えたい場合は、先に issue で相談してください。
- **製品のプログラムの逆アセンブル・逆コンパイルはしません。** それによって得た知見も受け付けません。コマンドによる製品の操作は、画面（UI Automation / MSAA）と、製品が備える入出力機能（IFC 読込・帳票の出力など）に限ります。
- 画面の構成（ボタンの名前・位置など）は版によって変わりえます。確認した版（例: Ver.5.16A）を pull request に記載してください。

## 構成

| 場所 | 内容 |
| --- | --- |
| `HomesKZ/HomesKZ.psm1` | コマンド（`Open-HkzProject` など）と、画面操作の内部の関数 |
| `HomesKZ/Native.cs` | Win32・MSAA・UI Automation の呼び出し（モジュールが `Add-Type` で読み込む） |
| `HomesKZ/HomesKZ.psd1` | モジュールのマニフェスト（公開するコマンドの一覧） |
| `HomesKZ/tests/` | Pester のテストと、テスト用の自作の IFC（`fixtures/`） |
| `scripts/e2e-vm.ps1` | HomesKZ2 が入った Windows で、全てのコマンドを 1 回ずつ実行する確認（手動） |
| `scripts/inspect-vm.ps1` | HomesKZ2 の窓の部品とメニューを JSON に書く（手順を調べるとき。[docs/survey.md](docs/survey.md)） |
| `scripts/New-HkzTestIfc.ps1` | テスト用の自作の IFC（`HomesKZ/tests/fixtures/`）を作る |
| `scripts/review/` | PR の自動レビュー（`.github/workflows/review.yml`。[docs/review.md](docs/review.md)） |
| `docs/` | 設計・コマンド・ロードマップ・実機での調査の手順 |

対象は Windows PowerShell 5.1 のみです（[設計](docs/design.md)）。

## テスト

```powershell
# Windows PowerShell 5.1 で（Pester 5 と PSScriptAnalyzer。HomesKZ は不要）
Invoke-Pester -Path HomesKZ/tests
'HomesKZ', 'scripts' | ForEach-Object { Invoke-ScriptAnalyzer -Path $_ -Recurse -Settings ./PSScriptAnalyzerSettings.psd1 }
```

CI（`.github/workflows/ci.yml`）は上の両方を実行します。HomesKZ を使う確認は CI ではできないので、HomesKZ2 が入った Windows のデスクトップで次を実行し、結果を pull request に記載してください（HomesKZ2 は閉じておく。物件はご自身のものの複製を使う）。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\e2e-vm.ps1 -Project C:\work\sample.HK5
```

## 規約

- **コマンドは製品の 1 つの機能を 1 回行うだけにします。** 再試行や、複数の機能をまとめた操作は持ちません（[設計](docs/design.md)）。
- **コマンドの説明の正は、各コマンドのコメントのヘルプ（`Get-Help`）です。** README などには例のみを記載します。
- **ヘルプには `.SYNOPSIS`・`.DESCRIPTION`・全ての引数の `.PARAMETER`・`.OUTPUTS`・`.EXAMPLE` を日本語で書きます**（Pester が確かめます）。`.EXAMPLE` は、1 行目にコマンド、空行を挟んで説明を書きます。画面の操作の手順は書かず、docs/screens.md に書きます。
- **例外と警告の文は日本語で、「何が起きたか」と「何をすればよいか」を書きます。** 画面の部品が見つからないなど、利用者が直せない内部の誤りだけは、`New-HkzScreenError` に英語の詳細を渡します（日本語の文が前に付きます）。`Write-Verbose` とコードのコメントは英語のままで構いません。
- **コマンドを追加・変更する場合は、`HomesKZ.psd1` の `FunctionsToExport`・`HomesKZ.psm1` の `Export-ModuleMember`・[docs/tools.md](docs/tools.md)（使い方）・[docs/screens.md](docs/screens.md)（画面の手順と確認した内容）を同時に修正します。順番や消えるものが変わるときは [docs/guide.md](docs/guide.md) も直します。**
- **docs/tools.md・docs/guide.md・README は利用者向けです。** issue・調査の番号や確認した日付は書かず、docs/screens.md に書きます。
- 引数の名前・`-Path`・`-WhatIf` は [設計](docs/design.md) の「決定事項」に揃えます。
- 実機で手順を確認していないコマンドは、`NotImplementedException` を投げるだけにし、[docs/roadmap.md](docs/roadmap.md) に残します。
- PowerShell のファイルと `Native.cs` は UTF-8（BOM 付き）で保存します。Windows PowerShell 5.1 は BOM の無いファイルを ANSI として読み、日本語のメニュー名などが化けるためです（`.editorconfig`）。
- PowerShell 7 の構文（`??`・三項演算子・`ConvertFrom-Json -AsHashtable` など）は使いません（5.1 で動かないため）。
- コミットメッセージ・pull request は日本語・英語のどちらでも構いません。
- `外部ユーザー視点` のラベルの issue は、外部の利用者から見た分かりやすさの定期確認（[docs/outsider-review.md](docs/outsider-review.md)）が立てたものです。対応しない場合は、理由を書いて閉じてください（次回以降の確認で再び提案されないため）。
- pull request は下書きで作成し、案がまとまってからレビュー準備完了の状態に変更してください。レビュー準備完了の pull request は Claude が自動でレビューします（[docs/review.md](docs/review.md)）。

## ライセンス

貢献いただいたコードは [Apache License 2.0](LICENSE) で提供されます（同ライセンス第 5 条）。
