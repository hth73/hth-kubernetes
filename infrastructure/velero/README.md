# Kubernetes Backup mit Velero, RustFS und OpenBao

## 1. Zielsetzung

Ziel ist eine zuverlässige Backup- und Restore-Lösung für den Kubernetes-Cluster.

Die Lösung verwendet:

- **Velero** für Kubernetes-Ressourcen-Backups und Restores.
- **RustFS** als S3-kompatiblen Object Storage.
- **Caddy** als TLS-Reverse-Proxy für RustFS.
- **OpenBao** als zentralen Secret Store.
- **External Secrets Operator (ESO)** zur Bereitstellung von Kubernetes-Secrets.
- **gopass** als dauerhafte Quelle für wichtige Zugangsdaten und Secrets.

Die Lösung soll sowohl vollständige Cluster-Backups als auch gezielte Wiederherstellungen einzelner Namespaces ermöglichen.

Ein wesentlicher Bestandteil ist die praktische Validierung des Restore-Verfahrens.

## 2. Architektur

### 2.1 Komponenten

| Komponente | Funktion |
|---|---|
| Kubernetes / Flatcar | Kubernetes-Cluster |
| Velero | Backup und Restore |
| RustFS | S3-kompatibler Backup-Speicher |
| Caddy | TLS-Terminierung und Reverse Proxy |
| OpenBao | Secret Management |
| External Secrets Operator | Synchronisierung von Secrets |
| gopass | Dauerhafte Ablage der Ausgangs-Secrets |

### 2.2 RustFS

RustFS läuft auf einem Raspberry Pi unter:

- Host: `mina.htdom.lan`
- IP: `192.168.178.3`
- S3 API: Port `9000`
- Web Console: Port `9001`

Caddy stellt folgende interne Endpunkte bereit:

| Hostname | Backend |
|---|---|
| `s3-rustfs.htdom.lan` | RustFS S3 API, Port 9000 |
| `rustfs.htdom.lan` | RustFS Console, Port 9001 |

Velero verwendet den S3-Endpunkt:

`https://s3-rustfs.htdom.lan`

Bucket: `k8s-backup`  
Region: `eu-central-1`

Für Velero existiert ein eigener S3-Benutzer mit eingeschränkten Berechtigungen.

### 2.3 Velero-Konfiguration

Verwendete Versionen:

| Komponente | Version |
|---|---|
| Velero Helm Chart | 12.2.6 |
| Velero | v1.19.0 |
| AWS Plugin | v1.15.0 |

Namespace: `velero`

Wesentliche Konfiguration des BackupStorageLocation:

```yaml
provider: aws
objectStorage:
  bucket: k8s-backup
config:
  region: eu-central-1
  s3Url: https://s3-rustfs.htdom.lan
  s3ForcePathStyle: "true"
  caCertRef:
    name: rustfs-ca
    key: ca.crt
```

Weitere Einstellungen:

- `credentials.useSecret: true`
- `credentials.existingSecret: velero-credentials`
- `backupsEnabled: true`
- `snapshotsEnabled: false`
- `deployNodeAgent: false`
- `upgradeCRDs: true`
- `cleanUpCRDs: false`

Die Zugangsdaten und das CA-Zertifikat werden nicht direkt in Git abgelegt.

### 2.4 OpenBao und External Secrets Operator

OpenBao läuft im Namespace `openbao`.

Die aktuelle Installation verwendet:

- Standalone-Betrieb
- PebbleDB
- PersistentVolumeClaim `data-openbao-0`
- StorageClass `local-path`

ESO verwendet einen `ClusterSecretStore` namens `openbao`.

Die Verbindung erfolgt über:

- Adresse: `http://openbao.openbao.svc:8200`
- KV-Version: v2
- Secret Path: `secret`
- Authentifizierung: Kubernetes
- Rolle: `eso`

Die dauerhafte Quelle der Secrets ist gopass. OpenBao kann bei Bedarf neu aufgebaut und aus gopass erneut befüllt werden.

Das ist eine bewusste Architekturentscheidung: Ein vollständiger Restore der OpenBao-PVC-Daten ist derzeit nicht Bestandteil des getesteten Backup-Verfahrens.

## 3. Netzwerk und TLS

RustFS ist über Caddy mit einem internen CA-Zertifikat abgesichert.

Das CA-Zertifikat wird im Namespace `velero` als Secret bereitgestellt:

- Secret: `rustfs-ca`
- Schlüssel: `ca.crt`

Die Velero-Konfiguration referenziert dieses Secret.

Der S3-Zugriff wurde mit dem AWS CLI erfolgreich getestet. Upload und Download funktionierten über den TLS-Endpunkt.

### 3.1 Netzwerk-Routing

Der Kubernetes-Cluster verwendet Cilium mit Native Routing und WireGuard-Verschlüsselung.

Damit der Raspberry Pi `mina` die Pod-Netze erreichen kann, wurden dort Routen eingerichtet:

```bash
sudo ip route add 172.20.210.0/24 via 192.168.178.210
sudo ip route add 172.20.213.0/24 via 192.168.178.213
sudo ip route add 172.20.214.0/24 via 192.168.178.214
```

Diese Routen müssen dauerhaft konfiguriert werden. Die bisherige Einrichtung ist noch separat auf Persistenz und Idempotenz zu prüfen.

## 4. Inbetriebnahme und Statuskontrollen

### 4.1 BackupStorageLocation prüfen

```bash
kubectl get backupstoragelocation -n velero
kubectl describe backupstoragelocation default -n velero
```

Erwarteter Zustand:

```text
NAME      PHASE
default   Available
```

`Available` bestätigt, dass Velero den konfigurierten Object Storage erreichen und verwenden kann.

### 4.2 Velero-Pods prüfen

```bash
kubectl get pods -n velero
kubectl logs -n velero deployment/velero
```

### 4.3 RustFS und S3-Verbindung prüfen

Bei Problemen zuerst die Erreichbarkeit des Endpunkts und die TLS-Verbindung kontrollieren:

```bash
curl -v https://s3-rustfs.htdom.lan
```

Dabei ist zu beachten, dass eine S3-Antwort wie `403 AccessDenied` nicht zwangsläufig einen Netzwerkfehler bedeutet. Sie kann auch zeigen, dass der Endpunkt erreichbar ist, aber eine Authentifizierung fehlt.

Für einen vollständigen Funktionstest sollte ein authentifizierter S3-Upload und Download verwendet werden.

## 5. Backup-Tests

### 5.1 Einfacher Funktionstest

Ein erster Test wurde mit folgendem Befehl ausgeführt:

```bash
velero backup create test-rustfs \
  --include-namespaces default \
  --wait
```

Ergebnis:

- Backup erfolgreich abgeschlossen.
- 7 von 7 Ressourcen gesichert.
- Keine fehlgeschlagenen Hooks.
- Keine Volume-Backups.

Damit wurden die grundlegende Velero-Integration, die Verbindung zu RustFS und das Schreiben des Backups erfolgreich geprüft.

### 5.2 Vollständiges Cluster-Backup

Am 21.12.2026 wurde ein vollständiges Cluster-Backup erstellt:

```bash
velero backup create cluster-full-20261221 \
  --include-cluster-resources=true \
  --wait
```

Ergebnis:

```text
NAME                    STATUS      ERRORS   WARNINGS
cluster-full-20261221   Completed   0        0
```

Die Detailprüfung erfolgte mit:

```bash
velero backup get

velero backup describe cluster-full-20261221 --details

velero backup logs cluster-full-20261221
```

Ergebnis aus `backup describe`:

| Kennzahl | Ergebnis |
|---|---:|
| Status | Completed |
| Zu sichernde Ressourcen | 1039 |
| Gesicherte Ressourcen | 1039 |
| Fehler | 0 |
| Warnungen | 0 |
| TTL | 720 Stunden |
| Speicherort | default |

Das Backup enthielt sowohl Namespaced- als auch Cluster-Ressourcen.

Unter anderem wurden folgende Komponenten erfasst:

- Argo CD einschließlich Application `podinfo`
- cert-manager einschließlich Certificate-Ressourcen
- Cilium
- External Secrets Operator
- MetalLB
- Traefik
- Velero
- OpenBao-Kubernetes-Ressourcen
- Namespace `podinfo` einschließlich seiner Ressourcen

### 5.3 Backup-Details und Debug-Ausgaben kontrollieren

```bash
velero backup describe cluster-full-20261221 --details

velero backup logs cluster-full-20261221 \
  | rg -i 'podinfo|error|warning|failed'
```

Die gezielte Suche nach einem Namespace ist hilfreich, um zu prüfen, ob dessen Ressourcen tatsächlich im Backup enthalten sind.

Beispielsweise sollten für `podinfo` unter anderem folgende Ressourcentypen auftauchen:

- Namespace
- Deployment und ReplicaSets
- Pods
- Service und Endpoints
- ConfigMaps
- Secrets
- ServiceAccounts
- RoleBindings
- NetworkPolicies
- Ingress
- PodDisruptionBudget
- Certificate
- ExternalSecret

### 5.4 Wichtiger Hinweis zu Persistent Volumes

Das vollständige Backup hat die Kubernetes-Ressourcen von OpenBao erfasst, darunter:

- PVC `openbao/data-openbao-0`
- das zugehörige PersistentVolume

Die eigentlichen Volume-Daten wurden jedoch nicht gesichert.

Die Backup-Details zeigten:

- File System Backup: `false`
- keine Velero-native Volume-Snapshots
- keine CSI-Snapshot-Restores
- keine Pod Volume Backups

Das bedeutet: Die Kubernetes-Metadaten des PVC und PV sind vorhanden, aber daraus lässt sich der tatsächliche Inhalt des OpenBao-Datenträgers nicht wiederherstellen.

Für Stateful Workloads muss daher eine separate Volume-Backup-Strategie eingerichtet und getestet werden.

## 6. Restore-Test mit podinfo

### 6.1 Ziel des Tests

Der Restore-Test soll nachweisen, dass ein einzelner Namespace aus einem vollständigen Cluster-Backup wiederhergestellt werden kann.

Dabei soll insbesondere geprüft werden:

- Namespace und Kubernetes-Ressourcen werden wiederhergestellt.
- Deployments und Pods starten erneut.
- NetworkPolicies und Ingress werden wiederhergestellt.
- cert-manager stellt die TLS-Konfiguration wieder bereit.
- External Secrets Operator synchronisiert Secrets erneut aus OpenBao.
- Argo CD bleibt verfügbar und übernimmt nicht unkontrolliert die Wiederherstellung.

Der Test wurde am 21.12.2026 erfolgreich durchgeführt.

### 6.2 Vorbereitung: Argo CD Auto-Sync deaktivieren

Vor dem Löschen des Namespace muss verhindert werden, dass Argo CD die fehlenden Ressourcen automatisch wieder anlegt.

Zunächst den aktuellen Zustand prüfen:

```bash
argocd app get podinfo
```

Die Ausgabe muss zeigen:

```text
Sync Policy:        Manual
Sync Status:        Synced
Health Status:      Healthy
```

Falls die Application noch Auto-Sync verwendet, kann die Sync Policy mit dem CLI deaktiviert werden:

```bash
argocd app set podinfo --sync-policy none
```

Anschließend erneut kontrollieren:

```bash
argocd app get podinfo

kubectl -n argocd get application podinfo \
  -o jsonpath='{.spec.syncPolicy}{"\n"}'
```

Wichtig: Die Application selbst bleibt erhalten. Nur die automatische Synchronisierung wird deaktiviert.

Die Git-Konfiguration muss ebenfalls entsprechend angepasst werden, damit ein späterer Argo-CD-Abgleich die automatische Synchronisierung nicht wieder aktiviert.

### 6.3 Namespace vor dem Restore löschen

Vor der Löschung sicherstellen, dass der Namespace vorhanden ist:

```bash
kubectl get namespace podinfo
```

Dann den Namespace löschen:

```bash
kubectl delete namespace podinfo
```

Die Löschung bestätigen.

Anschließend prüfen:

```bash
kubectl get namespace podinfo

kubectl -n argocd get application podinfo
```

Erwartetes Ergebnis:

```text
Error from server (NotFound): namespaces "podinfo" not found
```

Die Argo-CD-Application muss weiterhin existieren:

```text
NAME      SYNC STATUS   HEALTH STATUS
podinfo   OutOfSync     Missing
```

Das ist der gewünschte Ausgangszustand für den Restore-Test.

**Wichtig:** Während des Tests keinen manuellen Argo-CD-Sync auslösen.

### 6.4 Namespace gezielt mit Velero wiederherstellen

Es wird ausdrücklich nur der Namespace `podinfo` wiederhergestellt. Das vollständige Cluster-Backup wird nicht als Cluster-Restore eingespielt.

Befehl:

```bash
velero restore create podinfo-restore-20261221 \
  --from-backup cluster-full-20261221 \
  --include-namespaces podinfo \
  --wait
```

Velero wartet mit `--wait` auf den Abschluss des Restore-Vorgangs.

Ergebnis:

```text
Restore request "podinfo-restore-20261221" submitted successfully.

Restore completed with status: Completed.
```

### 6.5 Restore-Ergebnis kontrollieren

Zunächst den Status prüfen:

```bash
velero restore get
```

Details anzeigen:

```bash
velero restore describe podinfo-restore-20261221 --details
```

Restore-Logs untersuchen:

```bash
velero restore logs podinfo-restore-20261221
```

Gezielt nach Fehlern und Warnungen suchen:

```bash
velero restore logs podinfo-restore-20261221 \
  | rg -i 'error|warning|failed'
```

Ergebnis des Tests:

| Kennzahl | Ergebnis |
|---|---:|
| Restore-Status | Completed |
| Ressourcen zur Wiederherstellung | 24 |
| Wiederhergestellte Ressourcen | 24 |
| Fehler | 0 |
| Warnungen | 3 |

Die drei Warnungen wurden durch bereits vorhandene, vom Kubernetes- bzw. Cilium-System verwaltete Ressourcen verursacht.

### 6.6 Einordnung der Restore-Warnungen

**Warnung 1: `kube-root-ca.crt`**

```text
could not restore, ConfigMap:kube-root-ca.crt already exists.
Warning: the in-cluster version is different than the backed-up version
```

Die ConfigMap wird beim Anlegen eines Kubernetes-Namespace automatisch erzeugt.

Velero hat die bereits vorhandene ConfigMap nicht überschrieben.

Bewertung: Erwartbares Verhalten, kein Restore-Fehler.

**Warnungen 2 und 3: CiliumEndpoint**

```text
could not restore, CiliumEndpoint:podinfo-5fc4966bcf-7rpfp already exists.
Warning: the in-cluster version is different than the backed-up version
```

Dasselbe gilt für den zweiten Pod.

Cilium erzeugt und verwaltet die CiliumEndpoint-Ressourcen selbst. Nach dem Start der Pods waren die entsprechenden Endpoints bereits vorhanden.

Velero hat die vorhandenen Ressourcen übersprungen.

Bewertung: Erwartbares Verhalten, kein Restore-Fehler.

**Weitere Meldungen: `No annotations found`**

Beispiel:

```text
No annotations found for podinfo/default,
using restore spec setting: false
```

Diese Meldungen betreffen unter anderem ServiceAccounts, Pods und das ExternalSecret.

Velero verwendet in diesen Fällen die entsprechende Einstellung aus der Restore-Konfiguration. Die Meldungen sind für sich genommen kein Hinweis auf einen fehlgeschlagenen Restore.

Entscheidend ist die abschließende Restore-Bilanz und die anschließende Funktionsprüfung.

### 6.7 Kubernetes-Ressourcen nach dem Restore prüfen

Alle wesentlichen Ressourcen anzeigen:

```bash
kubectl get all -n podinfo
```

Zusätzliche Ressourcen prüfen:

```bash
kubectl get \
  networkpolicy,certificate,certificaterequest,externalsecret,secret,ingress,pdb \
  -n podinfo
```

Im Test wurden folgende Ergebnisse erreicht:

**Deployment und Pods**

```text
NAME                      READY   UP-TO-DATE   AVAILABLE
deployment.apps/podinfo   2/2     2            2
```

Beide Pods liefen mit `1/1 Running`.

**NetworkPolicies**

```text
podinfo-egress
podinfo-ingress
```

Beide NetworkPolicies waren vorhanden.

**cert-manager**

```text
NAME                READY   SECRET
podinfo.htdom.lan   True    podinfo-pki-secret
```

Auch der CertificateRequest war genehmigt und erfolgreich:

```text
APPROVED   READY
True       True
```

Das TLS-Secret `podinfo-pki-secret` war vorhanden.

**External Secrets Operator**

```text
NAME          STORE     STATUS         READY
test-secret   openbao   SecretSynced   True
```

Das zugehörige Kubernetes-Secret `test-secret` war ebenfalls vorhanden.

Damit wurde nachgewiesen, dass ESO das Secret nach dem Restore erneut erfolgreich aus OpenBao synchronisieren konnte.

**Ingress**

```text
NAME               CLASS     HOSTS               ADDRESS
podinfo.htdom.lan  traefik   podinfo.htdom.lan   192.168.178.230
```

Der Ingress war vorhanden und zeigte auf die erwartete Traefik-Adresse.

**PodDisruptionBudget**

```text
NAME      MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS
podinfo   N/A             1                 1
```

Auch das PDB wurde wiederhergestellt.

### 6.8 Argo CD nach dem Restore prüfen

Zum Abschluss die Argo-CD-Application kontrollieren:

```bash
argocd app get podinfo
```

Ergebnis:

```text
Sync Policy:        Manual
Sync Status:        Synced to main (27abfc6)
Health Status:      Healthy
```

Die Application blieb während des gesamten Tests erhalten.

Argo CD erkannte nach dem Restore die wiederhergestellten Ressourcen und zeigte den erwarteten Sollzustand an. Ein automatischer Sync war nicht erforderlich.

## 7. Gesamtergebnis des Restore-Tests

<ins>Der Namespace-Restore wurde erfolgreich validiert.</ins>

| Testschritt | Ergebnis |
|---|---|
| RustFS als Backup-Speicher | Erfolgreich |
| TLS-Verbindung zu RustFS | Erfolgreich |
| S3-Authentifizierung | Erfolgreich |
| Einfacher Backup-Test | Erfolgreich |
| Vollständiges Cluster-Backup | Erfolgreich |
| 1039 von 1039 Ressourcen gesichert | Erfolgreich |
| Namespace `podinfo` gelöscht | Erfolgreich |
| Argo CD Auto-Sync deaktiviert | Erfolgreich |
| Namespace-Restore | Erfolgreich |
| 24 von 24 Ressourcen verarbeitet | Erfolgreich |
| Deployment 2/2 Ready | Erfolgreich |
| cert-manager | Erfolgreich |
| External Secrets Operator / OpenBao | Erfolgreich |
| Ingress und NetworkPolicies | Erfolgreich |
| Argo CD Healthy und Synced | Erfolgreich |

Die drei Restore-Warnungen betrafen ausschließlich bereits vorhandene Systemressourcen (`kube-root-ca.crt` und CiliumEndpoints). Es gab keine Restore-Fehler.

## 8. Noch offene Punkte

### 8.1 Persistent Volume Backups

Das vollständige Cluster-Backup sichert derzeit Kubernetes-Ressourcen, aber keine tatsächlichen Volume-Daten.

Für Stateful Workloads muss eine geeignete Strategie definiert werden.

Zu prüfen sind insbesondere:

- Velero File System Backup mit Node Agent und Kopia.
- CSI-Snapshots, sofern Storage und CSI-Treiber dies unterstützen.
- Separate Backups der jeweiligen Applikationsdaten.

Ein späterer Restore-Test muss auch die tatsächlichen Daten auf dem wiederhergestellten Volume validieren.

### 8.2 OpenBao

OpenBao ist in der aktuellen Architektur wiederherstellbar, indem die Installation neu aufgebaut und die Secrets aus gopass erneut eingespielt werden.

Der PVC-Inhalt wird durch das aktuelle Velero-Backup nicht gesichert.

### 8.3 Netzwerk-Routen

Die zusätzlichen Routen auf `mina` müssen dauerhaft und idempotent eingerichtet werden.

### 8.4 RustFS Versionierung

Die Aktivierung der S3-Bucket-Versionierung ist noch zu entscheiden.

Bei aktivierter Versionierung werden Löschungen über Delete Marker abgebildet; ältere Objektversionen bleiben grundsätzlich erhalten. Ohne Versionierung werden Objekte durch `DeleteObject` gelöscht.

## 9. Fazit

Die Integration von Velero und RustFS funktioniert.

Der vollständige Cluster-Backup-Test war erfolgreich. Zusätzlich wurde die Wiederherstellung eines gelöschten Namespaces praktisch durchgeführt und validiert.

Besonders wichtig ist, dass nicht nur die Kubernetes-Ressourcen wiederhergestellt wurden, sondern auch die abhängigen Controller ihre Aufgaben wieder aufgenommen haben:

- Cilium
- cert-manager
- External Secrets Operator
- OpenBao
- Traefik
- Argo CD

Damit ist der Backup- und Restore-Pfad für Kubernetes-Ressourcen nachgewiesen.

Die nächste wesentliche Ausbaustufe ist die Sicherung und Wiederherstellung persistenter Volume-Daten.
