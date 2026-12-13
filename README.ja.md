# Pier

[English](README.md) | 日本語

[apple/container](https://github.com/apple/container) 向けの macOS ダッシュボード。Compose 互換の CLI と、AI エージェントが MCP で操作できるサーバーを同梱しています。

- **ダッシュボード**：コンテナを Compose プロジェクト・サンドボックス・その他に分けて一覧し、起動・停止・削除、ログ、CPU とメモリのグラフを表示します。ボリュームとネットワークも、使っているコンテナと合わせて一覧・作成・削除できます。メニューバーには実行中の数とエージェントの最近の操作が出ます。
- **Compose 互換**：`compose.yaml` のサービスを依存順に起動します。
- **AI エージェント向け**：MCP サーバーとして、Compose 操作と使い捨てのサンドボックスを提供します。CLI・MCP・GUI の操作はすべて一つの操作ログに記録され、ダッシュボードで「誰が何をしたか」を確認できます。

## 必要なもの

- macOS 26 以降（Apple シリコン）
- apple/container **1.7.1**。Pier のアプリは起動時に apple/container も起動します（設定画面でオフにできます）。カーネルを入れるため、最初の一度はターミナルで `container system start` を実行してください。
- Compose のサービス名を DNS で引くには、一度だけ `sudo container system dns create pier` を実行する（後述）
- ビルドする場合は Swift 6.2 以降

Pier は container デーモンと XPC で直接通信します。メッセージ形式を一致させるため、依存を 1.7.1 に固定しています。デーモンの版を上げる場合は `Package.swift` も合わせてください。

## インストール

```bash
scripts/package-app.sh
cp -R dist/Pier.app /Applications/
```

`dist/Pier.app` にアプリを組み立て、アドホック署名します。ほかの Mac に配るには Developer ID での署名と公証が必要です。

ログイン時に起動するには、Pier の設定画面（⌘,）で「ログイン時に起動」をオンにします。

アプリと CLI は英語と日本語に対応しており、システム設定 › 一般 › 言語と地域 の優先言語に従います（アプリは同じ画面の「アプリケーション」で個別にも設定できます）。MCP のツール説明は常に英語です。`swift run PierApp` はアプリとして起動しないため、英語でしか表示されません。

## CLI

CLI はアプリ内の `Pier.app/Contents/Helpers/pier` に同梱されています。

`pier` コマンドとして使うには、PATH の通ったディレクトリにシンボリックリンクを作ります（リンク先がアプリ内なので、アプリを更新しても作り直す必要はありません）。

```bash
ln -s /Applications/Pier.app/Contents/Helpers/pier ~/.local/bin/pier
```

```bash
pier compose up      # 依存順に作成・起動（設定が変わったサービスだけ作り直す）
pier compose ps      # プロジェクトのコンテナ一覧
pier compose down    # プロジェクトのコンテナを停止・削除
pier compose check   # ファイルを変えずに、apple/container で動きが変わるところを一覧にする（up が失敗するなら終了コード 1）
```

| オプション | 意味 | 省略時 |
|---|---|---|
| `-f, --file` | Compose ファイル | カレントディレクトリの `compose.yaml` など |
| `-p, --project-name` | プロジェクト名 | Compose ファイルのあるディレクトリ名 |

対応しているキーは次のとおりです。

| キー | 補足 |
|---|---|
| `image`・`ports`・`environment` | |
| `command` | リスト形式と文字列形式（シェルと同じ引用規則で分割） |
| `depends_on` | `condition: service_started`・`service_healthy`・`service_completed_successfully`（終了コード 0 で終わってから依存先を起動。待ちは最長 15 分） |
| `healthcheck` | `test`（CMD / CMD-SHELL / 文字列）・`interval`・`timeout`・`retries`・`start_period`。`service_healthy` で待たれているものだけ使う。待ちは最長 15 分 |
| `volumes` | ホストのパス・名前付き・匿名。短い書式と長い書式。名前付きボリュームは `<プロジェクト>_<名前>` になる |
| `restart` | `no`・`always`・`unless-stopped`・`on-failure[:回数]`。Pier のアプリが起動している間だけ働く（後述） |
| `build` | `context`・`dockerfile`・`target`。`container build` で作る。イメージ名は `image`、なければ `<プロジェクト>-<サービス>:latest` |
| `networks` | トップレベル：`internal`・`external`（`name` も可）。サービス：リストとマップの書式、`aliases`。ネットワークは `<プロジェクト>_<名前>` になり、`up` で作り `down` で消します（external は作らず消しません）。`networks` を書かないサービスは組み込みの `default` につなぎ、サービスの `networks` に書いた `default` もこれを指します。エージェント（MCP）から作れるのは 1 プロジェクトあたり 8 個までで、`external` は使えません |

- `${VAR}`・`${VAR:-default}`・`${VAR:?message}` などの変数展開に対応します。値はシェルの環境変数、次に Compose ファイルと同じ場所の `.env` から取ります。
- サービス名で互いに接続できます。
  - `pier` ドメインを登録してあれば、各サービスに `<サービス>.<プロジェクト>.pier` という DNS の別名を付け、検索ドメインで短いサービス名のまま、起動した瞬間から引けます。
  - あわせて各コンテナの `/etc/hosts` にも書き込みます（ドメイン未登録のときはこちらだけ。起動後に書くため、起動直後の接続は失敗することがあります）。
  - `networks` を使うと、各コンテナの `/etc/hosts` には同じネットワークにいるサービスだけを、そのネットワーク上の IP と `aliases` で書きます。DNS の別名は最初のネットワークにだけ付けます（apple/container は 1 つの別名を 1 つのネットワークにしか付けられません）。そのため複数のネットワークにつながるサービスは、`/etc/hosts` を書くまでの起動直後だけ、ほかのネットワークの相手から届かない IP に解決されることがあります。
  - 動いているコンテナの `/etc/hosts` に書き込めなかったときは、そのコンテナに古い「名前 → IP」の行が残るため、`up` は後の段のサービスを起動せずに失敗します。アプリが `restart:` に従って起動し直したときに書き込めなかった場合は、操作ログに `update_hosts` の失敗として残します。

```bash
sudo container system dns create pier
```
- `down` は依存される側を後に止めます。

### restart

apple/container には再起動の仕組みがないため、常駐している Pier のアプリが数秒おきに見て、止まったコンテナを起動し直します（間隔は 1 秒から倍々に、最大 60 秒。10 秒動き続けたら数え直し）。

- Pier（アプリ・CLI・MCP）から止めたコンテナは起動し直しません。`container stop` で直接止めたものは見分けられず、起動し直します。
- 操作ログに起動の記録がなく、アプリが動いているところも見ていないコンテナ（ログが入れ替わるほど前に止まったものなど）は、履歴を確かめられないため起動し直しません。
- `on-failure` は、終了コードが 0 以外のときだけ起動し直します。apple/container は止まったコンテナの終了コードを残さないため、アプリは動いている間のコンテナを見張ります。アプリが見ていない間に止まったものは失敗とみなします。

## AI エージェントから使う（MCP）

```bash
claude mcp add pier -- /Applications/Pier.app/Contents/Helpers/pier mcp
```

設定画面にも、そのままコピーできる登録コマンドが表示されます。

### Claude Code プラグイン

Claude Code ではプラグインも使えます。MCP サーバーを登録し、Pier のツールの使い方と、apple/container が Docker と違う点（ソケットのマウント、名前付きボリュームの所有者、DNS など）への対処を Claude に教えるスキルを追加します。

```text
/plugin marketplace add tkr53/pier
/plugin install pier@pier
```

すでに `claude mcp add pier` で登録している場合は、二重に動かないよう `claude mcp remove pier` で外してください。`PIER_ALLOWED_REGISTRIES` は Claude Code を起動した環境の値を引き継ぎます（既定は `docker.io`）。

| ツール | 内容 |
|---|---|
| `list_containers` | すべてのコンテナを一覧 |
| `compose_up` / `compose_ps` / `compose_down` | Compose プロジェクトの操作（YAML 文字列かファイルパスで指定） |
| `container_logs` | ログの末尾（最大 1000 行） |
| `list_volumes` / `list_networks` | ボリューム・ネットワークを、使っているコンテナと合わせて一覧（読み取りのみ） |
| `sandbox_create` | サンドボックスを作成（既定 `alpine:latest`、**ネットワークは既定で遮断**） |
| `sandbox_exec` | コマンド実行（既定 60 秒、最大 600 秒でタイムアウト） |
| `sandbox_write_file` / `sandbox_read_file` | ファイルの読み書き（最大 1 MiB、絶対パスのみ） |
| `sandbox_list` / `sandbox_destroy` | 一覧と破棄 |

サンドボックス用の操作（exec・ファイル操作・破棄）は、Pier が作ったサンドボックスにしか効きません。サンドボックスは `ttl_minutes`（既定 60 分、最長 24 時間）を過ぎると、Pier のアプリか MCP サーバーが自動で削除します。

### 承認

次の操作は、実行の前に人の承認を求めます。

- ネットワーク有効のサンドボックスの作成
- Pier が作っていないコンテナのログの読み取り
- エージェントが作ったものではない Compose プロジェクトの `compose_up`・`compose_down`（毎回）

Pier のアプリが起動していれば、ウィンドウとメニューバーに承認待ちが出ます。Pier が前面にないときは通知も出し、通知の「許可」「拒否」でそのまま答えられます。起動していなければ、MCP クライアント（Claude Code など）の確認ダイアログ（elicitation）で尋ねます。どちらでも確認できないとき、または 2 分以内に応答がないときは拒否します。

この承認が守るのは MCP 経由の操作だけです。Mac 上で自由にシェルを使えるエージェントは、`container` コマンドを直接実行して Pier を迂回できます。

### エージェントが操作できる Compose プロジェクト

エージェントが承認なしで作り直し・削除できるのは、エージェントが作ったプロジェクトだけです。MCP で作るコンテナ・ネットワーク・ボリュームにラベル `pier.compose.owner=agent` を付けて見分けます。

- **ラベルのないもの**：人のものとみなします。この仕組みより前の Pier で作った既存のプロジェクトは、エージェントが作ったものも含めてこれに当たります。エージェントに任せるには、一度 `pier compose down` してから、エージェントに作り直させてください。
- **混ざったプロジェクト**：人のコンテナかネットワークが一つでもあれば、人のものとみなします。エージェントのプロジェクトに人が `pier compose up` すると、人が引き継いだことになります。
- **承認したとき**：その操作に限って許します。作り直したものにはラベルを付けないため、次の操作でもまた承認が要ります。
- **名前付きボリューム**：エージェントがマウントできるのは、新しく作るものと、そのプロジェクト用にエージェントが作ったものだけです。人が `down` した後に残ったボリュームも使えません。承認した `compose_up` では、そのプロジェクト自身のボリュームも使えます。エージェントが作ったボリュームのラベルは人が引き継いでも変わらないため、引き継いで大事なデータを入れるときは作り直してください。

エージェントどうしは区別しません。承認待ちには MCP クライアントが名乗った名前を出しますが、その名前は確かめていません。プロジェクトのコンテナを一覧する `compose_ps` は、承認なしで使えます。また、`networks` を書かないサービスはすべて組み込みの `default` ネットワークにつながるため、エージェントのコンテナとも通信できます。分けたいサービスには `networks` を書いてください。

### 取得できるイメージの制限

エージェントがイメージ名を使って外部へ情報を送れないよう、MCP 経由では取得元のレジストリを限定しています。既定は `docker.io` だけです。

```bash
claude mcp add pier --env PIER_ALLOWED_REGISTRIES=docker.io,ghcr.io -- /Applications/Pier.app/Contents/Helpers/pier mcp
```

同じ理由で、MCP 経由では `build` とホストのパスのマウントも拒否し、変数展開にホストの環境変数を使いません（既定値の書式だけが効きます）。名前付きボリュームは、上記の範囲で使えます。人が使う `pier compose` にはこれらの制限はありません。

## 操作ログ

`~/Library/Application Support/Pier/activity.jsonl` に JSON Lines で追記します。5 MiB を超えると `.1` に退避します（1 世代のみ）。

- 記録するのは状態を変える操作（作成・起動・停止・削除・exec・ファイル読み書き）です。一覧・ログ・統計の取得は記録しません。
- exec のコマンドはトークンやパスワードらしき値を `***` に伏せて記録します。ファイルの中身は記録せず、パスとサイズだけを残します。

## 開発

```bash
swift test                    # テスト
swift run PierApp             # GUI をバンドルせずに起動（ログイン時起動は使えない）
swift run pier compose up     # CLI
```

| ターゲット | 役割 |
|---|---|
| `ComposeKit` | Compose ファイルの解析と起動順の計算 |
| `PierLocalization` | アプリと CLI の訳（`Resources/ja.lproj/Localizable.strings`） |
| `RuntimeKit` | ランタイムの抽象（`ContainerRuntime`）、テスト用実装、レジストリ制限 |
| `RuntimeXPC` | apple/container への XPC 実装 |
| `PierCore` | Compose の実行、サンドボックス、操作ログ |
| `PierMCP` | MCP のツール定義とサーバー |
| `PierDashboard` | ダッシュボードの状態とメトリクス履歴 |
| `PierApp` / `pier` | GUI と CLI の入口 |

操作ログやレジストリ制限は `ContainerRuntime` を包むデコレータとして実装し、入口（CLI・MCP・GUI）で組み合わせています。

画面や CLI に出す文字列は、コードに英語で書き、`Sources/PierLocalization/Resources/ja.lproj/Localizable.strings` に日本語訳を足します（Swift の文字列補間からは `%@`・`%lld` のキーができるため、キーに位置指定は付けません）。アプリは SwiftUI の既定の引き方、CLI とライブラリは `String(localized:bundle: .pierLocalized)` を使います。すべてのキーに訳があり書式指定子が一致することはテストで確かめています。SwiftPM 6.4 より前は `.xcstrings` を変換せずにコピーするため、String Catalog ではなく `.strings` で持っています。

## 既知の制限

- **起動直後の名前解決（`pier` ドメイン未登録のとき）**：`/etc/hosts` はコンテナが起動してから書き込むため、起動した瞬間にほかのサービスへ接続するプログラムは失敗することがあります。`sudo container system dns create pier` で DNS を使えるようにしてください。
- **Docker デーモン前提のサービス**：`/var/run/docker.sock` などの UNIX ソケットのマウントは、コンテナの中へ転送されます（apple/container は実体のパスで渡したソケットしか転送しないため、Pier がシンボリックリンクを先に解決します）。つながる先はホストの Docker（Docker Desktop など）なので、次の点に注意してください。
  - Mac で Docker が起動している必要があります。
  - サービスが作るコンテナ（LocalStack の Lambda、Testcontainers など）は apple/container ではなく Docker 側で動きます。promtail などの Docker 検出で見えるのも、Pier ではなく Docker のコンテナです。
  - サービスに Docker の root 相当の操作権限を渡すことになります。MCP からは、ソケットを含むホストパスのマウントを引き続き拒否します。
- **名前付きボリュームの中身**：apple/container は Docker と違い、新しいボリュームにイメージ内のファイルをコピーせず、ボリュームの直下には `lost+found` があります。Pier は `up` で名前付きボリュームを新しく作るとき、サービスのイメージを root で動かす使い捨てコンテナで、空の `lost+found` を消し（postgres や MySQL が初期化できるように。e2fsck は必要になれば作り直します）、イメージ内の同じパスの中身と所有者をボリュームへコピーします（Grafana や Loki のように root 以外で動くイメージも書き込めます）。すでにあるボリュームには触らないので、以前の Pier で作ったボリュームは削除してから `up` し直してください。`/bin/sh` のないイメージでは初期化できません（警告を出します）。その場合は `lost+found` が残るので、postgres のようなイメージは `PGDATA` をサブディレクトリにしてください。
- **名前付きボリュームの共有**：apple/container の名前付きボリュームは同時に 1 つのコンテナにしか接続できないため、複数のサービスで共有する構成は起動前に拒否します。
- **設定の変更**：`up` はコンテナの設定のハッシュをラベルに残し、変わったサービスだけ作り直します（名前付きボリュームは残り、コンテナ内のファイルは消えます）。
  - ハッシュのない、以前の Pier で作ったコンテナは作り直しません。一度 `down` してから `up` してください。
  - `build` のソースだけを変えても設定は変わらないため、作り直しもビルドもしません。
- **ボリュームとネットワークの削除**：停止中も含め、コンテナが使っているものは削除できません（停止中のコンテナが起動できなくなるため）。組み込みの `default` ネットワークも削除できません。アプリの一覧にはボリュームが実際に使っているディスク容量を出し、上限（疎なディスクイメージの大きさ、既定で 512GB）は詳細に出します。
- **操作ログの量**：`/etc/hosts` の書き込みも操作ログに残るため、サービスの多いプロジェクトでは `up` のたびに記録が増えます。

## ライセンス

[MIT](LICENSE)
