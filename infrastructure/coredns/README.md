# CoreDNS – DNS im Cluster

<img src="https://img.shields.io/badge/CoreDNS-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/Helm-0F1689?style=flat&logo=helm&labelColor=ffffff&logoColor=0F1689" />

---

* [CoreDNS Dokumentation](https://coredns.io/manual/toc/)
* [CoreDNS Helm-Chart](https://github.com/coredns/helm)

---

[Back to home](../../README.md)

---

## Übersicht

CoreDNS beantwortet die DNS-Anfragen aller Pods. Jeder Service bekommt einen Namen der Form
`<service>.<namespace>.svc.cluster.local`, z. B. `petclinic.petclinic.svc.cluster.local`.
Externe Namen leitet CoreDNS an einen Upstream-DNS weiter.

Wer CoreDNS installiert, hängt von der Clustervariante ab:

| Variante | CoreDNS kommt von | Dieses Verzeichnis |
| -------- | ----------------- | ------------------ |
| K3s | Helm-Chart `coredns/coredns` `1.49.0` aus [scripts/k3s/bootstrap.sh](../../scripts/k3s/bootstrap.sh) | ja, [values.yaml](values.yaml) |
| kubeadm | kubeadm-Addon | nein |
| Kubespray | Kubespray | nein |
| KubeOne | KubeOne (kubeadm-Addon) plus **NodeLocal DNSCache** (`features.nodeLocalDNS.deploy: true`) | nein |

## Dateien

| Datei | Inhalt |
| ----- | ------ |
| [values.yaml](values.yaml) | Helm-Values für K3s: 2 Replicas, Service `kube-dns` auf `10.43.0.10`, Forward an `10.0.2.3` |
| [coredns-custom.yaml](coredns-custom.yaml) | ConfigMap `coredns-custom` als Platzhalter für eigene Zonen/Overrides (derzeit leer) |

Die Plugin-Kette aus [values.yaml](values.yaml):

| Plugin | Aufgabe |
| ------ | ------- |
| `errors`, `health` (`lameduck 5s`), `ready` | Fehler-Logs, Liveness/Readiness |
| `kubernetes cluster.local in-addr.arpa ip6.arpa` | Namen von Services und Pods (`pods insecure`, `ttl 30`) |
| `prometheus 0.0.0.0:9153` | Metriken für Prometheus/Dash0 |
| `forward . 10.0.2.3` | externe Namen an den DNS des VirtualBox-NAT-Adapters |
| `cache 30`, `loop`, `reload`, `loadbalance` | Cache, Schleifenerkennung, Neuladen der Konfiguration, Round-Robin |

`dnsPolicy: Default` sorgt dafür, dass CoreDNS selbst nicht über den Cluster-DNS auflöst.

> `10.43.0.10` ist die DNS-IP des K3s-Service-Netzes. Für das Service-Netz `10.96.0.0/12`
> (kubeadm/KubeOne) passt dieser Wert nicht.

## NodeLocal DNSCache (KubeOne)

Im KubeOne-Cluster läuft zusätzlich `node-local-dns` als DaemonSet, einer pro Node.
Er lauscht im Host-Netzwerk auf einer Link-Local-Adresse (üblich `169.254.20.10`), und der Kubelet
trägt diese Adresse als Nameserver in die `/etc/resolv.conf` jedes Pods ein.

```mermaid
flowchart LR
  pod["Pod<br/>fragt petclinic.petclinic.svc.cluster.local"] --> nld["node-local-dns<br/>Cache auf demselben Node"]
  nld -->|"Treffer"| pod
  nld -->|"cluster.local"| coredns["CoreDNS<br/>(kube-system)"]
  nld -->|"externe Namen"| up["Upstream-DNS"]
```

- Die Anfrage verlässt den Node nicht, solange die Antwort im Cache liegt.
- Sonst fragt der Cache bei CoreDNS (für `cluster.local`) bzw. direkt beim Upstream nach.

## Metriken für Dash0

CoreDNS hat standardmäßig keine `prometheus.io/scrape`-Annotation, `node-local-dns` schon (Port `9253`).
Damit Dash0 auch CoreDNS scrapt, wurde das Deployment annotiert:

```bash
kubectl patch deployment coredns -n kube-system --type merge -p '{
  "spec": {"template": {"metadata": {"annotations": {
    "prometheus.io/scrape": "true",
    "prometheus.io/port": "9153"
  }}}}
}'
kubectl rollout status deployment/coredns -n kube-system
```

> Der Patch liegt nicht im Repository. Bei einem `kubeone apply`, das CoreDNS neu ausrollt, kann er
> verloren gehen und muss wiederholt werden.

## Prüfen

```bash
kubectl get pods -n kube-system -l k8s-app=kube-dns -o wide
kubectl get svc -n kube-system kube-dns
kubectl get ds -n kube-system node-local-dns        # nur KubeOne

# Scrape-Annotationen von CoreDNS und node-local-dns
kubectl get pods -n kube-system \
  -o custom-columns='NAME:.metadata.name,SCRAPE:.metadata.annotations.prometheus\.io/scrape,PORT:.metadata.annotations.prometheus\.io/port' \
  | grep -Ei 'dns|NAME'

# DNS-Test aus einem Pod
kubectl run dnstest --rm -it --restart=Never --image=busybox:1.37 -- \
  nslookup kubernetes.default.svc.cluster.local
```
