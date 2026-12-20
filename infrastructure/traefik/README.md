# Traefik – Ingress-Controller mit MetalLB und cert-manager

<img src="https://img.shields.io/badge/Traefik-24A1C1?style=flat&logo=traefikproxy&labelColor=ffffff&logoColor=24A1C1" /> <img src="https://img.shields.io/badge/MetalLB-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/Cert%20Manager-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/Cilium-F8C517?style=flat&logo=cilium&labelColor=ffffff&logoColor=F8C517" />

---

* [Traefik Dokumentation](https://doc.traefik.io/traefik/)
* [Traefik Helm-Chart](https://github.com/traefik/traefik-helm-chart)

---

[Back to home](../../README.md)

---

### Inhaltsverzeichnis

* [Übersicht](#übersicht)
* [Schaubild: ein Request von außen bis zum Pod](#schaubild-ein-request-von-außen-bis-zum-pod)
* [Die Beteiligten](#die-beteiligten)
* [Der Weg eines Requests Schritt für Schritt](#der-weg-eines-requests-schritt-für-schritt)
* [TLS: wie das Zertifikat entsteht](#tls-wie-das-zertifikat-entsteht)
* [Konfiguration (values.yaml)](#konfiguration-valuesyaml)
* [Installation](#installation)
* [Eine Anwendung veröffentlichen](#eine-anwendung-veröffentlichen)
* [Veröffentlichte Hosts](#veröffentlichte-hosts)
* [Prüfen und Fehlersuche](#prüfen-und-fehlersuche)
* [Bekannte Punkte](#bekannte-punkte)

---

## Übersicht

Traefik ist der **Ingress-Controller** des Clusters: der einzige Einstiegspunkt für HTTP(S) von außen.
Er liest alle `Ingress`-Resourcen mit `ingressClassName: traefik`, terminiert TLS und leitet Requests
anhand des Hostnamens an den passenden Service weiter.

Traefik arbeitet dabei mit drei anderen Komponenten zusammen:

| Komponente | Rolle für Traefik |
| ---------- | ----------------- |
| **MetalLB** | gibt dem Traefik-Service die feste IP `192.168.178.230` im Heimnetz und kündigt sie per ARP an |
| **Cilium** | bringt Pakete von der LoadBalancer-IP zu einem Traefik-Pod und von Traefik zu den App-Pods (eBPF, ohne kube-proxy) |
| **cert-manager** | stellt für jeden Ingress ein TLS-Zertifikat der eigenen Sub-CA `k8s-sub-ca` aus |

## Schaubild: ein Request von außen bis zum Pod

```mermaid
flowchart LR
  client["Browser im Heimnetz<br/>https://petclinic.htdom.lan"]
  dns["DNS / /etc/hosts<br/>*.htdom.lan → 192.168.178.230"]

  subgraph cluster["Kubernetes-Cluster (Flatcar, 192.168.178.0/24)"]
    subgraph lb["Service traefik/traefik (LoadBalancer)"]
      vip["192.168.178.230:443<br/>(MetalLB, ARP via Speaker)"]
    end
    subgraph w1["flatcar-worker1"]
      t1["Traefik-Pod<br/>:8443 websecure"]
    end
    subgraph w2["flatcar-worker2"]
      t2["Traefik-Pod<br/>:8443 websecure"]
    end
    svc["Service petclinic<br/>(ClusterIP)"]
    app["Pod petclinic-0"]
    secret[("Secret mit TLS-Zertifikat<br/>(von cert-manager)")]
    cm["cert-manager<br/>ClusterIssuer k8s-sub-ca"]
  end

  client -.->|"1. Name auflösen"| dns
  client -->|"2. TLS-Verbindung"| vip
  vip -->|"3. Cilium eBPF"| t1
  vip -->|"3. Cilium eBPF"| t2
  t1 -->|"5. HTTP nach Host-Regel"| svc
  t2 -->|"5. HTTP nach Host-Regel"| svc
  svc -->|"Cilium eBPF"| app
  cm -.->|"stellt aus"| secret
  secret -.->|"4. TLS-Terminierung"| t1
  secret -.-> t2
```

Durchgezogene Pfeile sind Datenverkehr, gestrichelte Pfeile sind Auflösung bzw. Konfiguration.

## Die Beteiligten

| Ebene | Objekt | Wo definiert |
| ----- | ------ | ------------ |
| Namensauflösung | `*.htdom.lan → 192.168.178.230` | lokaler DNS bzw. `/etc/hosts` auf dem Client (nicht im Repo) |
| IP im LAN | `IPAddressPool lan-pool` `.230-.239`, `L2Advertisement default-l2` | [../metallb](../metallb/README.md) |
| Service | `traefik` vom Typ `LoadBalancer`, Annotation `metallb.io/loadBalancerIPs: 192.168.178.230` | [values.yaml](values.yaml) |
| Pods | 2 Traefik-Replicas, je eine pro Worker | [values.yaml](values.yaml) |
| Routing-Regel | `Ingress` mit `host`, `tls.secretName`, `ingressClassName: traefik` | im Verzeichnis der Anwendung, z. B. [apps/petclinic/ingress.yaml](../../apps/petclinic/ingress.yaml) |
| Zertifikat | eigene `Certificate`-Resource (`server-certificate.yaml`) von der `ClusterIssuer` `k8s-sub-ca` | [../cert-manager](../cert-manager/README.md) |
| Datenpfad | Cilium mit `kubeProxyReplacement: true` | [../cilium](../cilium/README.md) |

## Der Weg eines Requests Schritt für Schritt

1. **Name auflösen.** Der Browser fragt nach `petclinic.htdom.lan` und bekommt `192.168.178.230`.
2. **ARP im LAN.** Der Client fragt "wer hat `192.168.178.230`?". Der MetalLB-Speaker auf genau einem
   Node antwortet mit der MAC dieses Nodes (Interface `enp0s8`). Das TCP-Paket an Port 443 landet auf
   diesem Node.
3. **LoadBalancer → Traefik-Pod.** Auf dem Node gibt es keinen kube-proxy. Cilium erkennt per eBPF,
   dass `192.168.178.230:443` zum Service `traefik` gehört, und leitet das Paket an einen der beiden
   Traefik-Pods auf Port `8443` (`websecure`) weiter, auch wenn er auf dem anderen Worker läuft
   (`externalTrafficPolicy: Cluster`, Standard).
4. **TLS-Terminierung.** Traefik sucht den Ingress, dessen `tls.hosts` zum SNI-Namen passt, und
   präsentiert das Zertifikat aus dem dort genannten Secret (z. B. `petclinic-pki-secret`).
   Der Client prüft es gegen die importierte Root-CA (`k8s-root-ca`).
5. **Routing.** Traefik vergleicht `Host` und Pfad mit den `rules` des Ingress und schickt den Request
   unverschlüsselt (HTTP) an den Backend-Service, z. B. `petclinic:8080`.
6. **Service → Pod.** Cilium löst die ClusterIP des Services per eBPF auf einen App-Pod auf; über
   Nodes hinweg geht das Paket per Native Routing, verschlüsselt mit WireGuard.
7. **Antwort.** Die Antwort nimmt denselben Weg zurück; der Client sieht nur `192.168.178.230`.

Port 80 (`web`) funktioniert genauso, nur ohne TLS.

Über `providers.kubernetesIngress.publishedService.enabled: true` schreibt Traefik die
LoadBalancer-IP in den Status jedes Ingress. Deshalb zeigt `kubectl get ingress -A` in der Spalte
`ADDRESS` die `192.168.178.230`.

## TLS: wie das Zertifikat entsteht

```mermaid
sequenceDiagram
  participant Git as Git / Argo CD
  participant K8s as Kubernetes-API
  participant CM as cert-manager
  participant T as Traefik
  Git->>K8s: Certificate (server-certificate.yaml) + Ingress
  CM->>K8s: sieht Certificate mit issuerRef k8s-sub-ca
  CM->>CM: signiert mit Sub-CA (k8s-sub-ca-secret)
  CM->>K8s: schreibt Secret (tls.crt, tls.key)
  T->>K8s: liest Ingress + Secret
  T-->>T: nutzt Zertifikat für den Host (SNI)
  Note over CM,T: Erneuerung automatisch vor Ablauf, Traefik lädt das neue Secret ohne Neustart
```

Die Kette ist **Root-CA `k8s-root-ca` → Sub-CA `k8s-sub-ca` → Server-Zertifikat**. Beide CAs liegen als
`ClusterIssuer` im Cluster ([cert-manager](../cert-manager/README.md)). Damit der Browser den
Zertifikaten vertraut, muss die Root-CA auf dem Client importiert sein; `make export-ca-certs`
exportiert sie (`k8s-root-ca.crt`, `k8s-sub-ca.crt`).

Jede App bringt ihre `Certificate`-Resource selbst mit (`server-certificate.yaml`, bei todo über
`apps/templates/certificate`). Darin stehen Laufzeit (90 Tage), Schlüsseltyp (ECDSA 256) und Subject.
Der Ingress verweist nur über `tls.secretName` auf das Secret.

> Alternativ kann cert-manager das Zertifikat direkt aus dem Ingress erzeugen (ingress-shim). Die
> Annotation dafür heißt `cert-manager.io/cluster-issuer` (mit Bindestrich). Die früher im Repo
> verwendete Schreibweise `cert-manager.io/clusterissuer` wird von cert-manager ignoriert und wurde
> deshalb aus den Ingress-Resourcen entfernt.

## Konfiguration (values.yaml)

| Einstellung | Wert | Bedeutung |
| ----------- | ---- | --------- |
| `nodeSelector` | `node-role.kubernetes.io/worker: "true"` | Traefik läuft nur auf Workern |
| `deployment.replicas` | `2` | eine Instanz pro Worker |
| `affinity.podAntiAffinity` (required, `kubernetes.io/hostname`) | – | nie zwei Traefik-Pods auf demselben Node |
| `updateStrategy` | `maxSurge: 0`, `maxUnavailable: 1` | Update Pod für Pod; nötig, weil ein dritter Pod wegen Anti-Affinity und hostPort keinen Platz hätte |
| `ports.web` | `8000`, `hostPort: 80`, `nodePort: 30080` | HTTP |
| `ports.websecure` | `8443`, `hostPort: 443`, `nodePort: 30443` | HTTPS |
| `service.spec.type` | `LoadBalancer` | IP von MetalLB |
| `service.annotations` | `metallb.io/loadBalancerIPs: 192.168.178.230` | feste IP aus `lan-pool` |
| `providers.kubernetesIngress.publishedService.enabled` | `true` | LoadBalancer-IP im Ingress-Status |

Traefik ist damit auf drei Wegen erreichbar:

| Weg | Adresse | Wann sinnvoll |
| --- | ------- | ------------- |
| LoadBalancer (Standard) | `192.168.178.230:80/443` | normaler Betrieb, eine IP für alle Hosts |
| hostPort | `<Worker-IP>:80/443` | Fallback ohne MetalLB (so lief es früher, siehe `/etc/hosts` in [README_k3s.md](../../README_k3s.md)) |
| NodePort | `<Node-IP>:30080/30443` | Test und Fehlersuche |

## Installation

Traefik wird vor Argo CD per Helm installiert (nicht über Argo CD):

| Variante | Aufruf | Values |
| -------- | ------ | ------ |
| KubeOne | `make platform` (Teil von `make cluster`, läuft im Makefile von hth-ansible-wks), Chart-Version aus [versions.env](../../versions.env) | `inventory/kubeone/helm/values/traefik.yaml` (hth-ansible-wks) |
| K3s | [scripts/k3s/bootstrap.sh](../../scripts/k3s/bootstrap.sh) | [values.yaml](values.yaml) |
| kubeadm | [scripts/k8s/bootstrap.sh](../../scripts/k8s/bootstrap.sh) (`make k8s`) | [values.yaml](values.yaml) |

Beide Values-Dateien sind inhaltlich gleich (LoadBalancer mit fester IP, hostPort, NodePort).
Bei Änderungen beide anpassen.

```bash
helm upgrade --install traefik traefik/traefik \
  --namespace traefik --create-namespace \
  --values infrastructure/traefik/values.yaml
kubectl rollout status deployment/traefik -n traefik
```

Reihenfolge im Zusammenspiel:

```text
make cluster
  ├─ make platform: cert-manager + Root-CA/Sub-CA   (Zertifikate können ausgestellt werden)
  ├─ make platform: Traefik (type LoadBalancer)     EXTERNAL-IP zunächst <pending>
  └─ Argo CD + root-app
        ├─ Wave 0   metallb                  (Controller + Speaker)
        ├─ Wave 10  metallb-config           lan-pool → Traefik bekommt 192.168.178.230
        ├─ Wave 20  openbao                  bao.htdom.lan, wartet auf make openbao
        └─ Wave 50+ headlamp, Apps           (Ingress + Zertifikate)
```

Bis MetalLB läuft, bleibt die `EXTERNAL-IP` auf `<pending>`. Das ist erwartet und löst sich, sobald
`metallb-config` synchronisiert ist. In der Zwischenzeit sind die Dienste über hostPort erreichbar.

## Eine Anwendung veröffentlichen

Minimaler Ingress (Muster wie [apps/podinfo/ingress.yaml](../../apps/podinfo/ingress.yaml)):

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: myapp
  namespace: myapp
spec:
  ingressClassName: traefik
  tls:
    - hosts:
        - myapp.htdom.lan
      secretName: myapp-pki-secret
  rules:
    - host: myapp.htdom.lan
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: myapp
                port:
                  number: 80
```

Dazu die passende `Certificate`-Resource (Muster wie
[apps/podinfo/server-certificate.yaml](../../apps/podinfo/server-certificate.yaml)) mit
`secretName: myapp-pki-secret` und `issuerRef.name: k8s-sub-ca`.

Danach `myapp.htdom.lan` im DNS bzw. in `/etc/hosts` auf `192.168.178.230` zeigen lassen.

## Veröffentlichte Hosts

| Host | Ingress | ClusterIssuer |
| ---- | ------- | ------------- |
| `argo.htdom.lan` | [infrastructure/argocd/ingress.yaml](../argocd/ingress.yaml) | `k8s-sub-ca` |
| `headlamp.htdom.lan` | [infrastructure/headlamp/ingress.yaml](../headlamp/ingress.yaml) | `k8s-sub-ca` |
| `hubble.htdom.lan` | [infrastructure/cilium/hubble-ui-ingress.yaml](../cilium/hubble-ui-ingress.yaml) | `k8s-sub-ca` |
| `podinfo.htdom.lan` | [apps/podinfo/ingress.yaml](../../apps/podinfo/ingress.yaml) | `k8s-sub-ca` |
| `petclinic.htdom.lan` | [apps/petclinic/ingress.yaml](../../apps/petclinic/ingress.yaml) | `k8s-sub-ca` |
| `todo.htdom.lan` | [apps/todo/ui/ingress.yaml](../../apps/todo/ui/ingress.yaml) | `k8s-sub-ca` |
| `yelb.htdom.lan` | [apps/yelb/ui/ingress.yaml](../../apps/yelb/ui/ingress.yaml) | `k8s-sub-ca` |
| `git.htdom.lan` | Forgejo Helm-Values [apps/forgejo/srv/values.yaml](../../apps/forgejo/srv/values.yaml) | – |

Beispiel `/etc/hosts` auf dem Client:

```text
192.168.178.230 argo.htdom.lan headlamp.htdom.lan hubble.htdom.lan podinfo.htdom.lan petclinic.htdom.lan
```

## Prüfen und Fehlersuche

```bash
# Pods: je einer pro Worker
kubectl get pods -n traefik -o wide

# Service: EXTERNAL-IP muss 192.168.178.230 sein
kubectl get svc -n traefik traefik

# Ingress-Resourcen mit Adresse
kubectl get ingress -A

# Zertifikate: READY True
kubectl get certificate -A

# Von außen: richtige IP, richtiges Zertifikat?
curl -vk https://petclinic.htdom.lan/ 2>&1 | grep -E 'Connected to|subject:|issuer:'
openssl s_client -connect 192.168.178.230:443 -servername petclinic.htdom.lan </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates

# Traefik-Logs
kubectl logs -n traefik -l app.kubernetes.io/name=traefik --tail=100
```

| Symptom | Ursache |
| ------- | ------- |
| `EXTERNAL-IP <pending>` | MetalLB bzw. `lan-pool` noch nicht da, siehe [MetalLB](../metallb/README.md) |
| `404 page not found` von Traefik | kein Ingress passt zum Host, oder `ingressClassName` fehlt |
| Browser zeigt "TRAEFIK DEFAULT CERT" | Secret aus `tls.secretName` existiert (noch) nicht, `kubectl describe certificate -n <ns>` |
| Zertifikatswarnung trotz Sub-CA | Root-CA `k8s-root-ca` nicht im Browser/System importiert |
| Timeout auf `.230` | ARP: `ip neigh` auf dem Client prüfen, Promiscuous Mode der VirtualBox-NIC |

## Bekannte Punkte

- Traefik antwortet auch auf Port 80 ohne Umleitung auf HTTPS. Eine globale Umleitung ginge über
  `ports.web.redirections` in [values.yaml](values.yaml).
- Für Argo CD ist `server.insecure: "true"` gesetzt, weil TLS an Traefik endet
  ([Argo CD](../argocd/README.md)).
- Die Values für KubeOne (`inventory/kubeone/helm/values/traefik.yaml` in hth-ansible-wks) und die
  [values.yaml](values.yaml) hier sind gleich und müssen bei Änderungen gemeinsam gepflegt werden.
