###2026.12.25a
- `filename` is structured metadata instead of a stream label (no new stream per rotated or dated log file)

###2026.12.25
- Label contract v1: every log stream and metric carries `host`, `site` and (logs) `service_name`; `job` names the pipeline (docker, file, syslog; node, cadvisor, alloy)
- `image` and `log_file` are now structured metadata instead of stream labels (no new stream on every container update)
- Loki writes retry forever (`max_backoff_retries = 0`) instead of dropping batches after roughly 8-9 minutes of outage
- Alloy self-metrics (`job="alloy"`) as a per-host heartbeat; cAdvisor `name` also exposed as `container`; metrics `instance` = host
- Syslog receiver: `host` comes from the sender, `service_name="syslog"`
- New settings: Site, Alloy self-metrics

###2026.12.24
- First public release of Grafana Alloy (community) for Unraid
- Settings page under Settings > Utilities > Grafana Alloy: Docker logs, system logs, syslog receiver, metrics
- Extra log files table, validated custom Alloy fragments, per-endpoint auth (basic/bearer), tenant ID, CA file
- Secrets kept on flash apart from the settings file and copied into RAM (mode 600) at each start; Alloy reads only the RAM copy
- Alloy working data in RAM by default; nothing depends on /mnt/user or an appdata share
- Pinned Alloy with SHA256 verification; package cached on flash so boot never needs the network
- Optional automatic Alloy updates: stable same-major releases only, waiting period, SHA256 + config validation + health check with automatic rollback, notifications
- Starts after Docker is up, stops before the array unmounts; Alloy UI on loopback by default
