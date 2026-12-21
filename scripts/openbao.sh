#!/usr/bin/env bash
# ----------------------------------------------------------------
# OpenBao im Cluster initialisieren, entsperren, konfigurieren und befüllen.
#
# OpenBao ist pro Cluster und kurzlebig. Die dauerhafte Quelle aller
# Werte ist gopass; dieses Skript spielt sie nach jedem Neuaufbau ein.
#
# Aufruf:  scripts/openbao.sh <befehl>
#   status     Seal-Status und ClusterSecretStore anzeigen
#   wait       warten, bis der Pod openbao-0 läuft (Argo CD, Wave 20)
#   init       einmalig initialisieren, Keys + Root-Token nach gopass
#   unseal     mit 3 Unseal-Keys aus gopass entsperren
#   configure  KV v2, Auth kubernetes, Policies, Role für ESO
#   seed       Werte aus infrastructure/openbao/seed.conf einspielen
#   all        wait + init + unseal + configure + seed
#
# Alle Schritte sind wiederholbar: Was schon erledigt ist, wird übersprungen.
# ----------------------------------------------------------------
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

# --- Einstellungen (per Umgebungsvariable überschreibbar) -------
NAMESPACE="${OPENBAO_NAMESPACE:-openbao}"
POD="${OPENBAO_POD:-openbao-0}"
GOPASS_INIT="${OPENBAO_GOPASS_INIT:-homelab/openbao/kubeone/init}"
WAIT_TIMEOUT="${OPENBAO_WAIT_TIMEOUT:-900}"
KEY_SHARES="${OPENBAO_KEY_SHARES:-5}"
KEY_THRESHOLD="${OPENBAO_KEY_THRESHOLD:-3}"

POLICY_DIR="${OPENBAO_POLICY_DIR:-$REPO_ROOT/infrastructure/openbao/policies}"
SEED_FILE="${OPENBAO_SEED_FILE:-$REPO_ROOT/infrastructure/openbao/seed.conf}"

KV_MOUNT="secret"
K8S_HOST="https://kubernetes.default.svc:443"
ESO_ROLE="eso"
ESO_SA="eso"
ESO_NAMESPACE="external-secrets"
ESO_POLICY="eso-read"

# Das lokale bao-CLI spricht über Traefik mit OpenBao
export BAO_ADDR="${BAO_ADDR:-https://bao.htdom.lan}"
export BAO_CACERT="${BAO_CACERT:-$REPO_ROOT/k8s-root-ca.crt}"

# --- Hilfsfunktionen --------------------------------------------
info()  { echo "[INFO] $*"; }
warn()  { echo "[WARN] $*" >&2; }
die()   { echo "[ERROR] $*" >&2; exit 1; }

require() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' fehlt. Bitte installieren."
  done
}

# bao im Pod ausführen. Nötig für init und unseal: Solange OpenBao
# versiegelt ist, ist der Pod nicht Ready und Traefik antwortet mit 503.
bao_pod() {
  kubectl exec -n "$NAMESPACE" "$POD" -- bao "$@"
}

# Seal-Status als JSON. bao status: Exit 0 = entsperrt, 2 = versiegelt, 1 = Fehler.
pod_status() {
  local out rc=0
  out="$(bao_pod status -format=json 2>/dev/null)" || rc=$?
  if [[ $rc -ne 0 && $rc -ne 2 ]]; then
    return 1
  fi
  printf '%s\n' "$out"
}

init_json() {
  gopass show "$GOPASS_INIT" 2>/dev/null
}

# Root-Token nur als Umgebungsvariable setzen, nicht ausgeben.
use_root_token() {
  local token
  token="$(init_json | jq -r '.root_token // empty')" \
    || die "Konnte '$GOPASS_INIT' nicht aus gopass lesen."
  [[ -n "$token" ]] || die "Kein root_token in '$GOPASS_INIT'."
  export BAO_TOKEN="$token"
}

# --- Befehle ----------------------------------------------------
cmd_status() {
  require kubectl jq
  local status
  status="$(pod_status)" || die "OpenBao-Pod $NAMESPACE/$POD nicht erreichbar."
  jq -r '"Initialized: \(.initialized)\nSealed:      \(.sealed)\nUnseal:      \(.progress)/\(.t)\nVersion:     \(.version)"' <<<"$status"
  if kubectl get clustersecretstore openbao >/dev/null 2>&1; then
    echo
    kubectl get clustersecretstore openbao
  fi
}

cmd_wait() {
  require kubectl
  info "Warte auf Pod $NAMESPACE/$POD (max. ${WAIT_TIMEOUT}s, Argo CD Wave 20) ..."
  local waited=0
  until pod_status >/dev/null 2>&1; do
    (( waited >= WAIT_TIMEOUT )) && die "Pod $NAMESPACE/$POD nach ${WAIT_TIMEOUT}s nicht bereit."
    sleep 10
    waited=$(( waited + 10 ))
  done
  info "Pod läuft, OpenBao antwortet."
}

cmd_init() {
  require kubectl jq gopass
  local status
  status="$(pod_status)" || die "OpenBao-Pod nicht erreichbar. Erst 'wait' ausführen."

  if [[ "$(jq -r '.initialized' <<<"$status")" == "true" ]]; then
    info "Bereits initialisiert, init übersprungen."
    return 0
  fi

  info "Initialisiere OpenBao ($KEY_SHARES Keys, $KEY_THRESHOLD zum Entsperren) ..."
  local result
  result="$(bao_pod operator init -key-shares="$KEY_SHARES" \
    -key-threshold="$KEY_THRESHOLD" -format=json)"

  # Ein vorhandener Eintrag stammt von einem früheren, nicht mehr existierenden
  # Tresor und wird überschrieben (gopass behält die Historie in Git).
  if printf '%s\n' "$result" | gopass insert -f -m "$GOPASS_INIT" >/dev/null \
     && init_json | jq -e '.root_token and (.unseal_keys_b64 | length > 0)' >/dev/null; then
    info "Unseal-Keys und Root-Token gespeichert in gopass: $GOPASS_INIT"
  else
    # Die Keys gibt es nur dieses eine Mal: niemals verlieren.
    local rescue
    rescue="$HOME/openbao-init-$(date +%Y%m%d-%H%M%S).json"
    ( umask 077; printf '%s\n' "$result" > "$rescue" )
    die "Speichern in gopass fehlgeschlagen. Keys liegen in $rescue - sofort sichern und danach löschen."
  fi
}

cmd_unseal() {
  require kubectl jq gopass
  local status
  status="$(pod_status)" || die "OpenBao-Pod nicht erreichbar."

  [[ "$(jq -r '.initialized' <<<"$status")" == "true" ]] \
    || die "OpenBao ist nicht initialisiert. Erst 'init' ausführen."

  if [[ "$(jq -r '.sealed' <<<"$status")" == "false" ]]; then
    info "Bereits entsperrt, unseal übersprungen."
  else
    # Angefangene Eingaben verwerfen, damit kein Key doppelt zählt
    if [[ "$(jq -r '.progress' <<<"$status")" != "0" ]]; then
      bao_pod operator unseal -reset >/dev/null
    fi

    local threshold i key
    threshold="$(jq -r '.t' <<<"$status")"
    info "Entsperre mit $threshold Keys ..."
    for (( i = 0; i < threshold; i++ )); do
      key="$(init_json | jq -r ".unseal_keys_b64[$i] // empty")"
      [[ -n "$key" ]] || die "Unseal-Key $i fehlt in '$GOPASS_INIT'."
      bao_pod operator unseal "$key" >/dev/null
    done

    status="$(pod_status)"
    [[ "$(jq -r '.sealed' <<<"$status")" == "false" ]] \
      || die "OpenBao ist nach $threshold Keys noch versiegelt. Passen die Keys zu diesem Tresor?"
    info "Entsperrt."
  fi

  kubectl wait --for=condition=Ready "pod/$POD" -n "$NAMESPACE" --timeout=120s >/dev/null
  info "Pod $POD ist Ready."
}

# Wartet, bis OpenBao über Traefik erreichbar ist (lokales bao-CLI).
wait_for_ingress() {
  require bao
  [[ -f "$BAO_CACERT" ]] || die "CA-Zertifikat $BAO_CACERT fehlt. Erst 'make export-ca-certs' ausführen."
  local waited=0
  until bao status >/dev/null 2>&1; do
    (( waited >= 120 )) && die "$BAO_ADDR nicht erreichbar. DNS-Eintrag für bao.htdom.lan und Ingress prüfen."
    sleep 5
    waited=$(( waited + 5 ))
  done
}

cmd_configure() {
  require bao jq gopass
  wait_for_ingress
  use_root_token

  # 1. Secret Engine KV v2 unter secret/
  if bao secrets list -format=json | jq -e --arg m "$KV_MOUNT/" 'has($m)' >/dev/null; then
    info "KV-Engine '$KV_MOUNT/' vorhanden."
  else
    info "Aktiviere KV v2 unter '$KV_MOUNT/' ..."
    bao secrets enable -path="$KV_MOUNT" kv-v2 >/dev/null
  fi

  # 2. Auth Method kubernetes
  if bao auth list -format=json | jq -e 'has("kubernetes/")' >/dev/null; then
    info "Auth Method 'kubernetes/' vorhanden."
  else
    info "Aktiviere Auth Method 'kubernetes' ..."
    bao auth enable -description="Kubernetes ServiceAccounts dieses Clusters" kubernetes >/dev/null
  fi

  # OpenBao läuft im Cluster: CA und eigener Token kommen automatisch aus dem Pod.
  # OPENBAO_K8S_CA_CERT nur setzen, wenn OpenBao außerhalb des Clusters läuft.
  local -a k8s_args=("kubernetes_host=$K8S_HOST")
  [[ -n "${OPENBAO_K8S_CA_CERT:-}" ]] && k8s_args+=("kubernetes_ca_cert=@$OPENBAO_K8S_CA_CERT")
  bao write auth/kubernetes/config "${k8s_args[@]}" >/dev/null
  info "Auth kubernetes zeigt auf $K8S_HOST."

  # 3. Policies: jede Datei <name>.hcl wird zur Policy <name>
  local policy name
  shopt -s nullglob
  for policy in "$POLICY_DIR"/*.hcl; do
    name="$(basename "$policy" .hcl)"
    bao policy write "$name" "$policy" >/dev/null
    info "Policy '$name' geschrieben."
  done
  shopt -u nullglob

  # 4. Role: ServiceAccount eso im Namespace external-secrets bekommt eso-read
  bao write "auth/kubernetes/role/$ESO_ROLE" \
    bound_service_account_names="$ESO_SA" \
    bound_service_account_namespaces="$ESO_NAMESPACE" \
    policies="$ESO_POLICY" \
    ttl=1h \
    max_ttl=24h >/dev/null
  info "Role '$ESO_ROLE' -> $ESO_NAMESPACE/$ESO_SA mit Policy '$ESO_POLICY'."
}

# seed.conf: je Zeile "<kv-pfad> <schlüssel> <wert>".
# Ein Wert "gopass:<pfad>" wird mit vollständigem Inhalt aus gopass gelesen.
cmd_seed() {
  require bao jq gopass
  [[ -f "$SEED_FILE" ]] || die "Seed-Datei $SEED_FILE fehlt."
  wait_for_ingress
  use_root_token

  # Werte je KV-Pfad zu einem JSON-Objekt sammeln
  local -A docs=()
  local -a order=()
  local path key value lineno=0
  while read -r path key value || [[ -n "${path:-}" ]]; do
    lineno=$(( lineno + 1 ))
    [[ -z "${path:-}" || "$path" == \#* ]] && continue
    [[ -n "${key:-}" && -n "${value:-}" ]] || die "$SEED_FILE:$lineno: erwartet '<pfad> <schlüssel> <wert>'."

    if [[ "$value" == gopass:* ]]; then
      local gp="${value#gopass:}"
      value="$(gopass show "$gp" 2>/dev/null |
        awk 'NR == 1 && /^Secret: / { next }
             NR == 2 && /^$/ { next }
             { print }')" \
        || die "$SEED_FILE:$lineno: gopass-Eintrag '$gp' fehlt. Anlegen z. B. mit: gopass generate $gp 24"
      [[ -n "$value" ]] || die "$SEED_FILE:$lineno: gopass-Eintrag '$gp' ist leer."
    fi

    if [[ -z "${docs[$path]+x}" ]]; then
      docs[$path]='{}'
      order+=("$path")
    fi
    docs[$path]="$(jq -c --arg k "$key" --arg v "$value" '. + {($k): $v}' <<<"${docs[$path]}")"
  done < "$SEED_FILE"

  (( ${#order[@]} > 0 )) || { warn "Keine Einträge in $SEED_FILE."; return 0; }

  # Werte per stdin übergeben, damit sie nicht in der Prozessliste stehen
  for path in "${order[@]}"; do
    printf '%s' "${docs[$path]}" | bao kv put "$KV_MOUNT/$path" - >/dev/null
    info "Geschrieben: $KV_MOUNT/$path ($(jq -r 'keys | join(", ")' <<<"${docs[$path]}"))"
  done
}

cmd_all() {
  cmd_wait
  cmd_init
  cmd_unseal
  cmd_configure
  cmd_seed
  info "OpenBao ist bereit. ESO verbindet sich automatisch (ClusterSecretStore 'openbao')."
}

usage() {
  sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  status)    cmd_status ;;
  wait)      cmd_wait ;;
  init)      cmd_init ;;
  unseal)    cmd_unseal ;;
  configure) cmd_configure ;;
  seed)      cmd_seed ;;
  all)       cmd_all ;;
  -h|--help|help|"") usage ;;
  *) usage; exit 1 ;;
esac
