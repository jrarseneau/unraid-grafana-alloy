###2026.12.24
- First public release of Grafana Alloy (community) for Unraid
- Settings page under Settings > Utilities > Grafana Alloy: Docker logs, system logs, syslog receiver, metrics
- Extra log files table, validated custom Alloy fragments, per-endpoint auth (basic/bearer), tenant ID, CA file
- Secrets kept on flash apart from the settings file and copied into RAM (mode 600) at each start; Alloy reads only the RAM copy
- Alloy working data in RAM by default; nothing depends on /mnt/user or an appdata share
- Pinned Alloy with SHA256 verification; package cached on flash so boot never needs the network
- Optional automatic Alloy updates: stable same-major releases only, waiting period, SHA256 + config validation + health check with automatic rollback, notifications
- Starts after Docker is up, stops before the array unmounts; Alloy UI on loopback by default
