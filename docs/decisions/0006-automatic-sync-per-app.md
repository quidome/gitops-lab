# 0006 – Automatic sync per app

**Status**: valid
**Date**: 2026-11-29

## Context
The apps that the ApplicationSets make sync only by hand (`just sync <app>`). After each Renovate
merge, an app stays OutOfSync until the operator syncs it. On 2026-11-29 four apps were OutOfSync
after merged chart updates, and nobody had seen it.

Automatic sync is not safe for every app. Vault, OpenBao, storage (democratic-csi), Cilium and the
databases can stop the platform or lose data when a bad change goes live without the operator
watching. Each sync also reads secrets from Vault (Vals): when Vault is sealed, the sync fails.

## Decision
- Each ApplicationSet has a list of app paths in its `templatePatch`. Only the apps in that list get
  automatic sync, with prune and self-heal. All other apps stay manual.
- The list is in the ApplicationSet itself, so all apps that sync by themselves are visible in one
  place and change in one reviewed line.
- An app may go on the list when a failed or bad sync does not stop the platform and does not lose
  data, and when a roll back is a revert in git. ArgoCD (`infrastructure/gitops/argocd`) is the first:
  its updates come from Renovate, and the local admin account and `kubectl` stay available when it
  breaks.
- Apps that hold the platform up or hold data that cannot come back stay manual: Vault, OpenBao,
  democratic-csi, Cilium, the gateway, cert-manager and the database services.

## Consequences
- A merged change to an app on the list goes live without `just sync`. A broken change also goes
  live: alerts on failed syncs and on apps that stay OutOfSync are necessary (task "Alert on
  unhealthy or out-of-sync ArgoCD applications").
- When Vault is sealed, automatic syncs fail and ArgoCD tries again; nothing changes in the cluster.
- Self-heal undoes changes made by hand with `kubectl` on these apps. Change them in git.
- gitops-apps uses the same mechanism in its own ApplicationSet.
