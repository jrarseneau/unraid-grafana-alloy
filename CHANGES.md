###2026.12.24
- First public release of Grafana Alloy (community) for Unraid
- Settings page under Settings > Utilities > Grafana Alloy: Docker logs, system logs, syslog receiver, metrics
- Extra log files table, validated custom Alloy fragments, per-endpoint auth (basic/bearer), tenant ID, CA file
- Secrets stored outside the settings file (mode 600) and passed to Alloy as file paths
- Pinned Alloy with SHA256 verification; package cached on flash so boot never needs the network
- Starts after Docker is up, stops before the array unmounts; Alloy UI on loopback by default
