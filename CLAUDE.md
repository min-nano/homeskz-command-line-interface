# CLAUDE.md

本リポジトリで作業するエージェント向けの規約です。人向けの規約は [CONTRIBUTING.md](CONTRIBUTING.md) にあり、ここにも全て適用されます。

## 概要

インテグラル社のホームズ君構造EX（HomesKZ2）を外部から操作する非公式の CLI です。Go の CLI（`cli/`）と、Windows のデスクトップのセッションで動く PowerShell のブリッジ（`bridge/`）が、スプール（[docs/protocol.md](docs/protocol.md)）で通信します。目的と決定事項は [docs/design.md](docs/design.md) が正です。

## 遵守事項

1. **.HK5 を解析・生成しない。** 製品のバイナリ（HomesKZ2.exe・DLL）を逆コンパイル・逆アセンブルしない。操作は画面（UI Automation / MSAA）と、製品が備える入出力機能（IFC 読込・帳票の出力）のみ。
2. **製品やその出力をリポジトリに含めない。** スクリーンショット・帳票・物件ファイル・製品のファイルの複製を、コミット・issue・pull request に含めない。
3. **`hkz-ui.ps1` は HomesKZ2 のプロセスの窓だけを操作する。** 他のアプリの窓・デスクトップ全体への入力（座標だけを指定したクリックなど）を行わない。
4. **確認していない操作は TODO のまま残す。** 実機で確認していない手順を「動く」と記載しない。ツールは `status = 'todo'` とし、`not_implemented` を返す。確認したら [docs/roadmap.md](docs/roadmap.md) から外し、確認した版を docs/tools.md に記載する。
5. **通信規則・ツールの表を変更したら、対になる文書と実装を同時に直す**（CONTRIBUTING.md「規約」）。
6. **CLI はプリミティブに保つ**（docs/design.md「CLI のプリミティブ性」）。

## 実機（Windows VM）での作業

HomesKZ2 を使う確認は、HomesKZ2 がインストールされた Windows で、ブリッジを起動して `hkz` から行う。CI では HomesKZ2 を使えない。
