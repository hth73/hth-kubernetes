# Cilium – Netzwerk, Routing und Verschlüsselung im Cluster

<img src="https://img.shields.io/badge/Cilium-F8C517?style=flat&logo=cilium&labelColor=ffffff&logoColor=F8C517" /> <img src="https://img.shields.io/badge/eBPF-000000?style=flat&logo=linux&labelColor=ffffff&logoColor=000000" /> <img src="https://img.shields.io/badge/WireGuard-88171A?style=flat&logo=wireguard&labelColor=ffffff&logoColor=88171A" /> <img src="https://img.shields.io/badge/Kubernetes-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" />

---

* [Cilium Dokumentation](https://docs.cilium.io/en/stable/)
* [Cilium Helm Reference](https://docs.cilium.io/en/stable/helm-reference/)

---

[Back to home](../../README.md)

---

### Inhaltsverzeichnis

* [Übersicht](#übersicht)
* [Schaubild: wie alles zusammenspielt](#schaubild-wie-alles-zusammenspielt)
* [Bausteine](#bausteine)
* [Cilium in den Clustervarianten](#cilium-in-den-clustervarianten)
* [IPAM: woher Pods ihre IP bekommen](#ipam-woher-pods-ihre-ip-bekommen)
* [Routing: Native Routing und VXLAN](#routing-native-routing-und-vxlan)
* [kube-proxy-Ersatz und Services](#kube-proxy-ersatz-und-services)
* [WireGuard-Verschlüsselung](#wireguard-verschlüsselung)
* [Abgrenzung zu MetalLB und Traefik](#abgrenzung-zu-metallb-und-traefik)
* [Hubble](#hubble)
* [Dateien in diesem Verzeichnis](#dateien-in-diesem-verzeichnis)
* [Prüfen](#prüfen)
* [Bekannte Punkte](#bekannte-punkte)

---

## Übersicht

Cilium ist das **CNI** (Container Network Interface) des Clusters. Es übernimmt mit eBPF-Programmen im
Linux-Kernel alles, was zwischen Pods, Nodes und Services passiert:

- **IP-Adressen für Pods** (IPAM)
- **Routing** zwischen Pods auf verschiedenen Nodes
- **Service-Load-Balancing** als Ersatz für kube-proxy (ClusterIP, NodePort, LoadBalancer)
- **Verschlüsselung** des Pod-Verkehrs zwischen Nodes mit WireGuard
- **Network Policies** und Beobachtbarkeit (Hubble)

Im KubeOne-Cluster wird Cilium `1.20.6` von KubeOne als Helm-Release installiert, noch vor dem
Worker-Join. Die Values dafür liegen in hth-ansible-wks
([inventory/kubeone/helm/values/cilium.yaml](https://github.com/hth73/hth-ansible-wks/blob/main/inventory/kubeone/helm/values/cilium.yaml)).
Dieses Verzeichnis enthält die Values für K3s/kubeadm und das Hubble-Ingress.

## Schaubild: wie alles zusammenspielt

```mermaid
flowchart TB
  client["Client im Heimnetz"]

  subgraph lan["Bridged LAN 192.168.178.0/24 (enp0s8)"]
    direction LR
    subgraph m1["flatcar-master1 · 192.168.178.210"]
      api["kube-apiserver :6443"]
      op["cilium-operator<br/>Pools, CRDs"]
      a1["cilium-agent (eBPF)"]
      p1["Pods<br/>172.20.210.0/24"]
    end
    subgraph w1["flatcar-worker1 · 192.168.178.213"]
      a2["cilium-agent (eBPF)"]
      p2["Pods 172.20.213.0/24<br/>z. B. Traefik"]
      sp1["MetalLB-Speaker"]
    end
    subgraph w2["flatcar-worker2 · 192.168.178.214"]
      a3["cilium-agent (eBPF)"]
      p3["Pods 172.20.214.0/24<br/>z. B. petclinic-0"]
      sp2["MetalLB-Speaker"]
    end
  end

  nat["enp0s3 (VirtualBox NAT)<br/>Egress ins Internet, Masquerading"]

  client -->|"192.168.178.230 (ARP von MetalLB)"| sp1
  sp1 -.->|"Paket landet auf dem Node"| a2
  a2 -->|"LoadBalancer → Traefik-Pod (eBPF)"| p2
  p2 -->|"Service petclinic → Pod"| a2
  a2 <==>|"WireGuard-Tunnel<br/>Native Routing 172.20.0.0/16"| a3
  a3 --> p3
  a1 <==>|"WireGuard"| a2
  a1 <==>|"WireGuard"| a3
  a1 & a2 & a3 -.->|"Watch Services, Endpoints, Policies"| api
  op -.->|"CiliumPodIPPool, CiliumNodeConfig"| api
  p3 -->|"Egress"| nat
```

Kurz gesagt:

- **MetalLB** sorgt nur dafür, dass Pakete an `192.168.178.230` auf einem Node ankommen.
- **Cilium** übernimmt ab dem Node alles Weitere: Service → Pod, Node → Node, Verschlüsselung.
- **Traefik** ist für Cilium ein ganz normaler Pod hinter einem Service.

## Bausteine

| Komponente | Läuft als | Aufgabe |
| ---------- | --------- | ------- |
| `cilium-agent` | DaemonSet, ein Pod pro Node | lädt die eBPF-Programme, verwaltet Pod-Interfaces, Routen, WireGuard, Service-Maps |
| `cilium-operator` | Deployment (`replicas: 1`) | clusterweite Aufgaben: IP-Pools, CRDs, Aufräumen |
| `cilium-envoy` | DaemonSet | L7-Proxy für Policies auf HTTP-Ebene |
| CRDs | `CiliumNode`, `CiliumPodIPPool`, `CiliumNodeConfig`, `CiliumNetworkPolicy`, … | Zustand und Konfiguration im Kubernetes-API |
| `cilium-node-ipam` | lokales Helm-Chart (KubeOne) | legt je Node eine `CiliumNodeConfig` mit dem festen Pool an |

## Cilium in den Clustervarianten

| | K3s | kubeadm | KubeOne |
| - | --- | ------- | ------- |
| Installiert von | [scripts/k3s/bootstrap.sh](../../scripts/k3s/bootstrap.sh) | Hand, siehe [README_k8s_kubeadm.md](../../README_k8s_kubeadm.md) | KubeOne `helmReleases` |
| Version | `1.20.4` | `1.20.4` | `1.20.6` |
| Values | [values_vxlan.yaml](values_vxlan.yaml) (Standard) oder [values_native.yaml](values_native.yaml) | eine der beiden | `inventory/kubeone/helm/values/cilium.yaml` (hth-ansible-wks) |
| IPAM | `cluster-pool` | `cluster-pool` | `multi-pool`, festes `/24` pro Node |
| Routing | VXLAN oder Native | VXLAN oder Native | Native |
| Pod-Netz | `10.100.0.0/16` (VXLAN) bzw. `172.20.0.0/16` | wie K3s | `172.20.0.0/16` |
| Node-Netz | Host-Only `192.168.56.0/24` | Host-Only `192.168.56.0/24` | Bridged `192.168.178.0/24` |
| API-Server | `192.168.56.10:6443` | `192.168.56.10:6443` | `192.168.178.210:6443` |
| WireGuard | nur Native | nur Native | ja |
| Hubble | Relay + UI | Relay + UI | Relay + UI |

## IPAM: woher Pods ihre IP bekommen

**KubeOne: `multi-pool` mit festem Pool pro Node**

```text
Node               Node-IP            Pool           Pod-CIDR
flatcar-master1    192.168.178.210    master-pool    172.20.210.0/24
flatcar-worker1    192.168.178.213    worker1-pool   172.20.213.0/24
flatcar-worker2    192.168.178.214    worker2-pool   172.20.214.0/24
```

Das dritte Oktett des Pod-CIDR entspricht dem letzten Oktett der Node-IP. An einer Pod-IP ist damit
sofort erkennbar, auf welchem Node der Pod läuft.

Ablauf beim Start eines Nodes:

1. Der `cilium-operator` legt die Pools aus `ipam.operator.autoCreateCiliumPodIPPools` als
   `CiliumPodIPPool` an.
2. Das Chart `cilium-node-ipam` hat vorher je Node eine `CiliumNodeConfig` angelegt
   (`ipam-default-ip-pool: <pool>`, Auswahl per `kubernetes.io/hostname`).
3. Der `cilium-agent` startet, liest die `CiliumNodeConfig` seines Nodes und vergibt Pod-IPs nur aus
   diesem Pool.

Details und das Hinzufügen eines Nodes: [README_k8s_kubeone.md, Abschnitt 6.3](../../README_k8s_kubeone.md#63-feste-pod-cidrs-pro-node).

**K3s / kubeadm: `cluster-pool`**

Der Operator teilt das Pod-Netz in `/24`-Blöcke und gibt jedem Node den nächsten freien Block.
Welcher Node welchen Block bekommt, ist nicht festgelegt.

## Routing: Native Routing und VXLAN

```mermaid
flowchart LR
  subgraph native["Native Routing (KubeOne, values_native.yaml)"]
    direction LR
    n1["Pod 172.20.213.5<br/>worker1"] -->|"Route: 172.20.214.0/24 via 192.168.178.214<br/>(autoDirectNodeRoutes)"| n2["Pod 172.20.214.7<br/>worker2"]
  end
  subgraph vxlan["VXLAN-Overlay (values_vxlan.yaml)"]
    direction LR
    v1["Pod 10.100.1.5<br/>worker1"] -->|"Pod-Paket in UDP 8472 verpackt<br/>Node-IP → Node-IP"| v2["Pod 10.100.2.7<br/>worker2"]
  end
```

| | Native Routing | VXLAN |
| - | -------------- | ----- |
| Prinzip | Pod-Pakete gehen unverändert über das Node-Netz; jeder Node kennt Routen zu den Pod-CIDRs der anderen | Pod-Pakete werden in UDP-Pakete zwischen den Node-IPs verpackt |
| Voraussetzung | alle Nodes im selben L2-Netz | nur IP-Verbindung zwischen den Nodes |
| Overhead | keiner, volle MTU | 50 Byte Header pro Paket |
| Schlüssel-Values | `routingMode: native`, `ipv4NativeRoutingCIDR: 172.20.0.0/16`, `autoDirectNodeRoutes: true` | `routingMode: tunnel`, `tunnelProtocol: vxlan` |

Im KubeOne-Cluster liegen alle Nodes im selben Bridged-LAN, darum Native Routing.
Auf jedem Node ist das mit `ip route` sichtbar:

```text
172.20.213.0/24 via 192.168.178.213 dev enp0s8
172.20.214.0/24 via 192.168.178.214 dev enp0s8
```

**Egress:** Verkehr von Pods nach außerhalb von `172.20.0.0/16` wird maskiert (SNAT auf die Node-IP).
Mit `egressMasqueradeInterfaces: enp0s3` geschieht das über den VirtualBox-NAT-Adapter.

## kube-proxy-Ersatz und Services

Mit `kubeProxyReplacement: true` gibt es keinen kube-proxy und keine iptables-Regeln für Services.
Stattdessen hält der `cilium-agent` in eBPF-Maps fest, welche Service-IP zu welchen Pod-IPs gehört.

| Service-Typ | Was Cilium macht |
| ----------- | ---------------- |
| `ClusterIP` (z. B. `10.96.x.x`) | Verbindung wird schon beim `connect()` im Pod auf eine Pod-IP umgeschrieben (Socket-LB) |
| `NodePort` (z. B. `30443`) | eBPF auf `enp0s8` nimmt Pakete an jedem Node an und leitet sie an einen Pod weiter |
| `LoadBalancer` (`192.168.178.230`) | wie NodePort, nur für die externe IP; die IP selbst vergibt und kündigt **MetalLB** an |

`k8sServiceHost` / `k8sServicePort` zeigen direkt auf den API-Server, weil es ohne kube-proxy beim
Start noch keine funktionierende `kubernetes`-ClusterIP gibt.

## WireGuard-Verschlüsselung

Mit `encryption.type: wireguard` baut jeder `cilium-agent` ein Interface `cilium_wg0` auf und tauscht
die öffentlichen Schlüssel über die `CiliumNode`-Resourcen aus. Pod-zu-Pod-Verkehr zwischen Nodes geht
dann verschlüsselt über UDP-Port `51871`.

- `nodeEncryption: false`: nur Pod-Verkehr wird verschlüsselt, nicht Node-zu-Node (z. B. Kubelet, SSH).
- Verkehr innerhalb eines Nodes wird nicht verschlüsselt (verlässt den Node nicht).

## Abgrenzung zu MetalLB und Traefik

Cilium könnte LoadBalancer-IPs selbst vergeben (LB-IPAM) und per ARP ankündigen (L2 Announcements),
und es hat einen eigenen Ingress-Controller. Im KubeOne-Cluster ist das bewusst getrennt:

| Aufgabe | zuständig | Cilium-Value |
| ------- | --------- | ------------ |
| LoadBalancer-IP vergeben | MetalLB (`lan-pool`) | `enableLBIPAM: false` |
| IP im LAN per ARP ankündigen | MetalLB (L2) | `l2announcements.enabled: false` |
| HTTP-Routing und TLS | Traefik + cert-manager | Cilium-Ingress nicht aktiviert |
| Pakete zum Pod bringen | **Cilium** | `kubeProxyReplacement: true` |

Siehe [MetalLB](../metallb/README.md) und [Traefik](../traefik/README.md).

## Hubble

Hubble zeigt den Netzwerkverkehr zwischen Pods (Flows, DNS, verworfene Pakete).

- K3s/kubeadm: Relay und UI sind aktiv; die UI ist über Traefik unter `https://hubble.htdom.lan`
  erreichbar ([hubble-ui-ingress.yaml](hubble-ui-ingress.yaml), Zertifikat
  [server-certificate.yaml](server-certificate.yaml) von `k8s-sub-ca`).
- KubeOne: Relay und UI aktiviert KubeOne über `hubble.enabled`, `hubble.relay.enabled` und
  `hubble.ui.enabled` in `inventory/kubeone/helm/values/cilium.yaml` (hth-ansible-wks, UI auf den
  Workern). Ingress und Zertifikat legt `make hubble` an, als Teil von `make cluster`.
  Auf einem laufenden Cluster: `make kubeone` (Helm-Upgrade von Cilium), dann `make hubble`.

```bash
cilium hubble port-forward &
hubble observe --namespace petclinic --follow
```

## Dateien in diesem Verzeichnis

| Datei | Inhalt |
| ----- | ------ |
| [values_native.yaml](values_native.yaml) | K3s/kubeadm: Native Routing, `cluster-pool` `172.20.0.0/16`, WireGuard, Hubble |
| [values_vxlan.yaml](values_vxlan.yaml) | K3s/kubeadm: VXLAN-Overlay, `cluster-pool` `10.100.0.0/16`, Hubble |
| [hubble-ui-ingress.yaml](hubble-ui-ingress.yaml) | Ingress `hubble.htdom.lan` über Traefik |
| [server-certificate.yaml](server-certificate.yaml) | Zertifikat für `hubble.htdom.lan` (ECDSA 256, 90 Tage) |

## Prüfen

```bash
# Gesamtstatus
kubectl -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg status --verbose

# kube-proxy darf nicht existieren
kubectl -n kube-system get ds kube-proxy            # erwartet: NotFound

# IPAM
kubectl get ciliumpodippools
kubectl get ciliumnodeconfigs -n kube-system
kubectl get pods -A -o wide                         # Pod-IPs passen zum Node?

# Service-Maps (eBPF statt iptables)
kubectl -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg service list

# WireGuard
kubectl -n kube-system exec ds/cilium -c cilium-agent -- cilium-dbg encrypt status

# Auf einem Node (per SSH)
ip route | grep 172.20
sudo wg show
```

## Bekannte Punkte

- Bei der Variante kubeadm musste die `INTERNAL-IP` der `CiliumNode`-Resourcen teils von Hand auf die
  Host-Only-IP korrigiert werden ([README_k8s_kubeadm.md](../../README_k8s_kubeadm.md)), weil Cilium
  die NAT-Adresse `10.0.2.15` erkannt hatte. Nach einem Neuaufbau daher
  `kubectl get ciliumnodes -o wide` prüfen.
- `cilium` und `cilium-node-ipam` gehören im KubeOne-Cluster KubeOne: Änderungen in
  `kubeone.yaml` bzw. `inventory/kubeone/helm/` vornehmen und `make bootstrap` ausführen, nicht
  `helm upgrade` von Hand.
