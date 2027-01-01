# homeskz-command-line-interface

**インテグラル社の木造構造計算ソフト「ホームズ君構造EX」（HomesKZ2）を、Windows PowerShell から操作するための非公式ツールです。**
シェルスクリプトや他のプログラム、AI エージェントから、物件ファイルを開く、IFC を読み込む、計算して帳票を PDF に出力する、といった作業を 1 コマンドずつ実行できます。

> [!IMPORTANT]
> - **非公式のプロジェクトです。** 株式会社インテグラルとは関係がなく、同社の承認や支援を受けていません。本ツールに関するお問い合わせを同社へ送らないでください。
> - **ホームズ君構造EX は同梱していません。** 利用者ご自身が正規にライセンスを受けた製品を、その使用許諾の範囲で使用してください。
> - **ネイティブ形式（.HK5）の読み書きも、製品のプログラムの解析（逆コンパイル・逆アセンブルなど）も行いません。** 本ツールは画面の操作（UI Automation / MSAA）と、製品が備える IFC の読込・帳票の出力機能のみを使用します。
> - 開発中です。まだできないことは [ロードマップ](docs/roadmap.md) にあります。計算結果と帳票の内容は、必ず設計者が確認してください。

English: An unofficial PowerShell module for Integral's HomesKZ (ホームズ君構造EX) structural design software on Windows. It drives the application through UI Automation; it does not include HomesKZ and does not read or write its native file format. You need your own licensed copy. Documentation is mainly in Japanese; issues and pull requests in English are welcome.

## できること

| 分類 | 内容 |
| --- | --- |
| 物件の操作 | 開く・保存する・閉じる |
| IFC | IFC2x3 の読込（平屋〜3 階建て）と出力 |
| 計算と帳票の PDF | 建築基準法（壁量・壁の配置・柱の小径・接合部）、住宅性能表示（耐震等級など）、梁せい計算、許容応力度計算、確認申請の図書 |
| 計算の条件の入力 | 荷重・外力・屋根・基礎の仕様など。構造区画・基礎伏図・屋根の自動入力 |
| 図の編集 | 耐力壁・柱・開口・梁・屋根・パラペット・基礎梁・アンカーボルトなどの追加・変更・削除 |

3 階建てで使える計算は許容応力度計算と梁せい計算だけです（HomesKZ2 の制限）。全てのコマンドは [コマンドの一覧](docs/tools.md) にあります。

## しくみ

```
  あなたのスクリプト・AI エージェント
     │  Open-HkzProject などのコマンド（結果はオブジェクトで返る）
     ▼
  HomesKZ モジュール（HomesKZ/。HomesKZ2 と同じデスクトップのセッションで実行）
     │  Win32 / UI Automation / MSAA で HomesKZ2 の窓だけを操作
     ▼
  HomesKZ2.exe
```

ホームズ君構造EX には公開の SDK・API・CLI がないため、画面の操作で実現します。ホームズ君シリーズは Windows でしか動かないので、Windows に標準で入っている Windows PowerShell 5.1 のモジュール 1 つにまとめています（[設計](docs/design.md)）。

## 動作環境

- Windows 10 / 11（開発は ARM64 版 Windows 上の x64 エミュレーションで動く HomesKZ2 で行っています）
- ホームズ君構造EX **Ver.5.20**（HomesKZ2.exe 5.2.0.0）。初めのコマンドは Ver.5.16A（5.1.6.1）でも確認しましたが、図の編集などの後から加えたコマンドは Ver.5.20 だけで確認しています。他の版では画面の構成が異なり、動かない場合があります
- HomesKZ2 の起動ライセンス（USB キーかネットワークキー）
- 画面の表示倍率 100 %（125 % でも確認しています。他の倍率は未確認です）
- Windows PowerShell 5.1（Windows に標準で入っています）。PowerShell 7 は対象外です
- HomesKZ2 を操作するデスクトップのセッションで実行してください。ssh などの別のセッションからは窓を操作できません

## セットアップ

リリースはまだありません。ソースから使用します。

```powershell
git clone https://github.com/min-nano/homeskz-command-line-interface
cd homeskz-command-line-interface
Import-Module .\HomesKZ
```

PowerShell を開き直したときは、同じフォルダに移ってもう一度 `Import-Module .\HomesKZ` を実行します（または `Import-Module C:\tools\homeskz-command-line-interface\HomesKZ` のように絶対パスで指定します）。

### 「スクリプトの実行が無効になっているため…」と出たとき

Windows の初期設定では、PowerShell はモジュールを読み込みません。`Get-ExecutionPolicy` で確かめ、`Restricted` なら、次のどちらかを実行してからやり直してください。

```powershell
# この利用者の設定を変える（1 回だけ行えばよい）
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned

# 設定を残さず、今の PowerShell だけで許可する（開くたびに行う）
Set-ExecutionPolicy -Scope Process Bypass
```

会社の設定（グループ ポリシー）で決められているときは変えられません。管理者に確認してください。

### Git を使わずに ZIP で入手するとき

GitHub の［Code］>［Download ZIP］で入手したファイルには、インターネットから入手した印が付きます。そのままでは、`RemoteSigned` でも「デジタル署名されていません」となり読み込めません。次のどちらかで印を外してください。

- 展開する前に、ZIP ファイルのプロパティで「許可する」にチェックを入れて［OK］を押す
- 展開した後に、そのフォルダで `Get-ChildItem -Recurse | Unblock-File` を実行する

ZIP を展開したフォルダの名前は `homeskz-command-line-interface-main` になります。

### HomesKZ2.exe の場所

HomesKZ2.exe が `C:\HomesKZ\HomesKZ2.exe` 以外にある場合は、`-Exe <パス>`（または環境変数 `HKZ_EXE`）で指定します。

## 使用方法

```powershell
# 物件ファイルを開く（起動画面の［起動］と「データを開きました。」の OK まで行う）
Open-HkzProject C:\work\sample.HK5
# ProcessId Path                  Title
# --------- ----                  -----
#      5678 C:\work\sample.HK5    ホームズ君「構造EX」 Ver5.20 - [sample.HK5]

# 建築基準法の壁量計算の［判定］を行い、帳票を PDF にする
Invoke-HkzCalc
Export-HkzReport C:\work\out\report.pdf

# 偏心率の判定と帳票
Invoke-HkzCalc -Calculation 偏心率
Export-HkzReport C:\work\out\ecc.pdf -Calculation 偏心率

# モデルを IFC2x3 に出力する（Vectorworks などに読み込む）
Export-HkzIfc C:\work\out\model.ifc

# 上書き保存
Save-HkzProject

# IFC2x3（2 階建て）を新しいデータに読み込む。IFC の階の名前は -Levels で指定する（下記）
Import-HkzIfc C:\work\house.ifc -Storeys 2 -Levels @{
    '土台天端' = '土台'; '1階床' = '1階'; '2階床梁天端' = '2階梁'; '2階床' = '2階'; '2階小屋梁天端' = '小屋'
}

# 保存せずに HomesKZ2 を終了する
Close-HkzProject -DiscardChanges

# 一覧と説明
Get-Command -Module HomesKZ
Get-Help Import-HkzIfc -Full
```

- **自分の IFC を読み込む前に**、[IFC に求められること](docs/tools.md#ifc-に求められること) を確かめてください。階の名前の対応（`-Levels`）と、910 mm ごとの通り芯などの条件があります。
- **順番に決まりがあるコマンドや、前の入力を消すコマンドがあります。** 計算書を出すまでの通しの例は [目的ごとの手順](docs/guide.md) にあります。
- `-Path` には、絶対パスと今のフォルダからの相対パスのどちらも使えます。`-WhatIf` を付けると、HomesKZ2 を操作せずに何をするかを表示します。
- 失敗したときは例外を投げます。HomesKZ2 が想定しないメッセージを出したときは、その文を例外のメッセージにします。対処は [困ったとき](docs/tools.md#困ったとき) にあります。

## ドキュメント

| 文書 | 内容 |
| --- | --- |
| [docs/guide.md](docs/guide.md) | 目的ごとの手順（計算書を出すまでの順番と、実行すると消えるもの） |
| [docs/tools.md](docs/tools.md) | コマンドの一覧・IFC の条件・困ったとき |
| [docs/roadmap.md](docs/roadmap.md) | 未実装・未確認の項目 |
| [docs/design.md](docs/design.md) | 目的・方針・構成と、その理由 |

開発者向け:

| 文書 | 内容 |
| --- | --- |
| [docs/screens.md](docs/screens.md) | コマンドが画面をどう操作するかと、実機で確認した内容 |
| [docs/survey.md](docs/survey.md) | 実機で画面の手順を調べる方法 |
| [docs/review.md](docs/review.md) | PR の自動レビュー（Claude。`review.yml`）の動作と初回の設定 |
| [docs/outsider-review.md](docs/outsider-review.md) | 外部の利用者から見た分かりやすさの定期確認（結果は `外部ユーザー視点` のラベルの issue） |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 開発への参加方法 |

## ライセンス

[Apache License 2.0](LICENSE)。[NOTICE](NOTICE) も参照してください。
「ホームズ君」「HomesKZ」は各権利者の名称・商標であり、本プロジェクトは対象のソフトウェアを示すためにのみ使用しています。
