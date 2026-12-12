---
name: pier
description: Run Docker Compose projects and disposable Linux sandboxes on a Mac with Apple's container runtime (apple/container) through Pier's MCP tools or its `pier compose` CLI. Use when the user wants to start, inspect, or stop a compose app on apple/container, run untrusted or experimental code in an isolated VM, read container logs, or find out why a service fails to start under Pier.
---

# Pier

Pier drives [apple/container](https://github.com/apple/container) on macOS. Each container is its own lightweight VM. Pier offers two entry points:

- **MCP tools** (this plugin registers them as the `pier` server): the default for an agent. They are restricted for safety.
- **`pier compose` CLI**: for the person at the keyboard. No agent restrictions. Run it only when the user asks for the CLI or the MCP restrictions block a legitimate task, and say why.

Every operation from either entry point goes into one activity log that the Pier app shows, so the user can see what you did.

## Before you start

If the `pier` tools are missing or every call fails, check these in order and tell the user which one is wrong. Do not try to fix system setup yourself; most steps need their password.

1. Pier is installed at `/Applications/Pier.app` (the MCP server runs `/Applications/Pier.app/Contents/Helpers/pier mcp`).
2. apple/container **1.7.1** is installed and running: `container system start`.
3. For service-name DNS, the `pier` domain is registered once: `sudo container system dns create pier`. Without it, services still find each other through `/etc/hosts`, but only after startup (see the compose reference).

## Compose projects

| Tool | Use |
|---|---|
| `compose_up` | Create and start services in `depends_on` order. Pass `project` and exactly one of `compose_yaml` (content) or `compose_file` (absolute path). Safe to call again: running services are left alone, and services whose configuration changed are recreated. |
| `compose_ps` | Containers of a project with service and status. |
| `compose_down` | Stop and delete all containers of a project. Container filesystems are discarded; named volumes are kept. |
| `container_logs` | Last lines (default 100, max 1000) of a container's output. Check this first when a service fails. |
| `list_containers` | Every container, with its project and service. |
| `list_volumes` / `list_networks` | Volumes and networks with the containers using them. |

Containers are named `<project>-<service>`; named volumes become `<project>_<name>`.

Through MCP, Pier rejects `build:` and host-path mounts, does not read host environment variables or `.env` for `${VAR}` interpolation (only defaults like `${VAR:-x}` apply), and pulls images only from allowed registries (`docker.io` unless the user configured `PIER_ALLOWED_REGISTRIES`). When a compose file needs one of these, explain the restriction and offer the user the CLI command instead of rewriting their file to dodge it.

You can change only projects an agent created. `compose_up` and `compose_down` on any other project wait for the user's approval every time, so for new work pick a project name that `list_containers` does not show. Named volumes left behind by the user's projects cannot be mounted; use another project or volume name. Do not switch to the CLI to get around this.

Before running an existing compose file, run `pier compose check -f <file>` and read [references/compose-compatibility.md](references/compose-compatibility.md). apple/container differs from Docker in ways that break common files (a Docker socket reaches the host's Docker, named volumes start empty and root-owned, one container per volume). The reference lists each failure and its fix.

## Sandboxes

Use a sandbox to run code you should not run on the user's Mac: untrusted scripts, dependency experiments, reproducing a bug in a clean Linux.

1. `sandbox_create` → returns an ID like `sandbox-1a2b3c4d`. Defaults: `alpine:latest`, **no network**, destroyed after `ttl_minutes` (default 60, max 1440).
2. `sandbox_write_file` / `sandbox_read_file`: UTF-8 text, absolute paths, up to 1 MiB.
3. `sandbox_exec`: `command` is an argv array, not a shell string. Use `["sh", "-c", "..."]` for pipes. Timeout defaults to 60 s, max 600 s. A non-zero exit code is a normal result, not a tool error.
4. `sandbox_destroy` when finished. Do not leave sandboxes for the TTL to collect.

Ask for `network: true` only when the task really needs to download something, and say so: a human must approve it in the Pier app or in your client's confirmation dialog. Install what you need in one networked step, then do the rest of the work in a sandbox without network if you can. Sandbox tools work only on sandboxes Pier created; they cannot touch compose containers.

## Approvals

These calls wait for a human: creating a sandbox with network access, reading logs of a container Pier did not create, and `compose_up` or `compose_down` on a project an agent did not create. If nobody answers within two minutes, or no approver is available, the call is denied. Treat a denial as the user's answer; do not retry the same request in a loop.

## Reporting back

Tell the user which project or sandbox you touched and its final state (`compose_ps` or `sandbox_list`). When a service fails, quote the relevant log lines and name the fix from the compatibility reference, rather than guessing.
