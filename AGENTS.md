# AGENTS.md

This file provides guidance for coding agents working with this repository.

## Overview

GitOps-managed home lab Kubernetes infrastructure running on k3s with NixOS. Uses ArgoCD for continuous deployment with Helmfile for templating.

## Architecture

### Directory Structure

- **infrastructure/** - Helmfile-based infrastructure (gitops, security, networking, storage, observability, hardware realms)
- **applications/** - Active user applications deployed via Helmfile (file-sharing/syncthing, home-automation/mosquitto, home-automation/saic-mqtt-gateway, home-automation/hass, home-automation/zigbee2mqtt)

### Technology Stack

- **Kubernetes**: k3s on NixOS
- **Networking**: Cilium (kube-proxy replacement), Gateway API, External DNS (writes records to Technitium)
- **GitOps**: ArgoCD with ApplicationSets
- **Templating**: Helmfile with Vals for secret injection
- **Storage**: Democratic-CSI with TrueNAS (iSCSI and NFS backends)
- **Secrets**: Vault with Vals (deploy-time injection)
- **Certificates**: cert-manager with Cloudflare DNS-01

### Component Patterns

**New (Helmfile-based) — `infrastructure/` and `applications/`:**

```
realm/component/
├── helmfile.yaml        # Helm releases and repositories
├── values.yaml          # Helm value overrides
└── resources/           # Extra manifests (ExternalSecrets, HTTPRoutes, etc.)
```

**Custom Helm charts (when more control is needed):**

```
realm/component/
├── helmfile.yaml.gotmpl # Helmfile with templating
└── helm-chart/          # Local Helm chart
    ├── Chart.yaml
    ├── values.yaml
    └── templates/
```

**Local minimal charts for simple exporters:**
For simple exporters (Deployment + Service + ServiceMonitor), prefer local minimal Helm charts over third-party dependencies:

- Full control over configuration and labels
- No external chart dependencies to maintain
- Consistent with GitOps maturity principles
- Example: `infrastructure/observability/proxmox-exporter/`

Use local charts when:

- Exporter has simple deployment requirements (single Deployment + Service)
- Third-party charts lack features or have uncertain maintenance
- Full control needed for GitOps workflows (Vals injection, custom labels)

Use upstream charts when:

- Complex applications with many resources
- Well-maintained charts with active community
- Chart provides significant value (CRDs, operators, complex templating)

### GitOps Deployment

- Infrastructure and applications use ApplicationSet with Helmfile plugin (`infrastructure/*/*`, `applications/*/*`)
- All ApplicationSets implement retry logic and server-side apply
- Apps sync by hand (`just sync <app>`), except the paths in the list in the `templatePatch` of each
  ApplicationSet: those sync by themselves with prune and self-heal (now: `infrastructure/gitops/argocd`
  and `infrastructure/gitops/renovate`; the list in `applications/applicationset.yaml` is empty).
  Rules for the list: `docs/decisions/0006-automatic-sync-per-app.md`

**ArgoCD Configuration:**
- ArgoCD is installed in the `gitops` namespace (not `argocd`)
- No argocd CLI binary is installed - use `kubectl` for all ArgoCD interactions
  - Example: `kubectl get application <app-name> -n gitops` instead of `argocd app get <app-name>`

## Common Commands

### Bootstrap (from workstation)

```bash
# Cilium
helm repo add cilium https://helm.cilium.io && helm repo update
helm install cilium cilium/cilium -n kube-system \
  -f infrastructure/kube-system/cilium/values.yaml \
  --version 1.17.6 --set operator.replicas=1

# ArgoCD
kubectl create namespace gitops
helmfile -f infrastructure/gitops/argocd/helmfile.yaml.gotmpl apply
# The app argocd-managed-apps (part of this release) then creates the ApplicationSets
```

### Common Tasks

Common operator tasks are recipes in the `justfile` at the repo root; run `just` to list them. Keep recipes short and put longer logic in `scripts/`.

```bash
just sync <app>                  # Hard refresh and sync an ArgoCD app, wait for the result
just apps                        # List ArgoCD apps that are not Synced and Healthy
just renovate                    # Start a manual Renovate run
just job <namespace> <cronjob>   # Start a one-off job from a cronjob (e.g. a backup)
just unseal                      # Unseal Vault with keys from gopass
just resources <namespace> [--json]  # List all resources in a namespace
just finalizers <namespace>      # Remove stuck namespace finalizers
```

## Key Conventions

- **Namespace per realm**: Components use the realm name as namespace (e.g., `security`, `hardware`, `home-automation`), created automatically via `CreateNamespace=true`
- **Sync-wave annotations**: Control deployment order via `argocd.argoproj.io/sync-wave`
- **Resource configuration**: All components must define resources following this pattern:
  - **CPU**: Only requests, no limits (allows bursting)
  - **Memory**: Requests and limits must be equal (prevents OOM issues)
  - Example:
    ```yaml
    resources:
      requests:
        cpu: 100m
        memory: 256Mi
      limits:
        memory: 256Mi
    ```
- **Deployment strategy**: Components using ReadWriteOnce (RWO) PVCs must use `Recreate` strategy
  - RWO volumes (truenas-iscsi) can only attach to one pod at a time
  - Recreate strategy terminates old pods before creating new ones
  - Prevents "FailedAttachVolume" errors during updates
  - StatefulSets handle this automatically (preferred for stateful apps)
  - Deployments need explicit `strategy: {type: Recreate}`
- **Retain policy**: Storage classes use Retain policy to preserve PVs on deletion
- **Hostnames**: the main hostname of a service is its product name (`karma.quido.me`, not
  `alerts.quido.me`). A short job name is only an extra hostname for services that household users
  open directly. See `docs/decisions/0003-hostnames-are-product-names.md`.
- **HTTPRoute configuration**: When creating HTTPRoutes, always check existing examples (e.g., `infrastructure/observability/kube-prometheus-stack/resources/templates/http-route.yaml`) and include explicit defaults to prevent ArgoCD drift:
  ```yaml
  backendRefs:
    - name: service-name
      port: 80
      kind: Service
      group: ""
      weight: 1
  ```
  Gateway API controllers normalize these fields with defaults; omitting them causes ArgoCD to detect drift between desired and live state.
  Attach app routes to the `https` listener only, so plain HTTP is redirected to HTTPS by the `*-https-redirect` routes in `infrastructure/networking/gateway`:
  ```yaml
  parentRefs:
    - name: gateway-internal
      namespace: networking
      sectionName: https
      group: gateway.networking.k8s.io
      kind: Gateway
  ```

## Migration (Complete)

Migration from Kustomize+Helm to Helmfile-based infrastructure with domain-based realms is complete. All infrastructure and applications now use Helmfile.

### Current Structure

```
infrastructure/
├── gitops/              # Deployment automation
│   └── argocd/            ✓ migrated
├── security/            # Secrets, certs, access control
│   ├── cert-manager/      ✓ migrated
│   ├── external-secrets/  ✓ migrated
│   ├── openbao/           ✓ migrated
│   └── vault/             ✓ migrated
├── kube-system/         # Core cluster components
│   └── cilium/            ✓ migrated
├── networking/          # DNS, ingress
│   ├── external-dns/      ✓ migrated
│   └── gateway/           ✓ migrated
├── democratic-csi/      # CSI drivers, storage classes
│   └── democratic-csi/    ✓ migrated
├── observability/       # Metrics, logging, tracing
│   └── metrics-server/    ✓ migrated
└── hardware/            # Hardware detection
    └── node-feature-discovery/  ✓ migrated

applications/
├── file-sharing/
│   └── syncthing/         ✓ deployed
├── productivity/
│   └── youtrack/          ✓ trial, next to Vikunja (docs/services/youtrack.md)
└── home-automation/
    ├── hass/              ✓ deployed (Home Assistant)
    ├── mosquitto/         ✓ deployed (MQTT broker)
    ├── saic-mqtt-gateway/ ✓ deployed (custom helm chart)
    └── zigbee2mqtt/       ✓ deployed (Zigbee coordinator)
```

### Secret Management

**Current approach: Vault + Vals**

- All secrets injected at deploy-time via Vals
- Secrets fetched during ArgoCD sync
- To refresh: `just sync <app-name>`

#### Secret Injection with Vals

```yaml
# helmfile.yaml.gotmpl
releases:
  - name: my-app
    values:
      - secretValue:
          { { fetchSecretValue "ref+vault://kv/realm/app#KEY" | quote } }
```

See `infrastructure/security/vault/VALS-SETUP.md` for Vals configuration.

#### Secret Naming Convention

Secrets are stored as one path per application with key-value pairs inside:

```
kv/<realm>/<application>
```

- **Path segments** use lowercase-kebab-case, matching the realm (namespace) and application name
- **Keys** match their target usage: uppercase for env vars (e.g. `SAIC_USER`), lowercase-kebab for other values (e.g. `passwordfile`, `api-token`)

**Vault paths:**
| Vault Path | Keys | Application |
|---|---|---|
| `kv/home-automation/mosquitto` | `passwordfile` | mosquitto |
| `kv/home-automation/hass` | `PROMETHEUS_TOKEN` | hass (Prometheus scraping) |
| `kv/home-automation/saic-mqtt-gateway` | `SAIC_USER`, `SAIC_PASSWORD`, etc. | saic-mqtt-gateway |
| `kv/networking/external-dns` | `EXTERNAL_DNS_RFC2136_TSIG_SECRET` | external-dns |
| `kv/security/cert-manager` | `api-token`, `email` | cert-manager |
| `kv/democratic-csi/iscsi` | `driver-config-file.yaml` | democratic-csi |
| `kv/democratic-csi/nfs` | `driver-config-file.yaml` | democratic-csi |
| `kv/home-automation/zigbee2mqtt` | `secret.yaml` | zigbee2mqtt |
| `kv/observability/truenas-exporter` | `API_KEY` | truenas-exporter |
| `kv/observability/mikrotik-exporter` | `MIKROTIK_USER`, `MIKROTIK_PASSWORD` | mikrotik-exporter |
| `kv/productivity/vikunja` | `POSTGRES_PASSWORD`, `SERVICE_SECRET`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET` | vikunja |

## Way of working
This is an infrastructure project with one operator. Do not use the product way of working
(skill `product-workflow`): no stages, personas, spec reviews or change folders.

- **What to do**: tasks, ideas and the backlog are in Vikunja (project Platform, shared with
  `gitops-apps` and `nixos-config`), not in this repository. Agents reach it with the `veans` CLI as
  the bot user `bot-gitops-lab`; the session-start hook in `.claude/settings.json` prints the commands
  (`veans prime`). See `docs/decisions/0002-agent-tasks-in-vikunja-with-veans.md`.
  - The operator names a task (`#NN`) or gives the task text. Claim the task; if there is none,
    create it in In Progress.
  - A finding outside the current change becomes a new task in Todo; tell the operator.
  - **Repository label**: each task has a label for the repository where the fix is made:
    `repo:gitops-lab`, `repo:gitops-apps` or `repo:nixos-config` (veans stores them as
    `veans:repo:<repository>`).
    Add it to each task you create (`veans create ... --label repo:gitops-lab`). A finding that
    must be fixed in another repository gets the label of that repository. A task without the
    label gets it before you claim it (`veans update #NN --label-add repo:gitops-lab`). A change in
    more than one repository becomes one task per repository, one per pull request.
  - Find the work for this repository with `veans list --ready --filter 'labels in 3'`.
    The filter needs the label ID, not the name: 3 is `veans:repo:gitops-lab`
    (4 is `veans:repo:gitops-apps`, 8 is `veans:repo:nixos-config`).
  - Put the task URL in the PR description and `Refs: #NN` in the commits. When the PR is open,
    move the task to In Review. Only the operator closes tasks (there is no merge hook).
  - If Vikunja is not reachable, work from the task text the operator gives and update the task
    later.
- **One change = one branch + one pull request.** The PR description is the plan: goal, steps,
  how to test, how to roll back. For a larger change, write the plan first and get it approved
  once; then build and test step by step (render with `helmfile template`, sync with
  `just sync <app>`, check health with `just apps`). Stop only for surprises and for actions that
  are hard to undo.
- **Merge with a merge commit** (`gh pr merge --merge`), not squash or rebase, so that the
  history keeps the commits of each PR.
- **Reviews**: only when the operator asks (for example `/code-review`).
- **Docs in git** (update them in the same PR as the change):
  - `docs/architecture.md` – purpose, principles, and how the platform is built now.
  - `docs/services/` – one document per service: what it does, where its data and secrets are,
    and the recovery steps. Never put recovery steps only in Vikunja: it runs on the platform.
  - `docs/decisions/` – a short record for a choice whose reason is not clear from the code.
  - Word list: @docs/language.md
- `docs/changes/done/` is history from the old process. Do not read it unless asked.
