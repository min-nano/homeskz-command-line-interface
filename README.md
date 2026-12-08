# homeskz-command-line-interface

**インテグラル社の木造構造計算ソフト「ホームズ君構造EX」（HomesKZ2）を、コマンドラインから操作するための非公式ツールです。**
シェルスクリプトや他のプログラム、AI エージェントから、物件ファイルを開く・画面を操作する・（今後）IFC を取り込んで計算し帳票を出力する、といった操作を 1 コマンドずつ実行できます。

> [!IMPORTANT]
> - **非公式のプロジェクトです。** 株式会社インテグラルとは関係がなく、同社の承認や支援を受けていません。本ツールに関するお問い合わせを同社へ送らないでください。
> - **ホームズ君構造EX は同梱していません。** 利用者ご自身が正規にライセンスを受けた製品を、その使用許諾の範囲で使用してください。
> - **ネイティブ形式（.HK5）の解析・リバースエンジニアリングは行いません。** 本ツールは画面の操作（UI Automation / MSAA）と、製品が備える IFC の読込・帳票の出力機能のみを使用します。
> - 開発中です（[ロードマップ](docs/roadmap.md)）。計算の実行・帳票 PDF の出力・IFC 読込はまだ実装されていません。

English: An unofficial command line interface for Integral's HomesKZ (ホームズ君構造EX) structural design software on Windows. It drives the application through UI Automation; it does not include HomesKZ and does not parse its native file format. You need your own licensed copy. Documentation is mainly in Japanese; issues and pull requests in English are welcome.

## しくみ

```
  hkz（CLI。Go の単一の実行ファイル）
     │  <id>.req.json を置く ／ <id>.res.json を待つ
     ▼
  スプール（%LOCALAPPDATA%\hkz-cli\spool）
     ▲
     │  取り出す ／ 応答を書く
  ブリッジ（bridge/Start-HkzBridge.ps1。HomesKZ2 と同じデスクトップのセッションで常駐）
     │  1 操作ごとに子プロセスで呼び出す
     ▼
  hkz-ui.ps1（UI Automation / MSAA で HomesKZ2 の窓だけを操作）
     ▼
  HomesKZ2.exe
```

- ホームズ君構造EX には公開の SDK・API・CLI がないため、画面の操作で実現します。画面の操作はログオンしているデスクトップのセッションからしか行えないので、そこで動くブリッジと、どこからでも呼べる CLI をファイル（スプール）でつなぎます（[設計](docs/design.md)）。
- 結果は JSON 1 行で標準出力に返り、成否は終了コードで判別できます。

## 動作環境

- Windows 10 / 11（開発は ARM64 版 Windows 上の x64 エミュレーションで動く HomesKZ2 で行っています）
- ホームズ君構造EX Ver.5.16A（HomesKZ2.exe 5.1.6.1）で開発しています。他の版では画面の構成が異なる場合があります
- Windows PowerShell 5.1（Windows に標準で入っています）または PowerShell 7

## セットアップ

リリースはまだありません。ソースから使用します。

```powershell
git clone https://github.com/min-nano/homeskz-command-line-interface
cd homeskz-command-line-interface

# CLI をビルドする（Go 1.24 以降）
cd cli; go build -o ..\dist\hkz.exe .\cmd\hkz; cd ..

# ブリッジを起動する（HomesKZ2 を使うデスクトップで、別の端末から。Ctrl+C で停止）
powershell -NoProfile -ExecutionPolicy Bypass -File .\bridge\Start-HkzBridge.ps1
```

HomesKZ2.exe が `C:\HomesKZ\HomesKZ2.exe` 以外にある場合は、`-HomesKZExe <パス>`（または環境変数 `HKZ_EXE`）で指定します。

## 使用方法

```powershell
# ブリッジが動いているか
.\dist\hkz.exe status
# {"running":true,"spool":"C:\\Users\\me\\AppData\\Local\\hkz-cli\\spool"}

# ブリッジの版と HomesKZ2 が起動しているか
.\dist\hkz.exe call ping
# {"bridge_version":"0.0.0-dev","protocol":0,"pid":1234,"powershell":"5.1.22621.4391","homeskz_running":false}

# 使用できるツールの一覧（status が todo のものは未実装）
.\dist\hkz.exe tools

# 物件ファイルを開く。引数の JSON は - を指定して標準入力から渡すと、
# PowerShell の版による引用符の扱いの違いを気にせずに済む
'{"path":"C:\\work\\sample.HK5"}' | .\dist\hkz.exe call app.open -
# {"pid":5678,"path":"C:\\work\\sample.HK5"}

# ボタンを名前で押す（hkz-ui.ps1 の取り込み後に使用可能）
'{"name":"OK"}' | .\dist\hkz.exe call ui.press -
```

コマンド・指定・出力・終了コードは `hkz help` が正です。ツールごとの引数と結果は [docs/tools.md](docs/tools.md) にあります。

## ドキュメント

| 文書 | 内容 |
| --- | --- |
| [docs/design.md](docs/design.md) | 目的・方針・構成と、その理由 |
| [docs/protocol.md](docs/protocol.md) | CLI とブリッジの間の通信規則（スプール） |
| [docs/tools.md](docs/tools.md) | ツールの一覧と引数、`hkz-ui.ps1` の取り決め |
| [docs/roadmap.md](docs/roadmap.md) | 未実装・未確認の項目 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 開発への参加方法 |

## ライセンス

[Apache License 2.0](LICENSE)。[NOTICE](NOTICE) も参照してください。
「ホームズ君」「HomesKZ」は各権利者の名称・商標であり、本プロジェクトは対象のソフトウェアを示すためにのみ使用しています。
