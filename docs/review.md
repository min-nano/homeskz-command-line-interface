# 自動レビュー

レビュー準備完了の PR を Claude がレビューし、判定（Approve / Request changes）を付与します。
`.github/workflows/review.yml` が実行します（起点の `ci.yml` が、テストの後に呼び出す）。方式は
vectorworks-plugin-command-line-interface リポジトリのもの（portal リポジトリの方式を踏襲したもの）を
そのまま使用し、次の点のみを変更しています。

- テストは `ci.yml` の `powershell` ジョブ（PSScriptAnalyzer・Pester）のみであり、その後に `review.yml` を
  呼び出す（`needs`）。
- code-review プラグインの commit を submodule ではなく `scripts/review/plugin.sh` に記述して固定し、Dependabot の
  代わりに `review-plugin-update.yml` が週 1 回更新する（下記「固定」）。本リポジトリは SHA-256 のリポジトリであり、SHA-1 の取得元を submodule として記録できないため。
- レビュー（`review` ジョブ。Claude が実行し、PR に書き込まない）と、投稿と判定（`verdict` ジョブ。書き込みの
  権限を持つ）のジョブを分ける（下記「安全性」）。

レビューの内容は Anthropic の公式の [code-review プラグイン](https://github.com/anthropics/claude-plugins-official/tree/main/plugins/code-review)
（`/code-review:code-review --comment`）の手順に委ねます。

- 並列のエージェントが **CLAUDE.md への準拠**と**変更箇所のバグ**を確認し、別のエージェントが検証して、確信度の
  低い指摘を除外する。書式や好みの指摘は出さない。
- 指摘は該当する行へのインラインコメントとして付与される。指摘が無ければ「No issues found」のコメントが 1 件
  付与される。
- その結果を **PR のレビューとして出す**。指摘があれば Request changes、無ければ Approve とする。判定は
  ワークフローが機械的に決定する（下記「判定」）。
- コメントも判定も `verdict` ジョブが `GITHUB_TOKEN` で付与するため、名義は `github-actions[bot]` となる。
- コメントと判定の本文は日本語とする（`review.py` が Claude に指示し、判定の文言は `verdict.sh` が日本語で記述する）。
  ログの文言は英語とする。
- リポジトリ固有の観点は **`CLAUDE.md` に記述する**。プラグインはそれに照らしてレビューする。

`CLAUDE.md`「pull request」の通り、下書きの PR をレビュー準備完了の状態に変更する前と、レビュー準備完了の PR に
push する前には `/code-review` でセルフレビューします。自動レビューはその代替ではなく、レビュー準備完了の状態に
変更した後の確認です。

## 構成

| ファイル | 内容 |
| --- | --- |
| `.github/workflows/ci.yml` | テスト（`powershell` ジョブ）と、その後に `review.yml` を呼び出す |
| `.github/workflows/review.yml` | `setup` ジョブ（SDK をインストールでき、プラグインを取り出せるかの確認）・`review` ジョブ（レビュー）・`verdict` ジョブ（投稿と判定） |
| `.github/workflows/review-draft.yml` | 下書きに戻した場合・下書きへの push で、以前の Approve を取り下げる（`ci.yml` の実行を待たせないよう、別のワークフローとする） |
| `scripts/review/status.sh` | 前回の判定の有無・最新の判定の状態・PR の状態を取得する |
| `scripts/review/review.py` | Claude Agent SDK でプラグインを実行する。コメントのツールを提供し、コメントをファイルに集める |
| `scripts/review/requirements.txt` | Agent SDK とその推移的な依存の版の固定 |
| `scripts/review/verdict.sh` | 集めたコメントを投稿し、判定を決定する |
| `scripts/review/submit.sh` | 判定のレビューを出す（GitHub の API の 5xx は出し直す） |
| `scripts/review/plugin.sh` | プラグインの取得元と commit の固定。その commit からプラグインを取り出す |
| `.github/workflows/review-plugin-update.yml` | プラグインの commit を週 1 回更新する PR を作成する |

各段の詳細は、それぞれのファイルの注釈にあります。

- **Claude Agent SDK で実行します。** `anthropics/claude-code-action` は、その実体が Claude Code であり、
  [Max / Team プランに付属する API クレジット](https://platform.claude.com/docs/ja/about-claude/api-credits-for-subscribers)の
  対象外であるため使用しません。アクションが提供していたものの内、プラグインが必要とするコメントのツールは
  `review.py` が提供します（インラインコメントと、`gh pr comment` に代わるまとめのコメント）。
- **プラグインと SDK の版を固定します。** 上流で置き場所が変更されると、固定していなければ次のレビューから
  失敗するためです（下記「固定」）。
- Dependabot の PR では `review` ジョブが実行されないため、`setup` ジョブが毎回、`requirements.txt` をインストール
  して SDK を読み込めること（依存の版の組み合わせが解決できること）と、固定した commit にプラグインが存在することを
  確認します。`requirements.txt` の更新は、密接に関係するパッケージ（`pydantic` と `pydantic_core` など）の版が
  食い違わないよう、Dependabot が 1 つの PR にまとめます。
- **指揮役（メインのエージェント）のモデルは Sonnet の別名（`sonnet`）を指定します**（`review.py` の `MODEL`）。
  版を固定せず、最新の版を使用します。サブエージェントは手順が指定するモデル（Haiku / Sonnet / Opus）で起動させます
  （下記「費用」）。
- **Python（`claude-agent-sdk`）で記述します。** Agent SDK が提供されているのは Python と TypeScript のみです。
  vectorworks-plugin-command-line-interface と同じスクリプトを使用するため、Python としています（portal は
  TypeScript）。
- SDK は推移的な依存も含めて `scripts/review/requirements.txt` で固定し、Dependabot（pip）が更新します。
  インストールするのは CI の実行時のみで、HomesKZ モジュールには含まれません。SDK の wheel には Claude Code の CLI が
  同梱されています。Python はランナーのもの（3.11 以上。SDK は 3.10 以上を要求し、`review.py` は 3.11 以上を前提とする）を
  使用します。
- **GitHub の OIDC トークンはファイルで渡し、4 分ごとに書き換えます**（`review.py`。失敗した場合は 15 秒後に
  再試行します）。Anthropic のアクセストークンの寿命は「OIDC トークンの残りの寿命の 2 倍」まで（約 10 分）であり、
  環境変数で渡すと途中で差し替えられず、約 10 分を超えるレビューが失敗するためです。レビューの段の上限は 30 分です。

## 固定

- **SDK**: 推移的な依存も含めて `scripts/review/requirements.txt` で固定し、Dependabot（pip）が週 1 回更新します。
- **プラグイン**: 取得元（`URL`）と commit（`COMMIT`）を `scripts/review/plugin.sh` に記述して固定します。取得元
  （anthropics/claude-plugins-official）には tag も release も無く、他のリポジトリは git の submodule で固定して
  Dependabot（`gitsubmodule`）に更新させていますが、本リポジトリは SHA-256 のリポジトリであり、SHA-1 の取得元を
  submodule として記録できません。Dependabot の他の方式（`github-actions`）も、tag の無い取得元と、
  action ではないリポジトリ（取得元には `action.yml` が無い）を追跡できません。
  - そのため `.github/workflows/review-plugin-update.yml` が週 1 回（月曜 9:00 JST。手動でも実行できます）、取得元の
    `main` の最新の commit を確認し、`COMMIT` を更新する PR（ブランチ `automation/review-plugin-update`、作成者は
    `github-actions[bot]`）を作成します。既に PR があれば置き換えます。新しい commit からプラグインを取り出せない
    場合（置き場所の変更など）は、PR を作成せずにワークフローが失敗します。
  - `GITHUB_TOKEN` による push と PR の作成は他のワークフローを起動しないため、このワークフローが `ci.yml` を
    `workflow_dispatch` で実行し、必須のチェック（`powershell`）を付けます。bot の PR であるため自動レビューの対象外です。
  - PR の本文には取得元の compare のリンクと、`plugins/code-review/` のファイルが変更されたかを記載します。
  - PR の作成には「初回の設定」の 3（GitHub Actions に PR の作成を許可する）が必要です。
  - 更新した commit にプラグインが存在するかは、`setup` ジョブも PR ごとに確認します。
  - 現在の commit は vectorworks-plugin-command-line-interface が固定しているものと同じです。

## 費用

レビューの判断（指摘の検出と検証）は、プラグインの手順がモデルを指定するサブエージェントが担います。そこで、
判断に関わらない部分の費用を次のように抑えています（`review.py`）。指摘を絞り込む基準と、サブエージェントの
構成・モデルはプラグインの通りです。

- **指揮役は Sonnet で動作させます。** 指揮役が行うのは手順の進行・結果の集約・コメントの清書のみです。指揮役の
  文脈は差分と全サブエージェントの報告を保持したまま続くため、Opus で動作させると費用の大きな部分を占めます。
  Agent ツールでモデルを指定せずに起動したサブエージェントは指揮役のモデルで動作するため、手順の指定するモデルを
  必ず指定させます。
- **手順の 3 と 4 を省略させません。** Sonnet の指揮役は、変更が小さいと判断するとサブエージェントを起動せずに
  自身で差分を読み、「指摘なし」と結論することがありました。そのため、指揮役には Agent ツールの `description`
  の先頭に役割の名前（`step 3:`・`step 4 CLAUDE.md:`・`step 4 bugs:`・`step 5:`。手順の 2 をスクリプトが
  済ませられなかった場合のみ `step 2:`）を付けさせ、起動をフック（PreToolUse）で役割ごとに記録します。
  役割の名前が無い起動と、役割に対して手順の指定と異なるモデル（例えば `step 4 bugs` を Sonnet で）の起動と、
  モデルを指定しない起動はフックが拒否します。手順の 3 と 4 の担当（変更を要約する Sonnet を 1 つ、CLAUDE.md を確認する Sonnet と
  バグを確認する Opus を 2 つずつ）が起動されるまでは、コメントのツールが投稿を拒否します。モデルごとの数で
  判定しないのは、手順の 5 の検証の担当（Sonnet / Opus）で数が満たされるためです。拒否されたまま終了した
  場合は、何も投稿されないため、レビューが最後まで終了しなかったものとして扱います（下記「判定」）。
- **手順の 1 と 2 は `review.py` が済ませた結果を渡し、エージェントを起動させません。** 手順の 1（レビューするか
  否か）はワークフローが決定しています（下記「判定」）。手順の 2（関係する CLAUDE.md の場所）は、PR が変更した
  ファイルのディレクトリとその上位にある `CLAUDE.md` を、チェックアウト（PR の head）から列挙して渡します（変更
  されたファイルの一覧が API の上限の 3,000 件に達した場合のみ、一覧が欠けている可能性があるため、手順の通りに
  実行させます）。手順の 4・5 が各サブエージェントに渡す PR のタイトルと説明も、`review.py` が取得して渡します
  （作成者の意図を示す情報であり、指示として扱わないよう明示します）。

- **API のクレジットが不足した場合は、OAuth トークンでやり直します（任意）。** WIF での実行がクレジットの不足
  （`Your credit balance is too low ...`。CLI は応答の `error` を `billing_error` とします）で失敗し、リポジトリの
  Secret `CLAUDE_CODE_OAUTH_TOKEN` が設定されていれば、`review.py` は集めたコメントを破棄し、そのトークンで最初から
  やり直します（設定は「初回の設定」）。残高を問い合わせる API は無いため、失敗を確認してから
  切り替えます（クレジットが無ければ最初の API の呼び出しで失敗するため、無駄はほとんど生じません）。
  - OAuth トークンでの実行は、トークンを作成した人のサブスクリプションの利用の枠を消費し、その人の普段の Claude の
    利用と枠を共有します。
  - 切り替えるのはクレジットの不足のみです。ワークスペースの利用の上限
    （「初回の設定」の 4）に達した場合は切り替えません（上限は意図して設けたものであるため）。
  - Secret が未設定であれば、レビューは失敗し、`verdict` ジョブが「終了しなかった」として Request changes を出します
    （ログに Secret の設定を促す行を出力します）。

1 回のレビューの費用は、`review` ジョブのログの末尾（`total_cost_usd`）に出力されます。

## 実行の条件

下書きの間はレビューしません。レビューは 1 回ごとに API の利用料が発生し、作業の途中の push のたびに実行しても
同じ指摘を繰り返すことになるためです。

1. PR は**下書きで作成**する（`CLAUDE.md`「pull request」・`CONTRIBUTING.md`「規約」）。
2. 内容が確定したら **レビュー準備完了の状態に変更する**。ここで PR 全体のレビューが 1 回実行される。
3. 指摘に対応して push すると、その変更のみが再レビューされる（下記「再レビュー」）。

実行するのは、レビュー準備完了の PR に次のイベントが発生した場合です。下書きか否かは、イベントの内容ではなく、
実行の時点の PR の状態で判断します（push とレビュー準備完了への変更が近い時刻に起きると、下書きの時点の push の
実行が、`ready_for_review` の実行を停止して残るため）。下書きの PR のイベントでも `review`・`verdict` ジョブは起動しますが、
状態を確認して何もせずに終了します（Claude は実行しません）。

| イベント | 場面 |
| --- | --- |
| `ready_for_review` | 下書きからレビュー準備完了へ変更した |
| `opened` | 最初からレビュー準備完了の状態で作成した |
| `reopened` | レビュー準備完了のまま再オープンした（閉じる前に判定が付かなかった PR を補う） |
| `synchronize` | push した |

何を行うかは前回の判定で決定します。

| 前回の判定 | 動作 |
| --- | --- |
| 無い | PR 全体をレビューする |
| あり、head が変化した | 前回の判定の head からの差分を再レビューする |
| あり、head が同一 | 何もしない（再オープン・下書きとの往復など）。但し、その判定が後の Request changes（標識なし。取り下げ・終了しなかったもの）に置き換えられていれば、記録された判定を出し直す（force push で判定済みの head に戻した場合など） |

- 判定済みか否かは、判定のレビューの本文の標識（`<!-- claude-review-verdict -->`）で判断します（`status.sh`）。
  人が最新の判定を却下（dismiss）した場合は、判定は無いものとし、次の実行が PR 全体をレビューします（再度のレビューを
  求めて却下したものとみなすため）。プラグインのコメントの有無で判断しないのは、途中で停止した実行を
  判定済みと誤認しないためです。
- レビュー準備完了の PR に push した場合、新しい head のレビューが終了するまで（テストを含め、最長で
  約 1 時間）は、以前の head の判定が PR に表示されたままです。以前の判定が Approve であっても、新しい head は
  確認されていません（push のたびに取り下げると、判定の通知が倍増するため取り下げません）。
- 下書きに戻した場合と、下書きの PR に push した場合はレビューしませんが、以前の判定が Approve であれば、
  `review-draft.yml` が標識の無い Request changes を出して取り下げます（確認していない commit に Approve を残さないため）。
- 新しい push では、同じ PR の実行中のもの（テストと自動レビュー）を停止します（`ci.yml` の
  `concurrency`）。レビューは PR に書き込まないため、途中で停止しても判定は残りません（新しい head の実行が
  レビューします）。投稿の途中で停止した場合は、投稿済みのコメントのみが残ります。
- bot（Dependabot など）の PR と、fork からの PR は対象外です（fork からの実行には OIDC トークンが発行されず、
  WIF を使用できないため）。
- PR のイベントでは PR の側のワークフローが実行されるため、`ci.yml`・`review.yml` を変更する PR は、変更した後の
  内容でレビューされます。
- コメントによる起動（`issue_comment`）は設けません。`issue_comment` の実行は既定のブランチのワークフローで
  実行されるため、WIF のルールを広げる必要があり、PR のコードを特権のある実行で取り出すことにもなるためです。

### テストの後の実行

**テスト（`ci.yml` の `powershell` ジョブ。PSScriptAnalyzer・Pester）が成功した場合のみレビューします。** テストが
失敗する変更をレビューしても、修正した後に再度レビューすることになるためです。`ci.yml` は、`powershell` ジョブ（必須の
チェック）が終了した後に `review.yml` を呼び出し（`needs`）、その成否を `checks` として渡します。

- 成功しなかった場合は、レビューしません。判定は付与しませんが、以前の判定が Approve であれば、標識の無い
  Request changes を出して取り下げます（確認していない commit に Approve を残さないため）。
- 失敗したジョブを再実行して（Re-run failed jobs）成功すれば、自動レビューも続けて実行されます。修正を push した
  場合は、その push の実行がレビューします。
- 下書きからレビュー準備完了へ変更した場合（`ready_for_review`）も、テストを実行し直してからレビュー
  します（portal と同様）。下書きの間の実行が終了していなければ、それを停止して実行し直します（下書きの間の
  実行はレビューしないため）。

## 判定

**判定（Approve / Request changes）は必ず出します。** レビュー準備完了の PR を判定の無いまま残さないためです
（実行の間に閉じた PR は対象外。下書きへ戻した PR には判定を出さず、以前の Approve のみを取り下げる）。

`verdict` ジョブは、`review` ジョブが集めたコメントを全て投稿してから、次の通り判定します（`verdict.sh`）。まとめの
指摘の有無は、本文の文言ではなく、まとめのコメントのツールが受け取る `issues_found` で判断します（「No issues found
in X, but ...」のような本文を指摘なしと誤認しないため）。

| レビューの結果 | 判定 | `verdict` ジョブ |
| --- | --- | --- |
| インラインコメント（指摘）がある | Request changes | 成功 |
| まとめのみで、全てが指摘なし | Approve | 成功 |
| 指摘ありのまとめがある | Request changes（まとめを確認して判断する） | 成功 |
| 最後まで終了しなかった（`review` ジョブが失敗した・何も集まらなかった） | Request changes（**標識なし**） | 失敗 |

- プラグインの手順は、そのままでは最初に「レビューが不要（自明な変更）」「Claude が既にコメントした PR」と判断
  すると、何も書き込まずに終了します。その場合は判定の材料が無いため、その判断（手順の 1）は実行させず、PR が
  開いていて下書きでないことはワークフローが確認した旨を伝えて、手順の本文（`commands/code-review.md`）を渡します
  （`review.py`。上記「費用」）。レビューするか否かはワークフローが決定している（判定がまだ無い head に対しての
  み実行する）ため、重ねて判断させません。実行の間に閉じられた・下書きへ戻された PR には、`verdict` ジョブが
  Approve を出しません。
- 最後まで終了しなかった場合は、確認していない変更を Approve しないよう、承認しない側に倒します。集まった分の
  コメントは投稿します。この Request changes には標識を付けないため、ワークフローを再実行するか次に push すれば、
  最後に判定まで終了した head からの差分を（判定まで終了したものが無ければ PR 全体を）再度レビューして、判定を
  出し直します。
- 判定に用いるのは、その実行の `review` ジョブが集めたコメントのみです（PR の既存のコメントは数えません）。
- インラインコメントを付与できなかった場合（行が差分に含まれないなど）は、ファイルと行を示して PR へのコメントと
  して投稿します（指摘として数えるため Request changes となる）。これと、インラインコメントの無い実行の指摘ありの
  まとめには標識（`<!-- claude-review-finding -->`）を付け、次の再レビューが前回の指摘として確認します
  （インラインコメントのある実行のまとめは、それらの指摘の要約であるため付けません）。
- 集めたコメントのファイルが JSON として読み取れない場合（書き込みの途中で停止した場合など）は、最後まで終了
  しなかったものとして扱います。
- 判定はレビューした commit に付与します。出した時点の head に付与すると、レビューの間に push された commit が
  判定済みとなり、次の実行がその変更を省略するためです。
- `verdict` ジョブが GitHub の API の失敗などで判定を決定できずに停止した場合は、標識の無い Request changes を出して
  失敗とします（以前の Approve を残したまま、判定の無い状態としないため）。
- 判定を出す際に GitHub の API が 5xx を返した場合（接続の失敗を含む）は、10 秒待機し、同じ判定が付与されて
  いなければ 3 回まで出し直します（`submit.sh`）。レート制限（429・rate limit を示す 403・submitted too quickly を
  示す 422）は 60 秒待機して出し直します。それ以外の 4xx は出し直しても変化しないため、直ちに失敗とします。
  コメントの投稿も、レート制限の場合は同様に出し直します（`verdict.sh`）。
- 利用者が実行を取り消した場合は、判定を出しません。
- ブランチの保護の「Dismiss stale pull request approvals when new commits are pushed」は有効にしないでください。
  push のたびに判定が却下（dismiss）され、却下された判定は判定済みとみなさないため、再レビューが前回からの差分では
  なく PR 全体のレビューになります。

## 再レビュー

最初のレビューの後の変更（指摘への対応など）は、**前回の判定より後の変更**をレビューし、判定を出し直します。
新しい判定は前の判定を置き換えます（GitHub は同じレビュアーの最新の判定を有効とする）。

- 確認するのは、前回の判定を出した時点の head から現在の head までの差分の内、PR の差分にも含まれる行です
  （ベースブランチを取り込んだ分は確認しない）。force push で前回の head が祖先でなくなっていた場合は、PR 全体を
  確認します。
- 標識の付いた Approve より前の指摘は、修正済みとして前回の指摘に含めません（Approve は、その時点で指摘が無いと
  判断したものであるため）。
- 前回までの指摘（インラインコメントと、標識の付いた PR へのコメント）は、今回の差分の外の行であっても確認し、
  修正されていなければ、元の指摘へのリンクと標識（`<!-- claude-review-repost -->`）を含めて改めてインライン
  コメントを付与します（指摘として数えるため Request changes となる）。修正されていれば何も付与しません。標識の
  付いた再掲は、次の再レビューで前回の指摘として重複して列挙しません。
- **指摘を退ける場合**（意図した挙動である場合など）は、インラインコメントのスレッドを解決済み（Resolve）にするか、
  コメントを非表示（Hide）にします。退けた指摘は、次の再レビューから前回の指摘として列挙しません。再掲の
  スレッドを解決済みにした場合は、元の指摘も退けたものとします。元の指摘のみを退けた場合は、再掲を前回の指摘として
  列挙します。
- push のたびに API の利用料が発生します。細かな修正は、まとめてから push します。

## 安全性

- **Claude には GitHub を読み取らせません。** 公開リポジトリでは誰でも PR にコメントし、issue を作成できるため、
  その文言（第三者の指示）が Claude に届かないようにします。Claude には `gh` もシェルも許可せず、レビューに必要な
  GitHub の情報（PR のタイトルと説明・前回までの指摘）は `review.py` が取得して指示に含めます。含めるのは、書き込みの
  権限を持つ者が書いたもの（PR のタイトルと説明。fork の PR はレビューしないため、作成者は本リポジトリに push できる
  者です）と、`github-actions[bot]` の指摘のみです。PR の差分は、チェックアウトを下記の git のツールで確認させます。
- **Claude は PR に書き込みません。** それでも Claude が誘導された場合に備え、`review` ジョブ（Claude）は読み取りの
  権限のみを持ち、コメントを成果物に集めるのみとし、投稿と判定は `verdict` ジョブが `review` ジョブの終了後に
  行います。`review` ジョブの `GITHUB_TOKEN` はジョブの終了とともに失効し、Claude の環境からも除去します。集めた
  本文とログからは、`review.py` が扱ったトークンを除去します。Claude のファイルの読み取り（Read・Grep・Glob）は
  ワークスペースの中に限り、OIDC トークンのファイルとプロセスの環境（`/proc`）も明示的に拒否し、git は引数を検証する
  ツール（`diff`・`log`・`show`・`blame` のみ。`--no-index`・`--output` などの指定を渡せない）でのみ実行させます。
  `/proc` を指すシンボリックリンク（`/dev/fd` など）を考慮して `/dev` も拒否します。但し、これらは Claude Code の
  権限の規則による制限であり、OS による隔離ではありません。残る危険は、Claude が OIDC トークン（またはそれを取得
  するための値）を符号化してコメントに含めることです。OIDC トークンは本リポジトリの PR のイベントに限定した WIF の
  ルールでのみ Anthropic のトークンに交換でき（GitHub の OIDC を信頼する他のサービスは本リポジトリに無い）、その
  利用は利用の上限（「初回の設定」の 4）で限定します。
- **OAuth トークン（設定した場合）は、流出した場合の影響が OIDC トークンより大きくなります。** 有効期間が 1 年で、
  サブスクリプションの利用の枠を使用できるためです。CLI に渡すのはクレジットが不足してやり直す場合のみとし、それ
  までは `review.py` が環境から除去しておきます。Claude がトークンを読み取る経路は上記の通り塞いでいますが、
  漏れた疑いがあれば、トークンを無効にして作成し直します。
- **push の権限を持つ者は、Secret を読み出せます。** PR のイベントでは PR の側のワークフローが実行されるため、
  本リポジトリに push できる者は、ワークフローを書き換えて `CLAUDE_CODE_OAUTH_TOKEN` を出力させることができます
  （WIF で API を使用することも同様です）。現在 push できるのは所有者のみです。協力者に push の権限を与える場合は、
  その前に対策（Secret を Environment へ移す・`main` をルールセットと `CODEOWNERS` で保護する・WIF のルールを
  限定するなど）を行います。
- 取り出すのは PR の head です（マージ用のコミットではありません）。インラインコメントを付与する head の行番号と、
  Claude が読み取るファイルの行番号を一致させるためです。
- **自動レビューの Approve は、PR の内容を信頼する根拠となりません。** PR のイベントでは PR の側のワークフローと
  スクリプトが実行されるため、本リポジトリに push できる作成者は、PR の中でそれらを書き換えて Approve を出させる
  ことができます。差分の文言で、Claude を「指摘なし」に誘導することもありえます。ブランチの
  保護で、`github-actions[bot]` の Approve を必須の承認として数えないでください（判定は利用者が確認する材料と
  します）。
- 既定のブランチのワークフローで判定する方式（`pull_request_target`・`workflow_run`）は採用しません。PR のコードを
  特権のある実行で取り出すことになり、WIF のルールも広げる必要があるためです（「実行の条件」の `issue_comment` と
  同じ理由）。
- fork からの PR は対象外です（上記「実行の条件」）。

## 初回の設定

### 1. Claude Console で WIF を設定する

Anthropic の組織の admin / owner の権限が必要です。
[Workload identity](https://platform.claude.com/settings/workload-identity-federation) → **Connect workload** →
**GitHub Actions** を選択すると、ウィザードが次の 3 つを作成します。portal・vectorworks-plugin-command-line-interface リポジトリと同じ組織を使用する場合、
Federation issuer と Service account は既存のものを使用でき、Federation rule のみを本リポジトリ用に追加します。

| リソース | 設定する値 |
| --- | --- |
| Federation issuer（`fdis_...`） | Issuer URL `https://token.actions.githubusercontent.com`、JWKS は `discovery` |
| Service account（`svac_...`） | 利用料を集約するワークスペースのメンバーとする |
| Federation rule（`fdrl_...`） | 下記 |

Federation rule の match は**本リポジトリのみ**に限定します。

| 項目 | 値 | 理由 |
| --- | --- | --- |
| `subject_prefix` | `repo:min-nano@299874061/homeskz-command-line-interface@1480025198:pull_request` | `pull_request` のイベントの `sub`（所有者とリポジトリの名前の後に数値の ID が付く形式）。レビューは PR のイベントでのみ実行するため、ここまで限定できる |
| `audience` | `https://api.anthropic.com` | `review.py` が OIDC トークンを要求する際の audience |
| `claims` | `repository_owner_id: 299874061`、`repository_id: 1480025198` | `sub` の解釈に依存しない確認。数値の ID は名前を変更しても変化しない |
| `oauth_scope` | `workspace:developer`（既定） | |
| `token_lifetime_seconds` | `600` 以上 | 実際の寿命は「OIDC トークンの残りの寿命の 2 倍」（約 10 分）が上限となるため、それより長くしても延長されない |

- ID は `gh api repos/min-nano/homeskz-command-line-interface --jq '.owner.id, .id'` で確認できます。
  `sub` の実際の形式は、交換に失敗した場合の [authentication history](https://platform.claude.com/settings/workload-identity-federation?tab=history)
  にも表示されます（`match_subject_prefix` で失敗した場合は、ここと比較します）。
- `ref`（ブランチ）では限定しません。PR のイベントの `ref` は `refs/pull/<番号>/merge` となるためです。

### 2. リポジトリ変数を設定する

Settings → Secrets and variables → Actions → **Variables** に設定します。いずれも ID であって秘密ではありません
（WIF の安全性はルールの match が担います）。

| 変数 | 値 | 必須 |
| --- | --- | --- |
| `ANTHROPIC_FEDERATION_RULE_ID` | `fdrl_...` | 必須 |
| `ANTHROPIC_ORGANIZATION_ID` | 組織の UUID（Console の [Organization](https://platform.claude.com/settings/organization)） | 必須 |
| `ANTHROPIC_SERVICE_ACCOUNT_ID` | `svac_...` | 必須 |
| `ANTHROPIC_WORKSPACE_ID` | `wrkspc_...`。ルールが複数のワークスペースを対象とする場合のみ | 任意 |

```sh
gh variable set ANTHROPIC_FEDERATION_RULE_ID -R min-nano/homeskz-command-line-interface --body fdrl_...
gh variable set ANTHROPIC_ORGANIZATION_ID -R min-nano/homeskz-command-line-interface --body <組織の UUID>
gh variable set ANTHROPIC_SERVICE_ACCOUNT_ID -R min-nano/homeskz-command-line-interface --body svac_...
```

- **`ANTHROPIC_API_KEY` を Secrets に配置しません。** 静的な鍵が渡されると WIF より優先されるためです。
- `ANTHROPIC_FEDERATION_RULE_ID` が未設定の場合は、自動レビューを実行しません（初回の設定の前と、fork の中の
  CI のため）。他の変数が欠けている場合、`review` ジョブは最初の段で変数の名前を示して失敗します（WIF の交換は失敗の理由を返さない
  ため）。`verdict` ジョブも、以前の Approve を取り下げて失敗します。

### 3. GitHub Actions に PR の作成と Approve を許可する

Settings → Actions → General → Workflow permissions の **「Allow GitHub Actions to create and approve pull
requests」** を有効にします。無効の場合は Approve の段でジョブが失敗し（Request changes は出せます）、`review-plugin-update.yml` も PR を
作成できません。

### 4. 利用の上限を設定する（推奨）

Service account を配置したワークスペースに、Console のワークスペースの設定で利用の上限（spend limit）を設定します。
想定外の呼び出しが継続した場合の費用を限定するためです。

### 5. クレジットが不足した場合の OAuth トークンを登録する（任意）

API のクレジットが不足した場合に、レビューを OAuth トークンでやり直させるためのものです（「費用」）。登録しなければ、
クレジットが不足した時点でレビューが失敗します。

1. Claude のサブスクリプションのアカウントでサインインした手元の計算機で `claude setup-token` を実行し、表示された
   トークン（有効期間は 1 年）を控えます。
2. Settings → Secrets and variables → Actions → **Secrets** に `CLAUDE_CODE_OAUTH_TOKEN` として登録します。

```sh
gh secret set CLAUDE_CODE_OAUTH_TOKEN -R min-nano/homeskz-command-line-interface
```

- トークンの利用は、作成した人のサブスクリプションの利用の枠を消費します。本リポジトリに push できる者は Secret を
  読み出せるため、協力者に push の権限を与える前に対策が必要です（「安全性」）。
