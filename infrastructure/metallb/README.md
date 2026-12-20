# MetalLB – LoadBalancer-IPs im Heimnetz

<img src="https://img.shields.io/badge/MetalLB-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/Argo%20CD-EF7B4D?style=flat&logo=argo&labelColor=ffffff&logoColor=EF7B4D" />

---

* [MetalLB Dokumentation](https://metallb.io/)

---

[Back to home](../../README.md)

---

## Übersicht

Kubernetes kennt Services vom Typ `LoadBalancer`, liefert aber selbst keine IP-Adresse dafür.
In der Cloud übernimmt das der Cloud-Provider, im Homelab übernimmt es **MetalLB**:

1. MetalLB vergibt aus einem Adress-Pool eine IP an den Service (`EXTERNAL-IP`).
2. Im **L2-Modus** antwortet genau ein Node per ARP auf diese IP ("die IP gehört zu meiner MAC").
3. Pakete an die IP landen damit auf diesem Node; von dort leitet Cilium (eBPF, kein kube-proxy)
   sie an die Pods des Services weiter.

Fällt der antwortende Node aus, übernimmt ein anderer Node die IP (neue ARP-Ankündigung).

## Dateien

| Datei | Inhalt |
| ----- | ------ |
| [ipaddresspool.yaml](ipaddresspool.yaml) | `IPAddressPool` `lan-pool`: `192.168.178.230-192.168.178.239`, `autoAssign: true` |
| [l2advertisement.yaml](l2advertisement.yaml) | `L2Advertisement` `default-l2`: kündigt `lan-pool` per ARP an |
| [kustomization.yaml](kustomization.yaml) | fasst beide Dateien zusammen |

Der Pool liegt im Bridged-LAN der Flatcar-Nodes (`192.168.178.0/24`, Interface `enp0s8`).
Der Bereich `.230-.239` darf **nicht** vom DHCP-Server des Routers vergeben werden.

## Installation über Argo CD

MetalLB wird vollständig über die App of Apps installiert
([infrastructure/argocd-apps](../argocd-apps/)):

| Application | Sync-Wave | Quelle |
| ----------- | --------- | ------ |
| [metallb](../argocd-apps/metallb.yaml) | 0 | Helm-Chart `metallb` `0.16.2` aus `https://metallb.github.io/metallb`, Namespace `metallb-system` |
| [metallb-config](../argocd-apps/metallb-config.yaml) | 1 | dieses Verzeichnis |

Wichtige Details der Applications:

- Der Namespace `metallb-system` erhält die Pod-Security-Labels `privileged`, weil der
  MetalLB-Speaker mit Host-Netzwerk und `NET_RAW` läuft.
- `ServerSideApply=true` und `ignoreDifferences` auf den `caBundle` der CRDs verhindern einen
  dauerhaften "OutOfSync"-Zustand.
- `metallb-config` nutzt `SkipDryRunOnMissingResource=true` und Retries, weil die CRDs
  (`IPAddressPool`, `L2Advertisement`) erst mit Wave 0 entstehen.

## Wer nutzt den Pool?

| Service | IP | Festgelegt in |
| ------- | -- | ------------- |
| `traefik/traefik` | `192.168.178.230` | Annotation `metallb.io/loadBalancerIPs` in [../traefik/values.yaml](../traefik/values.yaml) |

Weitere `LoadBalancer`-Services bekommen automatisch die nächste freie IP aus dem Pool.
Eine feste IP wird per Annotation angefordert:

```yaml
metadata:
  annotations:
    metallb.io/loadBalancerIPs: 192.168.178.231
```

## Zusammenspiel mit Cilium

Cilium könnte LoadBalancer-IPs selbst vergeben (LB-IPAM, L2 Announcements). Im KubeOne-Cluster ist
das bewusst **abgeschaltet** (`enableLBIPAM: false`, `l2announcements.enabled: false` in den
Cilium-Values), damit nur MetalLB IPs vergibt und ankündigt. Siehe [Cilium README](../cilium/README.md).

Damit ARP-Antworten für fremde IPs funktionieren, laufen die VirtualBox-Adapter mit
`--nicpromisc2 allow-all` (Vagrantfile in hth-ansible-wks).

## Prüfen

```bash
kubectl get pods -n metallb-system
kubectl get ipaddresspools,l2advertisements -n metallb-system
kubectl get svc -A --field-selector spec.type=LoadBalancer

# Welcher Node kündigt die IP an?
kubectl get servicel2statuses -n metallb-system 2>/dev/null || \
  kubectl logs -n metallb-system -l app.kubernetes.io/component=speaker --tail=50 | grep -i announc

# Vom Laptop aus: welche MAC steht hinter der IP? (muss die enp0s8-MAC des ankündigenden Nodes sein)
ip neigh | grep 192.168.178.230

# Erreichbarkeit per TCP testen, nicht per ping
curl -sk -o /dev/null -w '%{http_code}\n' --resolve petclinic.htdom.lan:443:192.168.178.230 https://petclinic.htdom.lan/
```

> **Ping auf `192.168.178.230` antwortet nicht, und das ist normal.** Die IP liegt auf keinem
> Interface eines Nodes. MetalLB beantwortet nur die ARP-Anfrage, und Cilium leitet per eBPF nur die
> Service-Ports (TCP 80/443) an Traefik weiter. Ein ICMP-Echo landet zwar auf dem ankündigenden Node,
> der findet aber keinen Empfänger und meldet `Destination Host Unreachable`, z. B.
> `From 192.168.178.214`. Die Absender-IP verrät dabei, welcher Node die IP gerade ankündigt.

## Hinweise

- Bleibt die `EXTERNAL-IP` auf `<pending>`, fehlt meist die `IPAddressPool`-Resource
  (Application `metallb-config` nicht synchron) oder die angeforderte IP liegt außerhalb des Pools.
- Für Dash0 ist das Prometheus-Scraping im Namespace `metallb-system` abgeschaltet
  (siehe [Dash0 README](../dash0/README.md#erkenntnisse-aus-der-einrichtung)).
- `make platform` in hth-ansible-wks installiert MetalLB zusätzlich per Helm. Wenn Argo CD MetalLB
  verwaltet, das nicht parallel ausführen.
