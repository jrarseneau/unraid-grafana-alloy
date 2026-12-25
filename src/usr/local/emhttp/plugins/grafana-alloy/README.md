**Grafana Alloy**

Runs [Grafana Alloy](https://grafana.com/docs/alloy/) natively on Unraid and ships Docker container logs, system logs, optional syslog and optional metrics to Loki and a Prometheus-compatible store. Configure it under Settings, Utilities, Grafana Alloy.

- Alloy is pinned to a verified version and cached on the flash drive, so boot does not depend on the network.
- The Alloy config is generated from the settings page. Extra fragments go in `/boot/config/plugins/grafana-alloy/custom/*.alloy`.
- Alloy starts after Docker is up and stops before the array unmounts.
