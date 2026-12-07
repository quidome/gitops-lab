# Common operator tasks. Run `just` to list them.
# Recipes stay short; longer logic lives in scripts/.

set shell := ["bash", "-euo", "pipefail", "-c"]

gitops_ns := "gitops"

# List recipes; private so it does not show in its own list
[private]
default:
    @just --list

# Unseal Vault with the first 3 keys from gopass
unseal entry="personal/vault/prod":
    ./scripts/unseal-vault.sh {{ quote(entry) }}

# Copy a fresh admin kubeconfig from the k3s server (after k3s renews its certificates)
kubeconfig host="kube2":
    ./scripts/fetch-kubeconfig.sh {{ quote(host) }}

# Show Vault seal status
vault-status:
    kubectl exec -n security vault-0 -- vault status

# Check or refresh the Vals token for ArgoCD (status|refresh)
vault-token action="status":
    ./scripts/refresh-vault-token.sh {{ quote(action) }}

# Start a manual Renovate run
renovate: (job "gitops" "renovate")

# Start a one-off job from a cronjob
job namespace cronjob:
    kubectl create job -n {{ quote(namespace) }} --from=cronjob/{{ cronjob }} {{ cronjob }}-manual-$(date +%s)

# Hard refresh and sync an ArgoCD app, then wait for the result
sync app:
    #!/usr/bin/env bash
    set -euo pipefail
    kubectl -n {{ gitops_ns }} annotate application {{ quote(app) }} argocd.argoproj.io/refresh=hard --overwrite >/dev/null
    # Pass the app's own sync options (ServerSideApply=true and others): a manual
    # operation without them is a client-side apply, which keeps fields that the
    # chart removed.
    opts=$(kubectl -n {{ gitops_ns }} get application {{ quote(app) }} -o json | jq -c '.spec.syncPolicy.syncOptions // []')
    kubectl -n {{ gitops_ns }} patch application {{ quote(app) }} --type merge \
      -p "$(jq -nc --argjson o "$opts" '{operation:{initiatedBy:{username:"admin"},sync:{syncOptions:$o}}}')" >/dev/null
    # Give the controller time to start the operation before we poll it.
    sleep 5
    for _ in $(seq 1 60); do
      phase=$(kubectl -n {{ gitops_ns }} get application {{ quote(app) }} -o jsonpath='{.status.operationState.phase}')
      [[ "$phase" != "Running" ]] && break
      sleep 5
    done
    kubectl -n {{ gitops_ns }} get application {{ quote(app) }} \
      -o custom-columns='NAME:.metadata.name,OPERATION:.status.operationState.phase,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision'
    sync=$(kubectl -n {{ gitops_ns }} get application {{ quote(app) }} -o jsonpath='{.status.sync.status}')
    if [[ "$sync" != "Synced" ]]; then
      echo "Warning: the app is $sync after the sync; check the diff in ArgoCD." >&2
    fi

# List ArgoCD apps that are not Synced and Healthy
apps:
    @kubectl get application -n {{ gitops_ns }} --no-headers \
      | awk '$2 != "Synced" || $3 != "Healthy"' \
      | { grep . || echo "All apps are Synced and Healthy."; }

# Remove stuck finalizers from a namespace
finalizers namespace:
    ./scripts/remove-namespace-finalizers.sh {{ quote(namespace) }}

# List all resources in a namespace
resources namespace *args:
    python scripts/list_namespace_resources.py {{ quote(namespace) }} {{ args }}
