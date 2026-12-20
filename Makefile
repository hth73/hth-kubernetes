SHELL := /bin/bash
.DEFAULT_GOAL := help

.NOTPARALLEL:

# ----------------------------------------------------------------
# Pfade
# ----------------------------------------------------------------
REPO_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

# Das zweite Repo (Packer, Vagrant, KubeOne) liegt daneben
ANSIBLE_WKS_DIR ?= $(abspath $(REPO_ROOT)/../hth-ansible-wks)
KUBEONE_KUBECONFIG := $(ANSIBLE_WKS_DIR)/inventory/kubeone/kubernetes-kubeconfig

export KUBECONFIG := $(HOME)/.kube/config

# ----------------------------------------------------------------
# Versionen: zentral in versions.env (an hth-ansible-wks weitergereicht)
# ----------------------------------------------------------------
VERSIONS_FILE := $(REPO_ROOT)/versions.env
include $(VERSIONS_FILE)
export VERSIONS_FILE ANSIBLE_WKS_DIR

OPENBAO := ./scripts/openbao.sh

.PHONY: help all cluster versions check-tools kubeone kubeconfig platform \
        export-ca-certs deploy-local-path-storage hubble deploy-argocd \
        openbao openbao-status openbao-init openbao-unseal openbao-configure openbao-seed \
        k3s k8s bootstrap-k3s bootstrap-k8s

help:
	@echo "KubeOne-Cluster komplett aufbauen (nach Packer + Vagrant):"
	@echo "  make cluster                    versions, check-tools, kubeone, kubeconfig, platform,"
	@echo "                                  export-ca-certs, local-path, hubble, argocd, openbao"
	@echo ""
	@echo "Einzelschritte in dieser Reihenfolge:"
	@echo "  make versions                   versions.env in kubeone.yaml und Kustomizations eintragen"
	@echo "  make check-tools                kubeone- und bao-CLI mit versions.env vergleichen"
	@echo "  make kubeone                    Kubernetes + Cilium (+ Hubble) mit KubeOne"
	@echo "  make kubeconfig                 KubeOne-Kubeconfig nach ~/.kube/config kopieren"
	@echo "  make platform                   cert-manager (Root-/Sub-CA) und Traefik"
	@echo "  make export-ca-certs            CA-Zertifikate exportieren und lokal vertrauen"
	@echo "  make deploy-local-path-storage  local-path StorageClass"
	@echo "  make hubble                     Ingress + Zertifikat für die Hubble UI"
	@echo "  make deploy-argocd              Argo CD + root-app (ab hier übernimmt Argo CD)"
	@echo "  make openbao                    OpenBao warten, init, unseal, configure, seed"
	@echo ""
	@echo "OpenBao einzeln:"
	@echo "  make openbao-status             Seal-Status und ClusterSecretStore anzeigen"
	@echo "  make openbao-init               Einmalig initialisieren, Keys nach gopass"
	@echo "  make openbao-unseal             Entsperren (z. B. nach vagrant up)"
	@echo "  make openbao-configure          KV v2, Auth kubernetes, Policies, Role eso"
	@echo "  make openbao-seed               Werte aus infrastructure/openbao/seed.conf einspielen"
	@echo ""
	@echo "Ältere Varianten (Fedora CoreOS):"
	@echo "  make k3s / make k8s             K3s bzw. kubeadm mit scripts/*/bootstrap.sh"
	@echo ""
	@echo "Versionen ($(VERSIONS_FILE)):"
	@echo "  Kubernetes $(KUBERNETES_VERSION), Cilium $(CILIUM_VERSION), KubeOne $(KUBEONE_VERSION)"
	@echo "  cert-manager $(CERT_MANAGER_VERSION), Traefik-Chart $(TRAEFIK_VERSION)"
	@echo "  Argo CD $(ARGOCD_VERSION), local-path $(LOCAL_PATH_PROVISIONER_VERSION), OpenBao-CLI $(OPENBAO_VERSION)"

all: cluster

# ----------------------------------------------------------------
# Kompletter Aufbau KubeOne-Cluster
# ----------------------------------------------------------------
cluster: versions check-tools kubeone kubeconfig platform export-ca-certs \
         deploy-local-path-storage hubble deploy-argocd openbao
	@echo ""
	@echo "[INFO] Cluster steht. Argo CD rollt den Rest Wave für Wave aus:"
	@echo "       kubectl get applications -n argocd -w"

versions:
	./scripts/sync-versions.sh

check-tools:
	@for cmd in kubeone kubectl helm jq gopass bao; do \
		command -v $$cmd >/dev/null || { echo "[ERROR] '$$cmd' fehlt."; exit 1; }; \
	done
	@have="$$(kubeone version | jq -r '.kubeone.gitVersion')"; \
	if [[ "$$have" != "$(KUBEONE_VERSION)" ]]; then \
		echo "[ERROR] kubeone $$have installiert, versions.env verlangt $(KUBEONE_VERSION)."; exit 1; \
	fi; \
	echo "[OK]      kubeone $$have"
	@have="$$(bao version | awk '{print $$2}' | sed 's/^v//')"; \
	if [[ "$$have" != "$(OPENBAO_VERSION)" ]]; then \
		echo "[WARN]    bao-CLI $$have, versions.env nennt $(OPENBAO_VERSION)."; \
	else \
		echo "[OK]      bao $$have"; \
	fi

# ----------------------------------------------------------------
# Basis und Plattform: laufen in hth-ansible-wks
# ----------------------------------------------------------------
kubeone:
	$(MAKE) -C "$(ANSIBLE_WKS_DIR)" bootstrap

kubeconfig:
	@test -s "$(KUBEONE_KUBECONFIG)" || { echo "[ERROR] $(KUBEONE_KUBECONFIG) fehlt. Erst 'make kubeone'."; exit 1; }
	install -D -m 0600 "$(KUBEONE_KUBECONFIG)" "$(KUBECONFIG)"

platform:
	$(MAKE) -C "$(ANSIBLE_WKS_DIR)" platform \
		CERT_MANAGER_VERSION="$(CERT_MANAGER_VERSION)" \
		TRAEFIK_VERSION="$(TRAEFIK_VERSION)"
	kubectl wait --for=condition=Ready certificate/k8s-root-ca -n cert-manager --timeout=300s
	kubectl wait --for=condition=Ready certificate/k8s-sub-ca -n cert-manager --timeout=300s

# ----------------------------------------------------------------
# Plattform in diesem Repo
# ----------------------------------------------------------------
export-ca-certs:
	./scripts/export-ca-certs.sh

deploy-local-path-storage:
	kubectl apply -k ./infrastructure/local-path-storage

# Hubble selbst installiert KubeOne (hubble.enabled in den Cilium-Values)
hubble:
	kubectl rollout status deployment/hubble-ui -n kube-system --timeout=300s
	kubectl apply -f ./infrastructure/cilium/server-certificate.yaml
	kubectl apply -f ./infrastructure/cilium/hubble-ui-ingress.yaml
	kubectl wait --for=condition=Ready certificate/hubble.htdom.lan -n kube-system --timeout=120s

deploy-argocd:
	kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -k ./infrastructure/argocd
	kubectl rollout status deployment/argocd-server -n argocd --timeout=300s
	kubectl wait -n argocd --for=jsonpath='{.data.server\.insecure}'=true configmap/argocd-cmd-params-cm --timeout=60s
	kubectl rollout restart deployment/argocd-server -n argocd
	kubectl rollout status deployment/argocd-server -n argocd --timeout=180s
	kubectl rollout status deployment/argocd-repo-server -n argocd --timeout=300s

# ----------------------------------------------------------------
# OpenBao: Argo CD installiert den Pod (Wave 20), danach bleibt die
# root-app stehen, bis OpenBao entsperrt ist. Details:
# infrastructure/openbao/README.md
# ----------------------------------------------------------------
openbao:
	$(OPENBAO) all

openbao-status:
	$(OPENBAO) status

openbao-init:
	$(OPENBAO) wait
	$(OPENBAO) init

openbao-unseal:
	$(OPENBAO) unseal

openbao-configure:
	$(OPENBAO) configure

openbao-seed:
	$(OPENBAO) seed

# ----------------------------------------------------------------
# Ältere Varianten (Fedora CoreOS, eigene Bootstrap-Skripte)
# ----------------------------------------------------------------
k3s: bootstrap-k3s export-ca-certs deploy-local-path-storage deploy-argocd
k8s: bootstrap-k8s export-ca-certs deploy-local-path-storage deploy-argocd

bootstrap-k3s:
	./scripts/k3s/bootstrap.sh

bootstrap-k8s:
	./scripts/k8s/bootstrap.sh
