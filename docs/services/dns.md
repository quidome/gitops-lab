# DNS

What DNS does **now**, for the operator. Updated with each change that changes it.

The plan to make Technitium the only owner of DNS records is in nixos-config,
`docs/specs/dns-single-owner.md`. This document says what runs today; the parts of that plan that
are not done yet are marked as such.

## Purpose
DNS gives names to the services (`<service>.quido.me`), to the hosts (`<host>.srv.balti.casa` and
other `balti.casa` zones) and lets devices and pods find internet names. DNS for users runs
outside the cluster, on two VMs on two Proxmox hosts (decision
`docs/decisions/0007-dns-outside-the-cluster.md`), so that DNS still works when the cluster or one
host is down.

## Behaviour

### Servers
| Server | Address | Runs on | Role |
|---|---|---|---|
| net1 | `172.16.40.78` | VM on pve2 | Technitium, primary for all zones. external-dns writes here |
| net2 | `172.16.40.79` | VM on pve3 | Technitium, secondary: gets every zone from net1 by zone transfer and notify |
| rt01 | router address per network | the router | answers from its own static records (`balti.casa`) and forwards the rest to `1.1.1.1` and `1.0.0.1`. To be removed as record owner (task #95) |

- Both VMs are NixOS hosts in nixos-config (`hosts/net1`, `hosts/net2`). The NixOS module only
  turns Technitium on; its settings (zones, forwarders, block lists, TSIG keys, users) are in the
  Technitium data on each VM, made in the web UI or the API.
- Ad blocking is done by the block lists in Technitium. Settings and block lists are made on net1.
  Copying them to net2 with Technitium clustering is task #137; until then, a setting changed on
  net1 must also be checked on net2.
- net1 and net2 also run Tang (disk unlock over the network for `bea`) and Tailscale (net1 is an
  exit node and subnet router). These are not part of DNS.

### Who uses which server
| Who asks | DNS server | `balti.casa` from | `quido.me` answer |
|---|---|---|---|
| DHCP clients on lan (`10.10.50.0/24`) and srv (`172.16.40.0/24`) | net1, net2 (since 2026-12-06; a client with an older lease has only net1 until it renews) | Technitium | internal |
| DHCP clients on mgt and IoT, WireGuard peers | rt01 | rt01 static records | public |
| Nodes kube1-3 (`dns = [gateway]`) | rt01 (`172.16.40.1`). Change to net1, net2: task #55 | rt01 static records | public |
| Pods (CoreDNS) | `quido.me` to net1 and net2; all other names to the DNS of the node (rt01) | rt01 static records | internal |
| Guests | `1.1.1.1`, `1.0.0.1` | none | public |

The internal answer for `quido.me` names is the address of the internal gateway
(`gateway-internal`, `172.16.40.50`).

### Where the records come from
| Zone | Writer | Source |
|---|---|---|
| `quido.me` (internal view) | external-dns, release `external-dns-technitium` in `infrastructure/networking/external-dns` | the hostnames of the `HTTPRoute`s in the cluster. RFC2136 updates to net1 with the TSIG key `external-dns`; it reads the zone back with zone transfer (AXFR) because of `policy: sync` |
| `balti.casa` zones, reverse zones | by hand in the Technitium UI on net1, and as static records on rt01 | to come from git (task #94) |
| everything on net2 | zone transfer from net1 | none of its own |

- CoreDNS: `infrastructure/kube-system/coredns` adds a server block for `quido.me` that forwards to
  the addresses in `values.yaml` (`quidoMeDnsServers`). The rest of the k3s CoreDNS configuration
  is managed by k3s.

### Monitoring
- blackbox-exporter asks each Technitium server for `grafana.quido.me` each scrape (job
  `blackbox-technitium-dns`, module `dns_technitium_udp`). The results are on the Grafana
  dashboards "DNS Overview" and "Network Probes".
- Prometheus scrapes the metrics of external-dns (ServiceMonitor `external-dns-technitium`).
- Alerts:

  | Alert | When | Severity |
  |---|---|---|
  | `TechnitiumDNSDown` | one server fails its probe for 5 min | warning (Pushover, no sound) |
  | `TechnitiumDNSAllDown` | net1 and net2 both fail for 3 min | critical (Pushover) |
  | `ExternalDNSSyncFailing` | every external-dns run fails for 30 min | warning |
  | `ExternalDNSSyncStale` | no good external-dns sync for more than 1 hour | warning |
  | `ExternalDNSDown` | no external-dns metrics for 15 min | warning |

  The rules are in `infrastructure/observability/blackbox-exporter/resources/templates/prometheus-rule.yaml`
  and `infrastructure/networking/external-dns/resources/templates/prometheus-rule.yaml`.

## Secrets
- Vault `kv/networking/external-dns`, key `EXTERNAL_DNS_RFC2136_TSIG_SECRET`: the TSIG secret with
  which external-dns may change `quido.me`. The same key (name `external-dns`, `hmac-sha256`) is
  set in Technitium on net1. To replace it: make a new key in Technitium, store it in Vault, then
  `just sync external-dns`.
- The Technitium admin logins of net1 and net2 are not in this repository or in Vault.

## Recovery steps
These steps must work when the cluster and YouTrack are down.

### pve2 (net1) down
- lan and srv clients use net2. A client that has only net1 in its DHCP lease has no DNS until
  net1 is back or its lease renews.
- Pods use net2 for `quido.me`. Nodes and the other networks use rt01 and do not see the outage.
- external-dns cannot write to net1: new or changed service names wait until net1 is back. It
  writes them at its next run, with no action.
- Changes to zones and settings wait until net1 is back: net2 only copies.
- Check after net1 is back: `dig @172.16.40.78 grafana.quido.me` and
  `dig @172.16.40.79 grafana.quido.me` give the same address.

### pve3 (net2) down
No action. All clients that have net2 also have net1. When net2 is back, it gets missed zone
changes from net1 at the next notify or zone refresh.

### net1 lost for good
1. On net2, in the Technitium web UI, change each secondary zone to a primary zone (or rebuild
   net1 from nixos-config and restore its Technitium data, if there is a copy).
2. Make sure the TSIG key `external-dns` exists on net2 with the secret from Vault, and that the
   zone `quido.me` allows updates with that key.
3. Point external-dns at net2: in `infrastructure/networking/external-dns/helmfile.yaml.gotmpl`
   set `--rfc2136-host=172.16.40.79`, then `just sync external-dns`.
4. Remove net1 from DHCP on rt01 (nixos-config, staged patch) and from `quidoMeDnsServers` in
   `infrastructure/kube-system/coredns/values.yaml`.

After Technitium clustering (task #137) the first step is "Promote To Primary" in the net2 web UI
(Administration, Cluster); see `docs/specs/dns-single-owner.md` in nixos-config.

### net1 and net2 both down
On rt01, set public DNS servers and give the router as DNS server on lan and srv:
`/ip dns set servers=1.1.1.1,1.0.0.1` and
`/ip dhcp-server network set [find where address="<network>"] dns-server=<router address>`.
Internet names work again. Internal `quido.me` names do not: rt01 answers them with the public
address. Undo both when net1 or net2 is back.

### Cluster down
DNS for users keeps working: net1, net2 and rt01 are outside the cluster. `quido.me` names still
resolve to `172.16.40.50`, but the services behind it do not answer until the cluster is back.
external-dns does not run, so no records change; it removes nothing either.
