# Argo CD – GitOps im Kubernetes-Homelab

<p>
  <img src="../../images/argocd.jpg" width="50%" height="50%" />
</p>

---

* [ArgoCD Dokumentation](https://argo-cd.readthedocs.io/en/stable/getting_started)

---

[Back to home](../../README.md)

---



## Übersicht

Argo CD übernimmt die kontinuierliche Überwachung und Synchronisierung von Kubernetes-Ressourcen anhand der Manifeste im Git-Repository.

**Repository:** [hth-kubernetes](https://github.com/hth73/hth-kubernetes)

**Git-Repository-URL:** `https://github.com/hth73/hth-kubernetes.git`

## Installation

Argo CD `v3.6.7` wird per Kustomize installiert (Standardinstallation, keine HA):

| Datei | Zweck |
| ----- | ----- |
| [kustomization.yaml](kustomization.yaml) | offizielles `install.yaml` (v3.6.7), Zertifikat, Ingress, root-app |
| [argocd-patch.yaml](argocd-patch.yaml) | Patches für `argocd-cm` (`kustomize.buildOptions`) und `argocd-cmd-params-cm` (`server.insecure: "true"`) |
| [server-certificate.yaml](server-certificate.yaml) | TLS-Zertifikat über cert-manager |
| [ingress.yaml](ingress.yaml) | Zugriff über Traefik |
| [root-app.yaml](root-app.yaml) | App of Apps, zeigt auf [infrastructure/argocd-apps](../argocd-apps/) |

Installation über das Makefile im Repository-Root:

```bash
make deploy-argocd
```

Das Target legt den Namespace `argocd` an, wendet `kubectl apply -k ./infrastructure/argocd` an
und startet `argocd-server` nach dem Patch neu.

Status prüfen:

```bash
kubectl get pods -n argocd
kubectl get services -n argocd
kubectl get applications -n argocd
```

## App of Apps

Die Application `root` synchronisiert alle Application-Manifeste aus
[infrastructure/argocd-apps](../argocd-apps/) (automatischer Sync mit `prune` und `selfHeal`):

| Application | Sync-Wave | Ziel-Namespace |
| ----------- | --------- | -------------- |
| `metallb` (Helm-Chart `0.16.2`) | 0 | `metallb-system` |
| `metallb-config` (Pool `lan-pool` `192.168.178.230-239`, L2) | 10 | `metallb-system` |
| `openbao` (Helm-Chart `0.30.9`) | 20 | `openbao` |
| `external-secrets` (Helm-Chart `3.0.0`) | 30 | `external-secrets` |
| `external-secrets-config` (ClusterSecretStore `openbao`) | 40 | `external-secrets` |
| `headlamp` | 50 | `headlamp` |
| `podinfo` | 60 | `podinfo` |
| `petclinic` | 60 | `petclinic` |
| `yelb` (AppProject `yelb`, Wave 55) | 60 | `yelb` |
| `todo` (AppProject `todo`, Wave 55), zurzeit `.disabled` | 60 | `todo` |

Argo CD wartet an jeder Wave, bis alle Applications healthy sind. Dafür sorgt der Health-Check für
`argoproj.io/Application` in [argocd-patch.yaml](argocd-patch.yaml). An Wave 20 bleibt die root-app
stehen, bis OpenBao entsperrt ist (`make openbao`, siehe [OpenBao](../openbao/README.md)).

Neue Anwendung: Application-Datei unter `infrastructure/argocd-apps/` anlegen, committen, pushen.

## Zugriff über HTTPS

Argo CD ist über folgende interne Adresse erreichbar:

`https://argo.htdom.lan`

Der Zugriff erfolgt über Traefik. Das TLS-Zertifikat wird von cert-manager über den vorhandenen `ClusterIssuer` `htdom-sub-ca` ausgestellt.

Für die TLS-Terminierung am Ingress läuft Argo CD intern im HTTP-Modus. Das setzt der Patch
[argocd-patch.yaml](argocd-patch.yaml) (`server.insecure: "true"` in `argocd-cmd-params-cm`).

**Hinweis:** TLS wird am Ingress terminiert. Die Einstellung `server.insecure: "true"` betrifft die interne Verbindung zum Argo-CD-Server und ersetzt nicht das TLS-Zertifikat am Ingress.

## Zugangsdaten

Das initiale Admin-Passwort wurde aus dem Kubernetes-Secret ausgelesen und in `gopass` gespeichert.

```bash
kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}' | base64 --decode
```

Das Passwort wurde anschließend geändert. Das Secret `argocd-initial-admin-secret` wurde nach der Änderung gelöscht.

```bash
## Nach Passwort änderung in ArgoCD, das initial Password in K8s löschen
kubectl delete secret argocd-initial-admin-secret -n argocd
kubectl get secret argocd-initial-admin-secret -n argocd
```

## AppProjects

Für die Anwendungen wurden separate Argo-CD-Projekte angelegt:

| Projekt | Zweck |
|---|---|
| `default` | Standardprojekt von Argo CD |
| `todo` | Todo-Anwendung |
| `yelb` | Yelb-Anwendung |

Die Projekte `todo` und `yelb` beschränken die erlaubten Git-Repositories auf das eigene Repository und die Deployment-Ziele auf den jeweils vorgesehenen Namespace.

Beispiel der Konfiguration für das Projekt `todo`:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: todo
  namespace: argocd

spec:
  description: Todo List Demo Application
  sourceRepos:
    - https://github.com/hth73/hth-kubernetes.git
  destinations:
    - name: in-cluster
      namespace: todo
      server: https://kubernetes.default.svc
  clusterResourceWhitelist:
    - group: '*'
      kind: '*'
```

**Sicherheitshinweis:** Die `clusterResourceWhitelist` erlaubt aktuell alle clusterweiten Ressourcentypen. Eine Einschränkung auf die tatsächlich benötigten Ressourcen ist als mögliche spätere Verbesserung vorgesehen.

## Applications

Die Applications verwenden das Repository `hth-kubernetes` als Quelle.

Beispiel für die Todo-Application:

```yaml
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: todo
  namespace: argocd

spec:
  project: todo
  source:
    repoURL: https://github.com/hth73/hth-kubernetes.git
    targetRevision: main
    path: apps/todo
  destination:
    server: https://kubernetes.default.svc
    namespace: todo
```

Die AppProjects und Applications für `todo` und `yelb` liegen in [infrastructure/argocd-apps](../argocd-apps/) und werden von der root-app verwaltet. Die AppProjects erlauben nur Deployments in den jeweils eigenen Namespace.

## GitOps-Workflow

Der aktuelle Workflow sieht folgendermaßen aus:

1. Änderungen an den Kubernetes-Manifesten lokal vornehmen.
2. Änderungen prüfen und in Git committen.
3. Änderungen nach GitHub pushen.
4. Argo CD erkennt die neue Revision und gleicht den Git-Zustand mit dem Cluster ab.
5. Bei deaktivierter automatischer Synchronisierung wird die Synchronisierung manuell in der Argo-CD-Weboberfläche gestartet.
6. Nach dem Sync werden Synchronisierungs- und Health-Status kontrolliert.

### Beispiel: Änderungen überprüfen

```bash
git diff
git status
```

### Änderungen committen und pushen

```bash
git add <dateien>
git commit -m "Beschreibung der Änderung"
git push
```

### Application-Status kontrollieren

```bash
kubectl get applications -n argocd
kubectl get application todo -n argocd
kubectl get application yelb -n argocd
```

Eine erfolgreiche Synchronisierung wird mit `Synced` angezeigt. Ein gesunder Zustand wird mit `Healthy` angezeigt.

### RollingUpdates beobachten

Wenn eine Änderung an einem Deployment einen neuen Pod benötigt, kann das RollingUpdate nach dem manuellen Sync beobachtet werden:

```bash
kubectl rollout status deployment/todo-ui -n todo
kubectl get pods -n todo -w
```

Nicht jede Git-Änderung löst einen RollingUpdate aus. Änderungen an einem Deployment-Pod-Template, beispielsweise am Container-Image, können einen neuen Rollout auslösen. Änderungen ausschließlich an Metadaten des Deployments müssen das nicht tun.

## Nützliche Befehle

### Projekte auflisten

```bash
kubectl get appprojects -n argocd
```

### Applications auflisten

```bash
kubectl get applications -n argocd
```

### AppProject anzeigen

```bash
kubectl get appproject todo -n argocd -o yaml
kubectl get appproject yelb -n argocd -o yaml
```

### Application-Konfiguration prüfen

```bash
kubectl get application todo -n argocd -o yaml
kubectl get application yelb -n argocd -o yaml
```

### Argo-CD-Pods prüfen

```bash
kubectl get pods -n argocd
```

## Aktueller Stand

- [x] Argo CD installiert
- [x] HTTPS-Zugriff über Traefik eingerichtet
- [x] TLS-Zertifikat über cert-manager eingerichtet
- [x] Admin-Passwort geändert und im Passwortmanager gespeichert
- [x] AppProject `todo` angelegt
- [x] AppProject `yelb` angelegt
- [x] Application `todo` angelegt und synchronisiert
- [x] Application `yelb` angelegt und synchronisiert
- [x] GitOps-Test mit einer Manifeständerung erfolgreich durchgeführt
- [x] Manueller Sync über die Argo-CD-Weboberfläche getestet
- [x] Installation per Kustomize + Patches (Argo CD `v3.6.7`)
- [x] App of Apps unter `infrastructure/argocd-apps` (metallb, metallb-config, headlamp, podinfo, petclinic, todo, yelb)
