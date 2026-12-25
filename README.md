# Grafana Alloy (community) for Unraid

Run [Grafana Alloy](https://grafana.com/docs/alloy/) natively on Unraid and ship your **Docker container logs,
system logs, extra log files, syslog and (optionally) metrics** to Loki and a Prometheus-compatible store,
configured entirely from the WebGUI (**Settings, Utilities, Grafana Alloy**).

> Unofficial community plugin. It is not made or endorsed by Grafana Labs. Grafana and Alloy are trademarks of
> Grafana Labs. Alloy itself is Apache-2.0 licensed and is downloaded from the official GitHub releases.

## Install

In Unraid, **Plugins, Install Plugin**, paste:

```
https://raw.githubusercontent.com/jrarseneau/unraid-grafana-alloy/main/grafana-alloy.plg
```

Requires Unraid 7.0 or newer on x86-64. (Once listed in Community Applications you can install it from the Apps tab.)

## First run

1. Open **Settings, Utilities, Grafana Alloy**.
2. Enter the **Loki push URL**, for example `http://loki.lan:3100/loki/api/v1/push`.
3. Pick what to ship (Docker logs and system logs are on by default).
4. Set **Start Alloy with the array** to Yes and press **Apply**.

Nothing leaves your server until you do this. Alloy runs only while the array is started: it starts after Docker is up
and stops before the array unmounts.

## What you can configure

| Area | Options |
|---|---|
| Docker logs | on/off, job label, optional `app` and `image` labels, exclude containers (regex), drop old lines |
| System logs | files or globs (for example `/var/log/*`), exclude regex, start at end or beginning, job label |
| Extra log files | a table: name, path glob, job, labels, exclude regex, from start, drop-older, enabled |
| Syslog receiver | UDP or TCP listener (RFC 3164 or 5424), for network gear such as a UniFi gateway |
| Metrics | host (node exporter) and container (cAdvisor) metrics to a remote-write URL |
| Endpoints | Loki and metrics: basic auth or bearer token, tenant ID (`X-Scope-OrgID`), CA file, skip TLS verify |
| Labels | host label name and value, site, static labels on every stream. Streams carry `host`, `site`, `service_name`, `job` (and `container` for Docker); `image`, `log_file` and `filename` are structured metadata |
| Alloy updates | optional automatic updates of the Alloy binary (see below), "Check for update" and "Update now" buttons |
| Advanced | Alloy UI listen address, log level, data directory |
| Custom fragments | write any Alloy configuration in the GUI; it is validated before it is saved |

### Where things are stored

| What | Where | Why |
|---|---|---|
| Settings, extra log sources, custom fragments | `/boot/config/plugins/grafana-alloy/` (flash) | Survives reboots, like every Unraid plugin's configuration |
| Cached Alloy package (146 MB) | `/boot/config/plugins/grafana-alloy/packages/` | Boot never needs the network once cached |
| Passwords and tokens | `/boot/config/plugins/grafana-alloy/secrets/` (flash), copied into RAM (`/var/lib/grafana-alloy/secrets`, mode 600) each time Alloy starts | Alloy only ever reads the RAM copy; the value is never in the settings file, the generated config or a command line |
| Alloy working data (read positions) | `/var/lib/grafana-alloy/data` (RAM) by default | No constant writes to the flash drive. Optionally point it at a folder on the array to keep positions across reboots |
| Plugin log | `/var/log/grafana-alloy.log` (RAM, rotated) | |

The flash drive is FAT, so it cannot enforce file permissions on the stored secrets, the same as for any other
credential an Unraid plugin keeps on flash. Keep the flash share private.

### Custom fragments

Anything the form does not cover can be written as Alloy configuration under **Custom fragments**. A fragment can
forward to `loki.write.default.receiver` (always present) and `prometheus.remote_write.default.receiver` (present when a
metrics URL is set). Saving, enabling, disabling and deleting a fragment validates the *whole* configuration with the
real Alloy first and refuses any change that would stop Alloy from loading.

### Automatic Alloy updates

Off by default. When on, a daily check (a cron entry, at a time derived from the server's hostname) installs a new Alloy
release only if **all** of these hold:

1. it is the latest *stable* GitHub release (never a pre-release) and in the **same major version** as the current one;
2. it is at least *N* days old (default 7), so a bad release can be pulled before you receive it;
3. the zip matches the SHA256 published in that release's `SHA256SUMS`;
4. the new binary reports the expected version and **accepts the configuration this server currently uses**;
5. after the switch Alloy answers its ready check within a minute. If it does not, the previous binary is restored
   and started again automatically.

You get an Unraid notification for each outcome. The new version is recorded on flash, so a reboot keeps it; a later
plugin release that pins a newer Alloy simply takes over. A new major version is never installed automatically.
"Check for Alloy update" and "Update Alloy now" are on the status panel; "now" skips the waiting period but none of the
safety checks. Note that SHA256SUMS comes from the same GitHub release as the zip, so it protects against corruption and
mismatches, not against a compromised upstream release; the waiting period and the rollback are your protection there.

## Footprint

- About **146 MB** on the flash drive (the cached, checksum-verified Alloy package) and about **460 MB of RAM** for the
  unpacked binary, plus Alloy's own working memory (typically 100-200 MB for log shipping).
- The Alloy version is pinned and verified against its SHA256. Boot never needs the network once the package is cached.

## Security notes

- The Alloy UI listens on `127.0.0.1:12345` by default. It has no login; only expose it on a trusted network.
- The plugin runs Alloy as root (needed to read the Docker socket and `/var/log`).
- "Skip TLS verification" disables certificate checks for that endpoint. Prefer providing a CA file.

## Uninstall

Remove it from **Plugins**. Settings, custom fragments and the cached package are kept in
`/boot/config/plugins/grafana-alloy/` so a reinstall picks up where you left off; delete that folder to remove them.

## Development

```
tools/fetch-alloy.sh                      # downloads the pinned Alloy, verifies SHA256, prints binary and zip paths
ALLOY_TEST_BIN=... ALLOY_TEST_ZIP=... bash tests/run-tests.sh      # 187 off-box checks against the real binary
python3 build.py --version YYYY.MM.DD     # regenerates grafana-alloy.plg from src/
```

The scripts honour `ALLOY_*` path overrides so everything is testable without an Unraid server. The settings page
JavaScript is tested in jsdom (`tests/page.test.js`, see `.github/workflows/ci.yml`).

## License

MIT, see [LICENSE](LICENSE).
