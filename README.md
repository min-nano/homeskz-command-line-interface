# homeskz-command-line-interface

**インテグラル社の木造構造計算ソフト「ホームズ君構造EX」（HomesKZ2）を、Windows PowerShell から操作するための非公式ツールです。**
シェルスクリプトや他のプログラム、AI エージェントから、物件ファイルを開く・（今後）IFC を取り込んで計算し帳票を出力する、といった作業を 1 コマンドずつ実行できます。

> [!IMPORTANT]
> - **非公式のプロジェクトです。** 株式会社インテグラルとは関係がなく、同社の承認や支援を受けていません。本ツールに関するお問い合わせを同社へ送らないでください。
> - **ホームズ君構造EX は同梱していません。** 利用者ご自身が正規にライセンスを受けた製品を、その使用許諾の範囲で使用してください。
> - **ネイティブ形式（.HK5）の解析・リバースエンジニアリングは行いません。** 本ツールは画面の操作（UI Automation / MSAA）と、製品が備える IFC の読込・帳票の出力機能のみを使用します。
> - 開発中です（[ロードマップ](docs/roadmap.md)）。計算と帳票は建築基準法の壁量計算・偏心率、IFC 読込は 3 階建てまで、ほかに物件の保存と IFC の出力に対応しています（一部は実機での確認待ち）。

English: An unofficial PowerShell module for Integral's HomesKZ (ホームズ君構造EX) structural design software on Windows. It drives the application through UI Automation; it does not include HomesKZ and does not parse its native file format. You need your own licensed copy. Documentation is mainly in Japanese; issues and pull requests in English are welcome.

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
- ホームズ君構造EX Ver.5.16A（HomesKZ2.exe 5.1.6.1）で開発しています。他の版では画面の構成が異なる場合があります
- Windows PowerShell 5.1（Windows に標準で入っています）。PowerShell 7 は対象外です
- HomesKZ2 を操作するデスクトップのセッションで実行してください。ssh などの別のセッションからは窓を操作できません

## セットアップ

リリースはまだありません。ソースから使用します。

```powershell
git clone https://github.com/min-nano/homeskz-command-line-interface
cd homeskz-command-line-interface
Import-Module .\HomesKZ
```

HomesKZ2.exe が `C:\HomesKZ\HomesKZ2.exe` 以外にある場合は、`-Exe <パス>`（または環境変数 `HKZ_EXE`）で指定します。

## 使用方法

```powershell
# 物件ファイルを開く（起動画面の［起動］と「データを開きました。」の OK まで行う）
Open-HkzProject C:\work\sample.HK5
# ProcessId Path                  Title
# --------- ----                  -----
#      5678 C:\work\sample.HK5    ホームズ君「構造EX」 Ver5.16A - [sample.HK5]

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

# IFC2x3（2 階建て）を新しいデータに読み込む
Import-HkzIfc C:\work\house.ifc -Storeys 2

# 保存せずに HomesKZ2 を終了する
Close-HkzProject -DiscardChanges

# 一覧と説明
Get-Command -Module HomesKZ
Get-Help Import-HkzIfc -Full
```

失敗したときは例外を投げます。HomesKZ2 が想定しないメッセージを出したときは、その文を例外のメッセージにします。各コマンドの詳細と、実機で確認した手順は [docs/tools.md](docs/tools.md) にあります。

## ドキュメント

| 文書 | 内容 |
| --- | --- |
| [docs/design.md](docs/design.md) | 目的・方針・構成と、その理由 |
| [docs/tools.md](docs/tools.md) | コマンドの一覧と、実機で確認した画面の手順 |
| [docs/roadmap.md](docs/roadmap.md) | 未実装・未確認の項目 |
| [docs/survey.md](docs/survey.md) | 実機で画面の手順を調べる方法 |
| [docs/review.md](docs/review.md) | PR の自動レビュー（Claude。`review.yml`）の動作と初回の設定 |
| [docs/outsider-review.md](docs/outsider-review.md) | 外部の利用者から見た分かりやすさの定期確認（結果は `外部ユーザー視点` のラベルの issue） |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 開発への参加方法 |

## ライセンス

[Apache License 2.0](LICENSE)。[NOTICE](NOTICE) も参照してください。
「ホームズ君」「HomesKZ」は各権利者の名称・商標であり、本プロジェクトは対象のソフトウェアを示すためにのみ使用しています。
