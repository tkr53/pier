# Running existing compose files on Pier

Pier reads standard compose files, but apple/container is not Docker. Check a file against this list before `compose_up`. When it hits one of these, change a **copy** of the file (for example `compose.pier.yaml`) unless the user asks you to edit theirs, and tell them what you changed and why.

## Supported keys

`image`, `build` (`context`, `dockerfile`, `target`; CLI only), `ports`, `environment`, `command` (list or string), `depends_on` (`service_started`, `service_healthy`), `healthcheck` (`test`, `interval`, `timeout`, `retries`, `start_period`), `volumes` (host paths on the CLI only, named, anonymous; short and long syntax), `restart` (`no`, `always`, `unless-stopped`, `on-failure[:count]`), `networks` (top level: `internal`, `external` with `name`; per service: list or map with `aliases`; at most 8 networks per project through MCP, and `external` networks are rejected through MCP).

Not supported: `service_completed_successfully`. Other keys are ignored, so a service that depends on one (for example `user` or `extra_hosts`) may start but behave differently.

Services without `networks` join the built-in `default` network. Networks are created as `<project>_<name>` and deleted by `compose_down`; services can reach only services that share a network with them.

## Known failures and fixes

| Symptom | Cause | Fix |
|---|---|---|
| `compose_up` rejects a mount of `/var/run/docker.sock` (or another socket) as a host path | MCP rejects every host path mount, sockets included: a Docker socket gives root-equivalent control of the host's Docker. | Explain the risk and offer the user `pier compose up` to run it themselves, or remove the mount if the service is optional. |
| `pier compose up` fails creating a container on its `/var/run/docker.sock` mount, or the service logs `Cannot connect to the Docker daemon` | The socket is forwarded to the host's Docker (for example Docker Desktop). When Docker is not running, the socket is missing or unanswered. | Ask the user to start Docker, then run `up` again. |
| Error before startup that a service mounts a UNIX socket | The Pier version predates socket forwarding. | Ask the user to update Pier, or remove the mount. |
| postgres (or MySQL) exits with `directory "/var/lib/postgresql/data" exists but is not empty` | The volume still holds `lost+found`: it was created before Pier initialized new volumes, or the image has no `/bin/sh`. Pier removes it from volumes it creates in `up`. | If the data need not persist, `compose_down`, delete the volume, and `compose_up` again. Otherwise set `PGDATA` to a subdirectory, e.g. `PGDATA: /var/lib/postgresql/data/pgdata`. |
| Non-root image (Grafana, Prometheus, Loki, …) fails with permission denied on its data directory | The volume was created before Pier initialized new volumes (or by `container` directly), so it is owned by root. Pier copies the image's contents and ownership only into volumes it creates in `up`. | If the data need not persist, `compose_down`, delete the volume, and `compose_up` again so Pier creates and initializes it. Otherwise tell the user. |
| `up` warns that it could not initialize a volume from the image | The image has no `/bin/sh` (distroless), so the copy could not run. The volume stays empty and owned by root. | Tell the user; a non-root service may fail to write to it. |
| Error before startup that a named volume is shared by several services | apple/container attaches a named volume to one container at a time. | Give each service its own volume, or drop the volume from all but one. |
| A service cannot connect to another one right at startup, then works later | The `pier` DNS domain is not registered, so names come only from `/etc/hosts`, which Pier writes after the container starts. | Ask the user to run `sudo container system dns create pier` once. As a stopgap, rely on the service's own retry or a `depends_on` with `service_healthy`. |
| `compose_up` fails with `Could not update /etc/hosts in …` | Pier could not write `/etc/hosts` in a running container, so it may still point service names at old IPs. Later stages were not started. | Check the listed containers with `container_logs`, then run `compose_up` again. If it keeps failing, tell the user. |
| Port already allocated | Another runtime (often Docker Desktop) already uses that host port. | Change the host side of the mapping (e.g. `"14566:4566"`), not the container side. |
| Image pull is denied through MCP | Registry not in the allowed list. | Tell the user; they can set `PIER_ALLOWED_REGISTRIES` (comma-separated, e.g. `docker.io,ghcr.io`) in the environment Claude Code starts from and restart it, or use the CLI. |
| `build:` rejected through MCP | Builds run arbitrary Dockerfiles on the host's builder, so MCP refuses them. | Ask the user to run `pier compose up` themselves, or use a prebuilt image. |
| An image tagged `latest` needs a license or account (e.g. LocalStack Pro) | The tag changed upstream. | Pin a version that works without one, and say so. |

## Other behavior worth knowing

- A mounted Docker socket reaches the **host's Docker**, not apple/container. Containers the service starts (LocalStack Lambda, Testcontainers) run in Docker, and Docker discovery (promtail and the like) lists Docker's containers, not Pier's. Pier resolves the socket's symbolic link itself, so keep `/var/run/docker.sock` as written.

- `compose_up` recreates only services whose configuration changed; named volumes survive. Changing only the source files of a `build` service does not trigger a rebuild.
- Containers created by an older Pier carry no configuration hash and are never recreated; run `compose_down` then `compose_up`.
- `restart` works only while the Pier app is running. apple/container reports no exit codes, so `on-failure` treats any stop that was not manual as a failure.
- `compose_down` stops dependents before their dependencies.
