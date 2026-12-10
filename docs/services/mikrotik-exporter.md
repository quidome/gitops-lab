# MikroTik exporter

What the MikroTik exporter does **now**, for the operator. Updated with each change that changes it.

## Purpose
rt01 (MikroTik RouterOS 7.24) is the router of the home network. The exporter gives its metrics to
Prometheus: interfaces, CPU, memory, temperatures, DHCP leases, firewall counters, routes,
WireGuard peers and bridge VLANs. Before, Prometheus only pinged rt01 (blackbox ICMP probe).

## Behaviour
- Deployment `mikrotik-exporter` in namespace `observability`, chart
  `infrastructure/observability/mikrotik-exporter/helm-chart`. One pod with
  [MKTXP](https://github.com/akpw/mktxp) (`ghcr.io/akpw/mktxp:2.1.1`).
- MKTXP reads rt01 over the RouterOS API on `172.16.40.1:8728` (plain API, not api-ssl) and serves
  `/metrics` on port 49090. The ServiceMonitor sets `instance="rt01"`.
- The config (`mktxp.conf`, `_mktxp.conf`) is in a Secret. MKTXP writes missing default values
  into its config files at start, so an init container copies the Secret into an `emptyDir`.
- Dashboard: Grafana 13679 ("Mikrotik MKTXP Exporter"), in `kube-prometheus-stack/values.yaml`.

## Router side
- User `metrics` in group `metrics`, with the policies `read` and `api` only.
- The API service allows only kube1-3 (`172.16.40.75` to `.77`): pod traffic leaves with the node
  address (Cilium masquerade). Input from VLAN 40 is already accepted by the firewall.
- Group and API limit: nixos-config `mikrotik/devices/rt01/patches/0038-api-metrics-user.rsc`.
  The user is added by hand, because RouterOS needs a password for a new user:
  `/user add name=metrics group=metrics password=<password>`.

## Secrets
Vault `kv/observability/mikrotik-exporter`, injected at deploy time:
- `MIKROTIK_USER`: `metrics`
- `MIKROTIK_PASSWORD`: its password. Letters and digits only: the value goes into an INI file
  between double quotes.

## Test by hand
```bash
kubectl -n observability logs deploy/mikrotik-exporter
kubectl -n observability port-forward svc/mikrotik-exporter 49090:49090 &
curl -s localhost:49090/metrics | grep -c '^mktxp_'
```

## Recovery steps
- **Login fails** (log shows a connection or login error): check on rt01
  `/user print where name=metrics` and `/ip service print where name=api` (a new kube node address
  must be added to `available-from`). Set a new password on rt01
  (`/user set metrics password=...`), store it in Vault, then `just sync mikrotik-exporter`.
- **Remove**: delete the folder and the dashboard entry, then on rt01 run the rollback in patch 0038.
