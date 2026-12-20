# Kubernetes Homelab

<p>
  <img src="images/k8s_homelab.jpg" width="50%" height="50%" />
</p>

<img src="https://img.shields.io/badge/VirtualBox-2F61B4?style=flat&logo=virtualbox&labelColor=ffffff&logoColor=2F61B4" /> <img src="https://img.shields.io/badge/Fedora%20CoreOS-51A2DA?style=flat&logo=fedora&labelColor=ffffff&logoColor=5277C3" /> <img src="https://img.shields.io/badge/Flatcar%20Container%20Linux-51A2DA?style=flat&logo=linux&labelColor=ffffff&logoColor=5277C3" /> <img src="https://img.shields.io/badge/Kubernetes-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/Cilium-F8C517?style=flat&logo=cilium&labelColor=ffffff&logoColor=F8C517" /> <img src="https://img.shields.io/badge/Argo%20CD-EF7B4D?style=flat&logo=argo&labelColor=ffffff&logoColor=EF7B4D" /> <img src="https://img.shields.io/badge/TrueNAS-0095D5?style=flat&logo=truenas&labelColor=ffffff&logoColor=0095D5" /> <img src="https://img.shields.io/badge/Ansible-EE0000?style=flat&logo=ansible&labelColor=ffffff&logoColor=EE0000" /> <img src="https://img.shields.io/badge/Packer-02A8EF?style=flat&logo=packer&labelColor=ffffff&logoColor=02A8EF" /> <img src="https://img.shields.io/badge/Vagrant-1868F2?style=flat&logo=vagrant&labelColor=ffffff&logoColor=1868F2" />

---

Dieses Repository ist der **zentrale Einstieg** in das Kubernetes Homelab. Von hier aus sind alle
Installationsvarianten, die Plattformkomponenten und alle Anwendungen verlinkt.

### Inhaltsverzeichnis

- [Repositories](#repositories)
- [Installationsvarianten](#installationsvarianten)
- [Aktueller Stand (KubeOne-Cluster)](#aktueller-stand-kubeone-cluster)
- [Ablauf: vom Image bis zur App](#ablauf-vom-image-bis-zur-app)
- [GitOps mit Argo CD (App of Apps)](#gitops-mit-argo-cd-app-of-apps)
- [Plattformkomponenten](#plattformkomponenten)
- [Anwendungen](#anwendungen)
- [Werkzeuge und Nachschlagewerke](#werkzeuge-und-nachschlagewerke)
- [Repository-Struktur](#repository-struktur)

---

## Repositories

Das Homelab ist auf zwei Repositories verteilt:

| Repository | Inhalt |
| ---------- | ------ |
| **hth-kubernetes** (dieses Repo) | Cluster-Dokumentation, Bootstrap-Skripte, Plattformkomponenten, Argo CD, Anwendungsmanifeste |
| [hth-ansible-wks](https://github.com/hth73/hth-ansible-wks) | Images mit Packer, VMs mit Vagrant, Provisionierung mit Ansible, KubeOne-Manifest (`inventory/kubeone`), Submodule `kubeone` und `kubespray/upstream` |

Ergänzend: [hth-coreos](https://github.com/hth73/hth-coreos) (Fedora CoreOS).

> Links innerhalb eines Repositories sind relativ. Links in das jeweils andere Repository zeigen auf GitHub.

## Installationsvarianten

| Variante | Betriebssystem | Provisionierung | Dokumentation |
| -------- | -------------- | --------------- | ------------- |
| **K3s** | Fedora CoreOS | Packer, Vagrant, `make k3s` | [README_k3s.md](README_k3s.md) |
| **kubeadm** (from scratch, manuell) | Fedora CoreOS | Packer, Vagrant, Handarbeit, `make k8s` | [README_k8s_kubeadm.md](README_k8s_kubeadm.md) |
| **Kubespray** | Fedora CoreOS | Ansible (Submodul `kubespray/upstream`) | [README_k8s_kubespray.md](README_k8s_kubespray.md) |
| **KubeOne** (aktuelle Hauptvariante) | Flatcar Container Linux | Packer, Vagrant, `make cluster` (KubeOne bis Argo CD) | [README_k8s_kubeone.md](README_k8s_kubeone.md) |

Kurzcharakteristik:

- **K3s**: kompakt und ressourcenschonend, schneller Einstieg in eine Lernumgebung.
- **kubeadm**: alle Komponenten (Container Runtime, kubelet, CNI, Control Plane) werden Schritt für Schritt selbst eingerichtet.
- **Kubespray**: reproduzierbarer Aufbau per Ansible-Playbooks.
- **KubeOne**: deklaratives Cluster-Manifest, Cilium als Helm-Release über KubeOne, ohne kube-proxy.

Images und VMs zu allen Varianten in hth-ansible-wks:

- [Fedora CoreOS: Packer Build und Vagrant](https://github.com/hth73/hth-ansible-wks/blob/main/packer/coreos/README.md)
- [Flatcar: Packer Build und Vagrant](https://github.com/hth73/hth-ansible-wks/blob/main/packer/flatcar/README.md)

## Aktueller Stand (KubeOne-Cluster)

Alle Versionen vor Argo CD stehen zentral in [versions.env](versions.env) (siehe [Ablauf](#ablauf-vom-image-bis-zur-app)).

| Komponente | Version / Wert |
| ---------- | -------------- |
| Betriebssystem | Flatcar Container Linux `4757.2.6` |
| Cluster-Management | KubeOne `v1.15.2` |
| Kubernetes | `v1.37.4` |
| CNI | Cilium `1.20.6` (Native Routing, WireGuard, kein kube-proxy), Hubble UI unter `https://hubble.htdom.lan` |
| GitOps | Argo CD `v3.6.7` (Kustomize + Patches) |
| LoadBalancer | MetalLB `0.16.2`, L2-Modus, Pool `lan-pool` `192.168.178.230-192.168.178.239` |
| Ingress | Traefik als `LoadBalancer` auf `192.168.178.230` |
| Zertifikate | cert-manager `v1.22.0` (Root-CA + Sub-CA als ClusterIssuer), `make platform` |
| Secrets | OpenBao `2.7.4` (Chart `0.30.9`, pro Cluster) + External Secrets Operator `3.0.0`, Quelle der Werte: gopass |

Details zu Nodes, Netzen und Cilium-IPAM: [README_k8s_kubeone.md](README_k8s_kubeone.md#1-architektur-und-versionsstand).

## Ablauf: vom Image bis zur App

```text
hth-ansible-wks (von Hand)
  1. Packer           Flatcar-Image bauen                    packer/flatcar
  2. Vagrant          3 VMs erzeugen                         vagrant/flatcar

hth-kubernetes: make cluster (ein Aufruf, Versionen aus versions.env)
  3. versions         versions.env -> kubeone.yaml, Kustomizations
  4. check-tools      kubeone- und bao-CLI passen zu versions.env
  5. kubeone          KubeOne: Kubernetes, Cilium, Hubble    (Makefile hth-ansible-wks)
  6. kubeconfig       KubeOne-Kubeconfig -> ~/.kube/config
  7. platform         cert-manager + Root-/Sub-CA, Traefik   (Makefile hth-ansible-wks)
  8. export-ca-certs  CA-Zertifikate exportieren und lokal vertrauen
  9. local-path       Default-StorageClass
 10. hubble           Ingress + Zertifikat hubble.htdom.lan
 11. deploy-argocd    Argo CD + root-app, ab hier übernimmt Argo CD:
                      MetalLB, MetalLB-Config, OpenBao (hält an, bis entsperrt)
 12. openbao          OpenBao init, unseal, configure, Werte aus gopass
                      -> Argo CD macht weiter: External Secrets, Headlamp, Apps
```

Jeder Schritt lässt sich auch einzeln aufrufen (`make help`). Siehe [Makefile](Makefile) und [scripts/](scripts/).

**Versionen pflegen:** [versions.env](versions.env) ist die eine Datei für alles vor Argo CD
(KubeOne, Kubernetes, Cilium, cert-manager, Traefik, local-path, Argo CD, OpenBao-CLI). Dateien, die
keine Variablen lesen können (`kubeone.yaml`, die Kustomizations von Argo CD und local-path), schreibt
`make versions` passend um; danach in beiden Repos `git diff` prüfen und committen. Versionen der
Argo-CD-Applications stehen als `targetRevision` in `infrastructure/argocd-apps/`, weil Argo CD nur Git liest.

## GitOps mit Argo CD (App of Apps)

Argo CD wird per Kustomize aus [infrastructure/argocd](infrastructure/argocd/) installiert
(offizielles `install.yaml` plus [argocd-patch.yaml](infrastructure/argocd/argocd-patch.yaml)).
Die [root-app.yaml](infrastructure/argocd/root-app.yaml) zeigt auf
[infrastructure/argocd-apps](infrastructure/argocd-apps/). Jede Datei dort ist eine Application:

| Application | Sync-Wave | Quelle |
| ----------- | --------- | ------ |
| [metallb](infrastructure/argocd-apps/metallb.yaml) | 0 | Helm-Chart `metallb` `0.16.2` |
| [metallb-config](infrastructure/argocd-apps/metallb-config.yaml) | 10 | [infrastructure/metallb](infrastructure/metallb/) (IPAddressPool `lan-pool`, L2Advertisement) |
| [openbao](infrastructure/argocd-apps/openbao.yaml) | 20 | Helm-Chart `openbao` `0.30.9`, Values aus [infrastructure/openbao](infrastructure/openbao/) |
| [external-secrets](infrastructure/argocd-apps/external-secrets.yaml) | 30 | Helm-Chart `external-secrets` `3.0.0` |
| [external-secrets-config](infrastructure/argocd-apps/external-secrets-config.yaml) | 40 | [infrastructure/external-secrets/config](infrastructure/external-secrets/config/) (ClusterSecretStore `openbao`) |
| [headlamp](infrastructure/argocd-apps/headlamp.yaml) | 50 | [infrastructure/headlamp](infrastructure/headlamp/) |
| [podinfo](infrastructure/argocd-apps/podinfo.yaml) | 60 | [apps/podinfo](apps/podinfo/) |
| [petclinic](infrastructure/argocd-apps/petclinic.yaml) | 60 | [apps/petclinic](apps/petclinic/) |
| [yelb](infrastructure/argocd-apps/yelb.yaml) | 55 / 60 | [apps/yelb](apps/yelb/), eigenes AppProject `yelb` (Wave 55) |
| [todo](infrastructure/argocd-apps/todo.yaml.disabled) | 55 / 60 | [apps/todo](apps/todo/), eigenes AppProject `todo`; zurzeit abgeschaltet (`.disabled`) |

Argo CD arbeitet die Waves nacheinander ab und wartet, bis alle Applications einer Wave healthy
sind. Dafür sorgt der eigene Health-Check für `Application` in
[argocd-patch.yaml](infrastructure/argocd/argocd-patch.yaml). Eine Datei mit anderer Endung als
`.yaml`/`.yml`/`.json` (z. B. `.disabled`) ignoriert die root-app; so lässt sich eine App abschalten.

Eine neue Anwendung kommt in den Cluster, indem eine weitere Application-Datei unter
`infrastructure/argocd-apps/` committet wird. Details: [Argo CD README](infrastructure/argocd/README.md).

> Die Pfade `infrastructure/argocd-apps`, `apps/*` und `infrastructure/*` sind in den Applications,
> im Makefile und in `scripts/*/bootstrap.sh` fest hinterlegt. Ordner daher nicht ohne Anpassung dort verschieben.

## Plattformkomponenten

| Komponente | Verzeichnis | Installiert über | Doku |
| ---------- | ----------- | ---------------- | ---- |
| Argo CD | [infrastructure/argocd](infrastructure/argocd/) | `make deploy-argocd` | [README](infrastructure/argocd/README.md) |
| cert-manager | [infrastructure/cert-manager](infrastructure/cert-manager/) | KubeOne: `make platform`; K3s/kubeadm: `scripts/*/bootstrap.sh` | [README](infrastructure/cert-manager/README.md) |
| Traefik | [infrastructure/traefik](infrastructure/traefik/) | KubeOne: `make platform`; K3s/kubeadm: `scripts/*/bootstrap.sh` | [README](infrastructure/traefik/README.md) |
| MetalLB | [infrastructure/metallb](infrastructure/metallb/) | Argo CD | [README](infrastructure/metallb/README.md) |
| OpenBao | [infrastructure/openbao](infrastructure/openbao/) | Argo CD + `make openbao` (init, unseal, Konfiguration) | [README](infrastructure/openbao/README.md) |
| External Secrets Operator | [infrastructure/external-secrets](infrastructure/external-secrets/) | Argo CD | [README](infrastructure/external-secrets/README.md) |
| Cilium (Hubble-Ingress) | [infrastructure/cilium](infrastructure/cilium/) | KubeOne, Ingress mit `make hubble` | [README](infrastructure/cilium/README.md) |
| Headlamp | [infrastructure/headlamp](infrastructure/headlamp/) | Argo CD | [README](infrastructure/headlamp/README.md) |
| local-path-storage | [infrastructure/local-path-storage](infrastructure/local-path-storage/) | `make deploy-local-path-storage` | [README](infrastructure/local-path-storage/README.md) |
| TrueNAS iSCSI Storage | [infrastructure/iscsi-storage](infrastructure/iscsi-storage/) | manuell | [README](infrastructure/iscsi-storage/README.md) |
| etcd | [infrastructure/etcd](infrastructure/etcd/) | manuell | [README](infrastructure/etcd/README.md) |
| CoreDNS | [infrastructure/coredns](infrastructure/coredns/) | K3s-Bootstrap; sonst kubeadm/KubeOne | [README](infrastructure/coredns/README.md) |
| metrics-server | [infrastructure/metrics-server](infrastructure/metrics-server/) | manuell (kubeadm); K3s/KubeOne bringen ihn mit | [README](infrastructure/metrics-server/README.md) |
| Dash0 Monitoring | [infrastructure/dash0](infrastructure/dash0/) | Helm (manuell) + [scripts/enable_dash0_monitoring.sh](scripts/enable_dash0_monitoring.sh) | [README](infrastructure/dash0/README.md) |

Wie Traefik, MetalLB, cert-manager und Cilium bei einem Request zusammenspielen, beschreiben
[Traefik](infrastructure/traefik/README.md#schaubild-ein-request-von-außen-bis-zum-pod) und
[Cilium](infrastructure/cilium/README.md#schaubild-wie-alles-zusammenspielt).

## Anwendungen

| Anwendung | Verzeichnis | Deployment | Doku |
| --------- | ----------- | ---------- | ---- |
| Podinfo | [apps/podinfo](apps/podinfo/) | Argo CD (App of Apps) | [README](apps/podinfo/README.md) |
| Petclinic | [apps/petclinic](apps/petclinic/) | Argo CD (App of Apps) | [README](apps/petclinic/README.md) |
| Todo List | [apps/todo](apps/todo/) | Argo CD (App of Apps) | [README](apps/todo/README.md) |
| yelb | [apps/yelb](apps/yelb/) | Argo CD (App of Apps) | [README](apps/yelb/README.md) |
| Forgejo Git Server | [apps/forgejo](apps/forgejo/) | manuell | [README](apps/forgejo/srv/README.md) |
| Node Log Collector (DaemonSet) | [apps/node-log-collector](apps/node-log-collector/) | manuell | [README](apps/node-log-collector/README.md) |
| Vorlagen | [apps/templates](apps/templates/) | – | – |

## Werkzeuge und Nachschlagewerke

- [Kustomize – Kubernetes-Manifeste verwalten](infrastructure/kustomize/README.md)
- [Popeye – Kubernetes Live Cluster Linter](infrastructure/popeye/README.md)
- [Kubernetes YAML Cookbook](k8s-yaml-cookbook/README.md)

## Repository-Struktur

```text
hth-kubernetes/
├── README.md                     # dieser Einstieg
├── README_k3s.md                 # Variante K3s
├── README_k8s_kubeadm.md         # Variante kubeadm
├── README_k8s_kubespray.md       # Variante Kubespray
├── README_k8s_kubeone.md         # Variante KubeOne
├── versions.env                  # zentrale Versionen für den Aufbau (make versions)
├── Makefile                      # make cluster: KubeOne bis Argo CD; Einzelschritte, openbao
├── scripts/                      # bootstrap.sh je Variante, kubecfg.sh, export-ca-certs.sh, openbao.sh, sync-versions.sh
├── infrastructure/
│   ├── argocd/                   # Argo CD (Kustomize + Patches, root-app)
│   ├── argocd-apps/              # App of Apps: eine Application je Datei
│   └── ...                       # Plattformkomponenten
├── apps/                         # Anwendungsmanifeste
├── k8s-yaml-cookbook/            # YAML-Beispiele
└── images/                       # Bilder für die Doku
```

## Ziel des Projekts

Praktische Erfahrung mit Linux, Kubernetes, Container-Orchestrierung, Netzwerk, Storage und
Infrastructure Automation sammeln. Die vier Varianten zeigen den Weg vom schnellen Einstieg mit K3s
über den manuellen Aufbau mit kubeadm bis zum automatisierten Aufbau mit Kubespray und KubeOne.
