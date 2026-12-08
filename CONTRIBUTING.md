# 開発への参加

issue・pull request を歓迎します（日本語・英語のどちらでも構いません）。

## はじめに守ること

- **ホームズ君構造EX のファイル・画面のスクリーンショット・帳票を、リポジトリや issue に含めないでください。** 製品の一部や、利用者の物件の情報を含みうるためです。再現手順は文章で記述してください。テストに使う IFC などのデータは、自作したものに限ります。
- **ネイティブ形式（.HK5）を解析・生成するコードは受け付けません。** 逆アセンブル・逆コンパイルによって得た知見も同様です。製品の操作は、画面（UI Automation / MSAA）と、製品が備える入出力機能（IFC 読込・帳票の出力など）に限ります。
- 画面の構成（ボタンの名前・位置など）は版によって変わりえます。確認した版（例: Ver.5.16A）を pull request に記載してください。

## 構成

| 場所 | 内容 | 言語 |
| --- | --- | --- |
| `cli/` | `hkz` コマンド | Go（標準ライブラリのみ） |
| `bridge/` | ブリッジ（`Start-HkzBridge.ps1`・`HkzBridge.psm1`）と画面操作（`hkz-ui.ps1`） | PowerShell（5.1 と 7 の両方で動くこと） |
| `scripts/` | 開発用のスクリプト（`e2e.ps1` など） | PowerShell |
| `docs/` | 設計・通信規則・ツール・ロードマップ | Markdown |

## テスト

```bash
# CLI（Linux・mac・Windows のいずれでも）
cd cli && go vet ./... && go test -race ./...
```

```powershell
# ブリッジ（Windows。Pester 5 と PSScriptAnalyzer）
Invoke-Pester -Path bridge/tests
'bridge', 'scripts' | ForEach-Object { Invoke-ScriptAnalyzer -Path $_ -Recurse -Settings ./PSScriptAnalyzerSettings.psd1 }

# CLI とブリッジを通しで（HomesKZ は不要）
cd cli; go build -o ..\dist\hkz.exe .\cmd\hkz; cd ..
./scripts/e2e.ps1 -Hkz dist/hkz.exe
```

CI（`.github/workflows/ci.yml`）は上の全てを実行します。HomesKZ を使う確認は CI ではできないので、手元で確認した手順と結果を pull request に記載してください。

## 規約

- **CLI はプリミティブに保ちます。** 1 回の呼び出しで 1 つのことだけを行い、再試行・待機・ツールごとの解釈を持ちません（[設計](docs/design.md)）。
- **CLI の使い方（コマンド・指定・出力・終了コード）の正は `cli/cmd/hkz/main.go` の `usage` です。** README などには例のみを記載します。
- 指定（フラグ）には、同じ値を与える環境変数（`HKZ_<名前>`）を用意します。両方ある場合はフラグが優先されます。
- **通信規則を変更する場合は、[docs/protocol.md](docs/protocol.md)・`cli/internal/spool`・`bridge/HkzBridge.psm1` の 3 つを同時に修正します。**
- **ツールを追加・変更する場合は、`bridge/HkzBridge.psm1` の表と [docs/tools.md](docs/tools.md) を同時に修正します。**
- Go の外部依存は追加しない方針です。必要な場合は issue で相談してください。
- PowerShell のファイルは UTF-8（BOM 付き）で保存します。Windows PowerShell 5.1 は BOM の無いファイルを ANSI として読み、日本語のメニュー名などが化けるためです（`.editorconfig`）。
- PowerShell 7 の構文（`??`・三項演算子・`ConvertFrom-Json -AsHashtable` など）は使いません（5.1 で動かないため）。
- コミットメッセージ・pull request は日本語・英語のどちらでも構いません。

## ライセンス

貢献いただいたコードは [Apache License 2.0](LICENSE) で提供されます（同ライセンス第 5 条）。
