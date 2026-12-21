#!/usr/bin/env bash
# ----------------------------------------------------------------
# Trägt die Versionen aus versions.env in die Dateien ein, die selbst
# keine Variablen lesen können:
#   hth-ansible-wks/inventory/kubeone/kubeone.yaml   Kubernetes, Cilium
#   infrastructure/argocd/kustomization.yaml          Argo CD
#   infrastructure/local-path-storage/kustomization.yaml
#   infrastructure/argocd-apps/60_velero.yaml         Velero Helm Chart
#   infrastructure/velero/values.yaml                 Velero, AWS Plugin
#
# Wiederholbar: Stimmt eine Datei schon, bleibt sie unverändert.
# Danach mit "git diff" in beiden Repos prüfen und committen.
# ----------------------------------------------------------------
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

VERSIONS_FILE="${VERSIONS_FILE:-$REPO_ROOT/versions.env}"
ANSIBLE_WKS_DIR="${ANSIBLE_WKS_DIR:-$REPO_ROOT/../hth-ansible-wks}"

KUBEONE_MANIFEST="$ANSIBLE_WKS_DIR/inventory/kubeone/kubeone.yaml"
ARGOCD_KUSTOMIZATION="$REPO_ROOT/infrastructure/argocd/kustomization.yaml"
LOCAL_PATH_KUSTOMIZATION="$REPO_ROOT/infrastructure/local-path-storage/kustomization.yaml"
VELERO_APPLICATION="$REPO_ROOT/infrastructure/argocd-apps/60_velero.yaml"
VELERO_VALUES="$REPO_ROOT/infrastructure/velero/values.yaml"

die() { echo "[ERROR] $*" >&2; exit 1; }

[[ -f "$VERSIONS_FILE" ]] || die "$VERSIONS_FILE fehlt."

# shellcheck source=/dev/null
source "$VERSIONS_FILE"

for var in \
  KUBERNETES_VERSION \
  CILIUM_VERSION \
  ARGOCD_VERSION \
  LOCAL_PATH_PROVISIONER_VERSION \
  VELERO_CHART_VERSION \
  VELERO_VERSION \
  VELERO_AWS_PLUGIN_VERSION
do
  [[ -n "${!var:-}" ]] || die "$var fehlt in $VERSIONS_FILE."
done

# sed-Ausdruck auf eine Datei anwenden und melden, ob sich etwas geändert hat
apply() {
  local file="$1" expr="$2" label="$3"

  [[ -f "$file" ]] || die "$file fehlt."

  local before after
  before="$(sha256sum "$file")"
  sed -i -E "$expr" "$file"
  after="$(sha256sum "$file")"

  if [[ "$before" == "$after" ]]; then
    echo "[OK]      $label"
  else
    echo "[UPDATE]  $label -> ${file#"$(dirname "$REPO_ROOT")"/}"
  fi
}

# Kubernetes
apply "$KUBEONE_MANIFEST" \
  "s#^(  kubernetes: ).*#\1$KUBERNETES_VERSION#" \
  "Kubernetes $KUBERNETES_VERSION"

# Cilium (nicht cilium-node-ipam)
apply "$KUBEONE_MANIFEST" \
  "/releaseName: cilium\$/,/version:/ s#^(    version: ).*#\1\"$CILIUM_VERSION\"#" \
  "Cilium $CILIUM_VERSION"

# Argo CD
apply "$ARGOCD_KUSTOMIZATION" \
  "s#(argoproj/argo-cd/)[^/]+(/manifests/)#\1$ARGOCD_VERSION\2#" \
  "Argo CD $ARGOCD_VERSION"

# local-path-provisioner
apply "$LOCAL_PATH_KUSTOMIZATION" \
  "s#(rancher/local-path-provisioner/)[^/]+(/deploy/)#\1$LOCAL_PATH_PROVISIONER_VERSION\2#" \
  "local-path-provisioner $LOCAL_PATH_PROVISIONER_VERSION"

# Velero Helm Chart
apply "$VELERO_APPLICATION" \
  "/chart: velero\$/,/helm:/ s#(^[[:space:]]*targetRevision: ).*#\1$VELERO_CHART_VERSION#" \
  "Velero Helm Chart $VELERO_CHART_VERSION"

# Velero Server Image
apply "$VELERO_VALUES" \
  "/^image:/,/^initContainers:/ s#(^[[:space:]]*tag: ).*#\1$VELERO_VERSION#" \
  "Velero $VELERO_VERSION"

# AWS Plugin Image
apply "$VELERO_VALUES" \
  "s#(image: velero/velero-plugin-for-aws:).*#\1$VELERO_AWS_PLUGIN_VERSION#" \
  "Velero AWS Plugin $VELERO_AWS_PLUGIN_VERSION"

# ----------------------------------------------------------------
# Gegenprüfungen
# ----------------------------------------------------------------

grep -q "^  kubernetes: $KUBERNETES_VERSION\$" "$KUBEONE_MANIFEST" \
  || die "Kubernetes-Version nicht gesetzt."

grep -A8 'releaseName: cilium$' "$KUBEONE_MANIFEST" \
  | grep -q "version: \"$CILIUM_VERSION\"" \
  || die "Cilium-Version nicht gesetzt."

grep -q "argo-cd/$ARGOCD_VERSION/manifests" "$ARGOCD_KUSTOMIZATION" \
  || die "Argo-CD-Version nicht gesetzt."

grep -q "local-path-provisioner/$LOCAL_PATH_PROVISIONER_VERSION/deploy" "$LOCAL_PATH_KUSTOMIZATION" \
  || die "local-path-Version nicht gesetzt."

grep -A5 'chart: velero$' "$VELERO_APPLICATION" \
  | grep -q "targetRevision: $VELERO_CHART_VERSION" \
  || die "Velero-Chart-Version nicht gesetzt."

grep -A3 '^image:' "$VELERO_VALUES" \
  | grep -q "tag: $VELERO_VERSION" \
  || die "Velero-Version nicht gesetzt."

grep -q "image: velero/velero-plugin-for-aws:$VELERO_AWS_PLUGIN_VERSION" "$VELERO_VALUES" \
  || die "Velero-AWS-Plugin-Version nicht gesetzt."

echo ""
echo "[OK] Alle Versionen erfolgreich synchronisiert."
