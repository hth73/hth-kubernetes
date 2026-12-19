SHELL := /bin/bash

export KUBECONFIG := $(HOME)/.kube/config

.NOTPARALLEL:

.PHONY: help all k3s k8s bootstrap-k3s bootstrap-k8s export-ca-certs deploy-local-path-storage deploy-argocd

# Standard-Setup
all: k8s

help:
	@echo "Available targets:"
	@echo "  make k3s                        Install K3s setup"
	@echo "  make k8s                        Install kubeadm Kubernetes setup"
	@echo "  make all                        Same as make k8s"
	@echo "  make bootstrap-k3s              Bootstrap K3s infrastructure"
	@echo "  make bootstrap-k8s              Bootstrap kubeadm infrastructure"
	@echo "  make export-ca-certs            Export CA certificates"
	@echo "  make deploy-local-path-storage  Deploy local-path StorageClass"
	@echo "  make deploy-argocd              Install Argo CD"

k3s: bootstrap-k3s export-ca-certs deploy-local-path-storage deploy-argocd
k8s: bootstrap-k8s export-ca-certs deploy-local-path-storage deploy-argocd

bootstrap-k3s:
	./scripts/k3s/bootstrap.sh

bootstrap-k8s:
	./scripts/k8s/bootstrap.sh

export-ca-certs:
	./scripts/export-ca-certs.sh

deploy-local-path-storage:
	kubectl apply -k ./infrastructure/local-path-storage

deploy-argocd:
	kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -k ./infrastructure/argocd
	kubectl rollout status deployment/argocd-server -n argocd --timeout=300s
	kubectl wait -n argocd --for=jsonpath='{.data.server\.insecure}'=true configmap/argocd-cmd-params-cm --timeout=60s
	kubectl rollout restart deployment/argocd-server -n argocd
	kubectl rollout status deployment/argocd-server -n argocd --timeout=180s
	kubectl rollout status deployment/argocd-repo-server -n argocd --timeout=300s
