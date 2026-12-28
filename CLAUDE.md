# CLAUDE.md

本リポジトリで作業するエージェント向けの規約です。人向けの規約は [CONTRIBUTING.md](CONTRIBUTING.md) にあり、ここにも全て適用されます。

## 概要

インテグラル社のホームズ君構造EX（HomesKZ2）を外部から操作する非公式の PowerShell モジュール（`HomesKZ/`）です。Windows PowerShell 5.1 だけを対象とし、HomesKZ2 と同じデスクトップのセッションで動きます。目的と決定事項は [docs/design.md](docs/design.md) が正です。

## 遵守事項

1. **.HK5 を解析・生成しない。** 製品のバイナリ（HomesKZ2.exe・DLL）を逆コンパイル・逆アセンブルしない。操作は画面（Win32 / UI Automation / MSAA）と、製品が備える入出力機能（IFC 読込・帳票の出力）のみ。
2. **製品やその出力をリポジトリに含めない。** スクリーンショット・帳票・物件ファイル・製品のファイルの複製を、コミット・issue・pull request に含めない。
3. **HomesKZ2 のプロセスの窓だけを操作する。** 他のアプリの窓・デスクトップ全体への入力（`SendInput`・座標だけを指定したクリックなど）を行わない。独自に描画された部品には、その窓を指定したメッセージ（`PostMessage` などのクリック・キー）を送る（docs/design.md）。
4. **確認していない操作は TODO のまま残す。** 実機で確認していない手順を「動く」と記載しない。そのコマンドは `NotImplementedException` を投げるだけにする。確認したら [docs/roadmap.md](docs/roadmap.md) から外し、確認した版を docs/tools.md・docs/screens.md に記載する。
5. **コマンドを変更したら、対になる文書と実装を同時に直す**（CONTRIBUTING.md「規約」）。
6. **コマンドは製品の 1 つの機能を 1 回行うだけにする**（docs/design.md「コマンドのプリミティブ性」）。

## pull request

- **PR は下書き（draft）で作成する。下書きの PR をレビュー準備完了の状態に変更する前に、必ずレビューのスキル（`/code-review`）でセルフレビューし、マージの妨げとなる指摘が無いことを確認する。** 妨げとなるのは `important` の指摘と、`severity` の無い指摘であり、`pre_existing` と `nit` は妨げとしない。妨げとなる指摘があれば修正してから再度レビューし、それが無くなるまで下書きのままにする。
- **レビュー準備完了の状態の PR に push する場合も、push の前に同様にセルフレビューし、妨げとなる指摘が無いことを確認してから push する。**
- レビュー準備完了の PR は `review.yml` が Claude で自動レビューし、判定（Approve / Request changes）を付与する（[docs/review.md](docs/review.md)）。自動レビューは `/code-review` の代替としない。自動レビューはこのファイルに照らして確認するため、リポジトリ固有の観点はここに記述する。
- 自動レビューの Approve は必須の承認として扱わない。実機でのみ確認できる変更は、実機での確認が別に必要である（遵守事項 4）。

## 実機（Windows VM）での作業

HomesKZ2 を使う確認は、HomesKZ2 がインストールされた Windows のデスクトップのセッションで、`Import-Module .\HomesKZ` してから行う。CI では HomesKZ2 を使えない。
