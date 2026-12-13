# Pier

English | [日本語](README.ja.md)

A macOS dashboard for [apple/container](https://github.com/apple/container), bundled with a Compose-compatible CLI and an MCP server that AI agents can drive.

- **Dashboard**: Lists containers grouped into Compose projects, sandboxes, and others. Start, stop, and delete them, view logs, and watch CPU and memory graphs. Volumes and networks can be listed, created, and deleted, with the containers that use them. The menu bar shows the number of running containers and recent agent activity.
- **Compose-compatible**: Starts the services in `compose.yaml` in dependency order.
- **Built for AI agents**: As an MCP server, Pier offers Compose operations and disposable sandboxes. Every CLI, MCP, and GUI operation goes into one activity log, so the dashboard shows who did what.

## Requirements

- macOS 26 or later (Apple silicon)
- apple/container **1.7.1**. The Pier app starts it when it launches; turn this off in Pier's settings if you prefer to run `container system start` yourself. Run `container system start` once in a terminal first to install the kernel.
- To resolve Compose service names over DNS, run `sudo container system dns create pier` once (see below)
- Swift 6.2 or later to build

Pier talks to the container daemon directly over XPC. To keep the message format in sync, the dependency is pinned to 1.7.1. If you upgrade the daemon, update `Package.swift` as well.

## Installation

```bash
scripts/package-app.sh
cp -R dist/Pier.app /Applications/
```

This assembles the app in `dist/Pier.app` and signs it ad hoc. Distributing it to other Macs requires Developer ID signing and notarization.

To launch at login, turn on "Launch at login" in Pier's settings (⌘,).

The app and CLI are available in English and Japanese, following the language order in System Settings › General › Language & Region (the app can also be set individually under Applications there). MCP tool descriptions are always in English. `swift run PierApp` shows the app in English only, because it does not run as an app bundle.

## CLI

The CLI ships inside the app at `Pier.app/Contents/Helpers/pier`.

To run it as `pier`, create a symbolic link in a directory on your PATH (it points into the app, so updating the app does not require recreating it).

```bash
ln -s /Applications/Pier.app/Contents/Helpers/pier ~/.local/bin/pier
```

```bash
pier compose up      # Create and start in dependency order (recreates only services whose configuration changed)
pier compose ps      # List the project's containers
pier compose down    # Stop and delete the project's containers
pier compose check   # List what differs on apple/container, without changing the file (exits with 1 if up would fail)
```

| Option | Meaning | Default |
|---|---|---|
| `-f, --file` | Compose file | `compose.yaml` etc. in the current directory |
| `-p, --project-name` | Project name | Name of the directory containing the Compose file |

Supported keys:

| Key | Notes |
|---|---|
| `image`・`ports`・`environment` | |
| `command` | List or string form (split with shell quoting rules) |
| `depends_on` | `condition: service_started`, `service_healthy` and `service_completed_successfully` (dependents start only after the service exits with code 0; waits at most 15 minutes) |
| `healthcheck` | `test` (CMD / CMD-SHELL / string), `interval`, `timeout`, `retries`, `start_period`. Used only when a dependent waits with `service_healthy`. Waits at most 15 minutes |
| `volumes` | Host paths, named, and anonymous volumes. Short and long syntax. Named volumes become `<project>_<name>` |
| `restart` | `no`, `always`, `unless-stopped`, `on-failure[:count]`. Works only while the Pier app is running (see below) |
| `build` | `context`, `dockerfile`, `target`. Built with `container build`. The image name is `image`, or `<project>-<service>:latest` if absent |
| `networks` | Top level: `internal`, `external` (with `name`). Service: list or map form with `aliases`. Networks become `<project>_<name>`, created by `up` and deleted by `down` (external ones are left alone). Services without `networks` join the built-in `default` network, which `default` in a service's list also refers to. Agents (MCP) may create at most 8 networks per project and cannot use `external` networks |

- Variable interpolation such as `${VAR}`, `${VAR:-default}`, and `${VAR:?message}` is supported. Values come from the shell environment, then from a `.env` file next to the Compose file.
- Services can reach each other by service name.
  - If the `pier` domain is registered, each service gets a DNS alias `<service>.<project>.pier`, and thanks to the search domain the short service name resolves from the moment the container starts.
  - Pier also writes each container's `/etc/hosts` (the only mechanism when the domain is not registered; because it is written after startup, connections made right after startup may fail).
  - With `networks`, each container's `/etc/hosts` lists only the services that share a network with it, at their address on that network, plus their `aliases`. The DNS alias is attached to a service's first network only (apple/container allows an alias on one network), so right after startup a service on several networks may resolve to an address that peers on its other networks cannot reach, until `/etc/hosts` is written.
  - If `/etc/hosts` cannot be written in a running container, `up` fails without starting the later services, because that container could keep stale name-to-IP lines. When the app restarts a service (`restart:`) and the write fails, the failure is recorded in the activity log as `update_hosts`.

```bash
sudo container system dns create pier
```
- `down` stops dependencies after the services that depend on them.

### restart

apple/container has no restart mechanism, so the resident Pier app checks every few seconds and starts stopped containers again (the interval doubles from 1 second up to 60 seconds, and resets after the container stays up for 10 seconds).

- Containers stopped through Pier (app, CLI, or MCP) are not restarted. Containers stopped directly with `container stop` cannot be told apart and are restarted.
- Containers with no start record in the activity log that the app has never seen running (for example, ones stopped long enough ago that the log has rotated) are not restarted, because their history cannot be verified.
- `on-failure` restarts a container only when it exits with a nonzero code. apple/container keeps no exit code after a container stops, so the app watches containers while they run; a container that stopped while the app was not watching counts as a failure.

## Using from AI agents (MCP)

```bash
claude mcp add pier -- /Applications/Pier.app/Contents/Helpers/pier mcp
```

The settings screen also shows a ready-to-copy registration command.

### Claude Code plugin

For Claude Code, the plugin registers the MCP server and adds a skill that teaches Claude how to use Pier's tools and work around apple/container's differences from Docker (socket mounts, named volume ownership, DNS, and so on).

```text
/plugin marketplace add tkr53/pier
/plugin install pier@pier
```

If you already registered the server with `claude mcp add pier`, remove it with `claude mcp remove pier` to avoid running two copies. The plugin passes `PIER_ALLOWED_REGISTRIES` from the environment Claude Code starts in (default `docker.io`).

| Tool | Description |
|---|---|
| `list_containers` | List all containers |
| `compose_up` / `compose_ps` / `compose_down` | Operate a Compose project (given as a YAML string or a file path) |
| `container_logs` | Tail of the logs (up to 1000 lines) |
| `list_volumes` / `list_networks` | List volumes and networks with the containers that use them (read-only) |
| `sandbox_create` | Create a sandbox (default `alpine:latest`, **network blocked by default**) |
| `sandbox_exec` | Run a command (times out after 60 seconds by default, 600 at most) |
| `sandbox_write_file` / `sandbox_read_file` | Read and write files (up to 1 MiB, absolute paths only) |
| `sandbox_list` / `sandbox_destroy` | List and destroy |

Sandbox operations (exec, file operations, destroy) only work on sandboxes Pier created. Once `ttl_minutes` (default 60 minutes, at most 24 hours) passes, the Pier app or MCP server deletes the sandbox automatically.

### Approval

These operations ask a human for approval first:

- Creating a sandbox with network access
- Reading logs of a container Pier did not create
- `compose_up` and `compose_down` on a Compose project an agent did not create (every time)

If the Pier app is running, pending approvals appear in its window and menu bar. When Pier is not in front, it also posts a notification that you can answer with Allow or Deny. Otherwise Pier asks through the MCP client's confirmation dialog (elicitation), for example in Claude Code. If neither can ask, or nobody answers within 2 minutes, the operation is denied.

Approval only guards operations that go through MCP. An agent with free shell access on the Mac can bypass Pier by running the `container` command directly.

### Compose projects agents can change

Without approval, agents can recreate and delete only projects that an agent created. Pier tells them apart by the label `pier.compose.owner=agent`, which it puts on the containers, networks, and volumes created through MCP.

- **No label**: treated as yours. This includes every project made by a Pier version without this label, even if an agent created it. To hand one over, run `pier compose down` once and let the agent create it again.
- **Mixed projects**: a project with even one container or network of yours is treated as yours. If you run `pier compose up` on an agent's project, you take it over.
- **After approval**: approval covers that one operation. Anything it recreates gets no label, so the next operation needs approval again.
- **Named volumes**: agents can mount only new volumes and volumes an agent created for the same project, not ones left behind after you run `down`. An approved `compose_up` can also use the project's own volumes. Taking over a project does not change the label on volumes an agent created, so recreate them before storing anything important.

Agents are not told apart from one another. The approval shows the name the MCP client gives itself, but that name is not verified. `compose_ps`, which only lists a project's containers, needs no approval. Services without `networks` all join the built-in `default` network, so they can also communicate with agents' containers; give a service `networks` to separate it.

### Image registry restrictions

So that agents cannot leak information through image names, MCP limits which registries images can be pulled from. The default is `docker.io` only.

```bash
claude mcp add pier --env PIER_ALLOWED_REGISTRIES=docker.io,ghcr.io -- /Applications/Pier.app/Contents/Helpers/pier mcp
```

For the same reason, MCP also rejects `build` and host path mounts, and does not use host environment variables for interpolation (only default-value syntax takes effect). Named volumes are allowed within the limits above. The human-facing `pier compose` has none of these restrictions.

## Activity log

Pier appends JSON Lines to `~/Library/Application Support/Pier/activity.jsonl`. Past 5 MiB, the file is rotated to `.1` (one generation only).

- Only state-changing operations are recorded (create, start, stop, delete, exec, file reads and writes). Listing, logs, and stats are not.
- Exec commands are recorded with values that look like tokens or passwords masked as `***`. File contents are not recorded, only the path and size.

## Development

```bash
swift test                    # Tests
swift run PierApp             # Run the GUI without bundling (launch at login is unavailable)
swift run pier compose up     # CLI
```

| Target | Role |
|---|---|
| `ComposeKit` | Parsing Compose files and computing start order |
| `PierLocalization` | Translations for the app and CLI (`Resources/ja.lproj/Localizable.strings`) |
| `RuntimeKit` | Runtime abstraction (`ContainerRuntime`), a test implementation, registry restrictions |
| `RuntimeXPC` | XPC implementation for apple/container |
| `PierCore` | Running Compose, sandboxes, the activity log |
| `PierMCP` | MCP tool definitions and the server |
| `PierDashboard` | Dashboard state and metrics history |
| `PierApp` / `pier` | GUI and CLI entry points |

The activity log and registry restrictions are decorators wrapping `ContainerRuntime`, composed at each entry point (CLI, MCP, GUI).

To add a user-facing string, write it in English in the code and add a Japanese translation to `Sources/PierLocalization/Resources/ja.lproj/Localizable.strings` (keys have no positional specifiers, since Swift's string interpolation produces `%@` and `%lld`). The app uses SwiftUI's default lookup; the CLI and libraries use `String(localized:bundle: .pierLocalized)`. A test checks that every key has a translation with matching format specifiers. Translations are kept as a `.strings` file rather than a String Catalog because SwiftPM before 6.4 copies `.xcstrings` without compiling it.

## Known limitations

- **Name resolution right after startup (without the `pier` domain)**: `/etc/hosts` is written after a container starts, so a program that connects to another service the moment it starts may fail. Enable DNS with `sudo container system dns create pier`.
- **Services that expect a Docker daemon**: A UNIX socket mount such as `/var/run/docker.sock` is forwarded into the container (Pier resolves symbolic links first, because apple/container only forwards a socket given by its real path). The socket belongs to the host's Docker (for example Docker Desktop), so:
  - Docker must be running on the Mac.
  - Containers the service starts (LocalStack Lambda, Testcontainers, and so on) run in Docker, not in apple/container, and Docker discovery (such as promtail's) sees Docker's containers, not Pier's.
  - The service gets root-equivalent control of Docker. MCP still rejects all host path mounts, sockets included.
- **Named volume contents**: apple/container does not copy the image's files into a new volume as Docker does, and the volume root contains `lost+found`. When `up` creates a named volume, Pier removes the empty `lost+found` (so postgres and MySQL can initialize it; e2fsck recreates it when needed) and copies the contents and ownership of the same path in the image into it, using a short-lived container from the service's image run as root (so images that run as non-root, such as Grafana and Loki, can write to it). Volumes that already exist are left alone; delete a volume created by an older Pier and run `up` again to initialize it. Images without `/bin/sh` cannot be initialized (a warning is shown); their volumes keep `lost+found`, so postgres-like images need `PGDATA` set to a subdirectory.
- **Sharing named volumes**: In apple/container a named volume can be attached to only one container at a time, so configurations that share one across services are rejected before startup.
- **Configuration changes**: `up` stores a hash of each container's configuration in a label and recreates only the services whose configuration changed (named volumes are kept; files inside the container are lost).
  - Containers created by an older Pier have no hash and are not recreated. Run `down` once and then `up`.
  - Changing only the source of a `build` service does not change the configuration, so it is neither rebuilt nor recreated.
- **Deleting volumes and networks**: Ones used by any container, including stopped ones, cannot be deleted (a stopped container could no longer start). The built-in `default` network cannot be deleted. The app lists each volume's actual disk usage; its capacity (the upper limit of the sparse disk image, 512 GB by default) appears in the volume's details.
- **Activity log volume**: Writes to `/etc/hosts` are also logged, so projects with many services add entries on every `up`.

## License

[MIT](LICENSE)
