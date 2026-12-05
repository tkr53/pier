# Pier

[apple/container](https://github.com/apple/container) 向けの macOS ダッシュボード。Compose 互換の CLI と、AI エージェントが MCP で操作できるサーバーを同梱しています。

- **ダッシュボード**：コンテナを Compose プロジェクト・サンドボックス・その他に分けて一覧し、起動・停止・削除、ログ、CPU とメモリのグラフを表示します。メニューバーには実行中の数とエージェントの最近の操作が出ます。
- **Compose 互換**：`compose.yaml` のサービスを依存順に起動します。
- **AI エージェント向け**：MCP サーバーとして、Compose 操作と使い捨てのサンドボックスを提供します。CLI・MCP・GUI の操作はすべて一つの操作ログに記録され、ダッシュボードで「誰が何をしたか」を確認できます。

## 必要なもの

- macOS 26 以降（Apple シリコン）
- apple/container **1.7.1**（`container system start` で起動しておく）
- ビルドする場合は Swift 6.2 以降

Pier は container デーモンと XPC で直接通信します。メッセージ形式を一致させるため、依存を 1.7.1 に固定しています。デーモンの版を上げる場合は `Package.swift` も合わせてください。

## インストール

```bash
scripts/package-app.sh
cp -R dist/Pier.app /Applications/
```

`dist/Pier.app` にアプリを組み立て、アドホック署名します。ほかの Mac に配るには Developer ID での署名と公証が必要です。

ログイン時に起動するには、Pier の設定画面（⌘,）で「ログイン時に起動」をオンにします。

## CLI

CLI はアプリ内の `Pier.app/Contents/Helpers/pier` に同梱されています。

```bash
pier compose up      # 依存順に作成・起動（実行中のサービスはそのまま）
pier compose ps      # プロジェクトのコンテナ一覧
pier compose down    # プロジェクトのコンテナを停止・削除
```

| オプション | 意味 | 省略時 |
|---|---|---|
| `-f, --file` | Compose ファイル | カレントディレクトリの `compose.yaml` など |
| `-p, --project-name` | プロジェクト名 | Compose ファイルのあるディレクトリ名 |

対応しているキーは `image`・`ports`・`environment`・`depends_on` です。`build`・`volumes`・`command`・`healthcheck`・`networks` とサービス名での名前解決には未対応です。

## AI エージェントから使う（MCP）

```bash
claude mcp add pier -- /Applications/Pier.app/Contents/Helpers/pier mcp
```

設定画面にも、そのままコピーできる登録コマンドが表示されます。

| ツール | 内容 |
|---|---|
| `list_containers` | すべてのコンテナを一覧 |
| `compose_up` / `compose_ps` / `compose_down` | Compose プロジェクトの操作（YAML 文字列かファイルパスで指定） |
| `container_logs` | ログの末尾（最大 1000 行） |
| `sandbox_create` | サンドボックスを作成（既定 `alpine:latest`、**ネットワークは既定で遮断**） |
| `sandbox_exec` | コマンド実行（既定 60 秒、最大 600 秒でタイムアウト） |
| `sandbox_write_file` / `sandbox_read_file` | ファイルの読み書き（最大 1 MiB、絶対パスのみ） |
| `sandbox_list` / `sandbox_destroy` | 一覧と破棄 |

サンドボックス用の操作（exec・ファイル操作・破棄）は、Pier が作ったサンドボックスにしか効きません。

### 取得できるイメージの制限

エージェントがイメージ名を使って外部へ情報を送れないよう、MCP 経由では取得元のレジストリを限定しています。既定は `docker.io` だけです。

```bash
claude mcp add pier --env PIER_ALLOWED_REGISTRIES=docker.io,ghcr.io -- /Applications/Pier.app/Contents/Helpers/pier mcp
```

人が使う `pier compose` にはこの制限はありません。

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
| `RuntimeKit` | ランタイムの抽象（`ContainerRuntime`）、テスト用実装、レジストリ制限 |
| `RuntimeXPC` | apple/container への XPC 実装 |
| `PierCore` | Compose の実行、サンドボックス、操作ログ |
| `PierMCP` | MCP のツール定義とサーバー |
| `PierDashboard` | ダッシュボードの状態とメトリクス履歴 |
| `PierApp` / `pier` | GUI と CLI の入口 |

操作ログやレジストリ制限は `ContainerRuntime` を包むデコレータとして実装し、入口（CLI・MCP・GUI）で組み合わせています。

## 既知の制限

- サンドボックスの破棄に約 5 秒かかります（待機プロセスが SIGTERM で終了しないため）。
- 使われなくなったサンドボックスは自動では消えません。
- `compose down` は依存関係の逆順ではなく、一斉に停止します。
- `container_logs` は Pier の管理外のコンテナのログも読めます。
