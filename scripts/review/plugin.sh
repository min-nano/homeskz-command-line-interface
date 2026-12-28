#!/usr/bin/env bash
# 自動レビュー（docs/review.md）に使用する code-review プラグインを、固定した commit から取り出す。
#
# 取得元（URL）と commit（COMMIT）はこのスクリプトに記述して固定する。取得元には tag も release も
# 無い。他のリポジトリ（portal・vectorworks-plugin-command-line-interface）は git の submodule で固定し
# Dependabot（gitsubmodule）に更新させているが、本リポジトリは SHA-256 のリポジトリであり、SHA-1 の
# 取得元を submodule として記録できない。そのため COMMIT は .github/workflows/review-plugin-update.yml が
# 週 1 回、取得元の main の最新の commit に更新する PR を作成する（docs/review.md「固定」）。
# 記録した commit から PLUGIN_PATH のみを DEST に取り出す。
#
# 取り出した後、プラグインのファイルが存在するかを確認する（置き場所が変更された commit に
# 更新した場合に、ここで停止する）。review.yml の setup ジョブが毎回これを実行して確認する。
#
# 使用方法（リポジトリのルートで実行する）:
#
#   scripts/review/plugin.sh "$RUNNER_TEMP/plugins"
#
# 標準出力には、取り出したプラグインのディレクトリのみを出力する。
set -euo pipefail

URL=https://github.com/anthropics/claude-plugins-official.git
COMMIT=c9308d8f85c0dd11919e9c9620743e5246980241
PLUGIN_PATH=plugins/code-review
REQUIRED=(.claude-plugin/plugin.json commands/code-review.md)

dest="${1:?usage: scripts/review/plugin.sh <destination>}"

url="$URL"
sha="$COMMIT"

# 取り出し先は取得元と同じ SHA-1 のリポジトリとする（git の既定。SHA-256 の本リポジトリの設定は
# 引き継がない）。
git init -q --object-format=sha1 "$dest"
git -C "$dest" sparse-checkout set "$PLUGIN_PATH"
git -C "$dest" fetch -q --depth 1 --filter=blob:none "$url" "$sha"
git -C "$dest" checkout -q FETCH_HEAD
echo "plugin: ${url%.git}/tree/${sha}/${PLUGIN_PATH}" >&2

plugin="$dest/$PLUGIN_PATH"
for file in "${REQUIRED[@]}"; do
	if [ ! -f "$plugin/$file" ]; then
		# 標準出力は呼び出し元が取り出し先として受け取るため、標準エラーに出力する。
		echo "::error::${PLUGIN_PATH}/${file} of the code-review plugin is missing at ${sha} of ${url}." \
			"The plugin may have moved; fix URL, COMMIT or PLUGIN_PATH of this script." >&2
		exit 1
	fi
done

echo "$plugin"
