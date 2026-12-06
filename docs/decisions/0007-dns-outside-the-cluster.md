# 0007 – DNS for users runs outside the cluster

**Status**: valid
**Date**: 2026-12-06

## Context
Before Technitium, the DNS servers that devices in the house used were Pi-hole instances in the cluster,
behind one shared address that Cilium announced on the network (L2 announcement). Two problems:

- The cluster itself needs DNS: the nodes pull images by name, and the services find each other
  and the internet through DNS. When the cluster has a problem, DNS for the whole house goes down
  with it, and the cluster is harder to repair without DNS.
- The Pi-holes were not stable. When the node that held the shared address changed (the L2 lease
  moved), lookups failed for some time.

## Decision
- DNS for users and for the nodes runs outside the cluster, on Technitium in NixOS VMs: net1 on
  pve2 and net2 on pve3. Two Proxmox hosts are two failure domains: one host down leaves one DNS
  server.
- net1 is the primary for all zones; net2 is a secondary that gets the zones by zone transfer. All
  record and setting changes go to net1.
- The cluster only writes its own records: external-dns puts the `quido.me` names of the services
  on net1 (RFC2136 with a TSIG key). The cluster runs no DNS server for users. CoreDNS stays inside
  the cluster for the pods only.
- The plan to make Technitium the only owner of all records (also `balti.casa`, now partly on the
  router) is in nixos-config, `docs/specs/dns-single-owner.md`.

## Consequences
- The Pi-holes and their shared address are removed from the cluster. Ad blocking is done by the
  block lists in Technitium.
- The DNS servers are maintained in nixos-config, not in this repository. Their recovery steps are
  in `docs/services/dns.md`, because the operator looks for them there.
- A setting must be the same on net1 and net2. Technitium clustering copies it from net1 to net2
  (task #137); until then the operator checks both.
- When pve2 is down, record and setting changes wait until net1 is back. Lookups still work through
  net2.
