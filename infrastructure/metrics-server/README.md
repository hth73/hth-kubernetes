# metrics-server – Ressourcen-Metriken für kubectl top und HPA

<img src="https://img.shields.io/badge/Kubernetes-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/Cert%20Manager-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" />

---

* [metrics-server auf GitHub](https://github.com/kubernetes-sigs/metrics-server)

---

[Back to home](../../README.md)

---

## Übersicht

Der metrics-server fragt regelmäßig den Kubelet jedes Nodes nach CPU- und RAM-Verbrauch und stellt die
Werte über die **Metrics API** (`metrics.k8s.io`) bereit. Darauf bauen `kubectl top`, der
Horizontal Pod Autoscaler und Dashboards wie Headlamp auf. Er speichert keine Historie.

```mermaid
flowchart LR
  kubelet["Kubelet je Node<br/>:10250 /metrics/resource"] --> ms["metrics-server<br/>(kube-system)"]
  ms --> api["kube-apiserver<br/>APIService v1beta1.metrics.k8s.io"]
  api --> top["kubectl top / HPA / Headlamp"]
```

Wer metrics-server installiert, hängt von der Variante ab:

| Variante | metrics-server kommt von |
| -------- | ------------------------ |
| K3s | K3s bringt ihn selbst mit |
| KubeOne | KubeOne (`features.metricsServer.enable: true`) |
| kubeadm / manuell | dieses Verzeichnis (`kubectl apply -k`) |

## Dateien

| Datei | Inhalt |
| ----- | ------ |
| [command.txt](command.txt) | Download-Befehl für das Upstream-Manifest `v0.9.0` |
| [components.yaml](components.yaml) | Upstream-Manifest `v0.9.0`, unverändert |
| [components-with-tls.yaml](components-with-tls.yaml) | angepasste Kopie mit Zertifikat aus cert-manager |
| [server-certificate.yaml](server-certificate.yaml) | `Certificate` `metrics-server` von der `ClusterIssuer` `k8s-sub-ca` |
| [kustomization.yaml](kustomization.yaml) | Zertifikat + `components-with-tls.yaml` |

## TLS mit cert-manager

Das Upstream-Manifest nutzt ein selbstsigniertes Zertifikat, und der API-Server vertraut ihm mit
`insecureSkipTLSVerify: true`. Die Variante in diesem Verzeichnis ersetzt das durch die eigene PKI:

| Änderung in `components-with-tls.yaml` | Wirkung |
| -------------------------------------- | ------- |
| `--tls-cert-file` / `--tls-private-key-file` aus Secret `metrics-server-pki-secret` | metrics-server präsentiert ein Zertifikat der Sub-CA (DNS `metrics-server.kube-system.svc`) |
| APIService: `insecureSkipTLSVerify: false` | der API-Server prüft das Zertifikat |
| APIService: `cert-manager.io/inject-ca-from-secret: cert-manager/k8s-sub-ca-secret` | cert-manager (cainjector) trägt die Sub-CA als `caBundle` ein |
| `--kubelet-insecure-tls` | die Kubelet-Zertifikate selbst werden **nicht** geprüft (Kubelets haben selbstsignierte Zertifikate) |

Das Zertifikat ist 90 Tage gültig (`duration: 2160h`) und wird 15 Tage vorher erneuert.

## Installation (nur kubeadm / manuell)

Voraussetzung: cert-manager mit der `ClusterIssuer` `k8s-sub-ca` (siehe [cert-manager](../cert-manager/README.md)).

```bash
kubectl apply -k infrastructure/metrics-server
kubectl rollout status deployment/metrics-server -n kube-system
```

## Prüfen

```bash
kubectl get apiservice v1beta1.metrics.k8s.io
# AVAILABLE muss True sein

kubectl top nodes
kubectl top pods -A

kubectl get certificate -n kube-system metrics-server
```
