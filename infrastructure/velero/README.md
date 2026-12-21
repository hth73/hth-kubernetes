# Kubernetes Backup mit Velero, RustFS und OpenBao

**Projekt:** hth-kubernetes  
**Stand:** 21.12.2026  
**Status:** Implementierung abgeschlossen, erster Backup- und Restore-Test noch ausstehend

---

## 1. Zielsetzung

Ziel ist die Bereitstellung einer zentralen Backup-Lösung für den Kubernetes-Cluster.

Die Lösung besteht aus drei wesentlichen Komponenten:

- **Velero:** Backup und Restore von Kubernetes-Ressourcen.
- **RustFS:** S3-kompatibler Objektspeicher für die Backup-Daten.
- **OpenBao + External Secrets Operator (ESO):** Zentrale Verwaltung und Bereitstellung von Zugangsdaten und TLS-Zertifikaten.

Die dauerhafte Quelle der Secrets ist `gopass`. OpenBao wird bei einem Neuaufbau des Clusters neu initialisiert und anschließend aus gopass befüllt.

### Architekturübersicht

```text
                    Kubernetes Cluster
                 ┌────────────────────────┐
                 │                        │
                 │       Velero           │
                 │                        │
                 │  Backup / Restore     │
                 └───────────┬────────────┘
                             │
                    AWS S3 Plugin
                             │
                 HTTPS + S3 API
                             │
                             ▼
                 ┌───────────────────────┐
                 │   Caddy Reverse Proxy │
                 │                       │
                 │ s3-rustfs.htdom.lan  │
                 └───────────┬───────────┘
                             │
                             ▼
                 ┌───────────────────────┐
                 │        RustFS         │
                 │                       │
                 │    S3 Bucket          │
                 │     k8s-backup        │
                 └───────────────────────┘


       Secret Management
       ─────────────────

       gopass
         │
         ▼
       OpenBao (KV v2)
         │
         ▼
       External Secrets Operator
         │
         ├── velero-credentials
         │     └── S3 Access / Secret Key
         │
         └── rustfs-ca
               └── Caddy Root CA
```

## 2. Infrastruktur und Endpunkte

| Komponente | Konfiguration |
|---|---|
| Kubernetes | v1.37.4 |
| Kubernetes Nodes | Flatcar Linux |
| Velero Namespace | `velero` |
| OpenBao Namespace | `openbao` |
| ESO Namespace | `external-secrets` |
| RustFS Host | `mina.htdom.lan` |
| RustFS IP | `192.168.178.3` |
| Caddy Reverse Proxy | HTTPS / Port 443 |
| S3 Endpoint | `https://s3-rustfs.htdom.lan` |
| RustFS Bucket | `k8s-backup` |
| S3 Region | `eu-central-1` |

Caddy stellt zwei Endpunkte bereit:

- `rustfs.htdom.lan`: RustFS Management Console, Port 9001.
- `s3-rustfs.htdom.lan`: S3 API, Port 9000.

Velero verwendet ausschließlich den S3-Endpunkt.

## 3. RustFS konfigurieren

### 3.1 S3-Benutzer und Berechtigungen

Für Velero wurde ein eigener Benutzer eingerichtet:

- Benutzer: `velero`
- Gruppe: `velero-backup`

Der Benutzer erhält ausschließlich die für den Bucket `k8s-backup` benötigten Berechtigungen.

Die Policy umfasst:

**Bucket-Berechtigungen**

- `s3:GetBucketLocation`
- `s3:ListBucket`
- `s3:ListBucketMultipartUploads`

**Objekt-Berechtigungen**

- `s3:GetObject`
- `s3:PutObject`
- `s3:DeleteObject`
- `s3:AbortMultipartUpload`
- `s3:ListMultipartUploadParts`

Die Zugangsdaten werden nicht in Kubernetes-Manifests hinterlegt.

### 3.2 S3-Verbindung testen

Die Verbindung wurde zunächst außerhalb von Kubernetes mit dem AWS CLI getestet.

Beispielsweise:

```bash
aws s3api head-bucket \
  --bucket k8s-backup \
  --endpoint-url https://s3-rustfs.htdom.lan \
  --region eu-central-1
```

Upload und Download:

```bash
echo "Velero S3 connectivity test" > /tmp/velero-test.txt

aws s3 cp /tmp/velero-test.txt \
  s3://k8s-backup/velero-test.txt \
  --endpoint-url https://s3-rustfs.htdom.lan \
  --region eu-central-1

aws s3 cp \
  s3://k8s-backup/velero-test.txt \
  /tmp/velero-test-download.txt \
  --endpoint-url https://s3-rustfs.htdom.lan \
  --region eu-central-1

diff /tmp/velero-test.txt /tmp/velero-test-download.txt
```

Der Test war erfolgreich.

### 3.3 S3-Versionierung

Die Auswirkungen der S3-Versionierung wurden ebenfalls untersucht.

Bei deaktivierter Versionierung wird ein Objekt durch `DeleteObject` gelöscht.

Bei aktivierter Versionierung wird ein Delete Marker angelegt. Die vorherige Objektversion bleibt erhalten und kann wiederhergestellt werden.

Die endgültige Versionierungsstrategie ist separat festzulegen.

## 4. Secrets mit gopass und OpenBao

### 4.1 gopass als dauerhafte Quelle

Die Zugangsdaten und das Caddy-Root-Zertifikat werden in gopass verwaltet.

Verwendete Einträge:

```text
homelab/infrastructure/rustfs/velero/access_key
homelab/infrastructure/rustfs/velero/secret_key
homelab/infrastructure/rustfs/tls/caddy-root-ca
```

Das Zertifikat wird als vollständiger mehrzeiliger PEM-Inhalt gespeichert.

OpenBao ist bewusst nicht die dauerhafte Quelle der Secrets. Bei einem Neuaufbau wird OpenBao neu initialisiert und aus gopass befüllt.

### 4.2 OpenBao KV v2

Die Secrets werden über das Seed-Skript `scripts/openbao.sh` in die KV-v2-Engine geschrieben.

Die Ablage erfolgt unter:

```text
secret/
├── infrastructure/
│   └── rustfs/
│       ├── velero/
│       │   ├── access_key
│       │   └── secret_key
│       └── tls/
│           └── caddy-root-ca
```

Die entsprechenden OpenBao-Pfade lauten:

```text
secret/infrastructure/rustfs/velero
secret/infrastructure/rustfs/tls
```

Das Seed-Skript liest die Einträge aus `infrastructure/openbao/seed.conf`.

### 4.3 Mehrzeilige Secrets: Fehler und Korrektur

Bei der ersten Übertragung des Caddy-Root-Zertifikats wurde festgestellt, dass `gopass show -o` in der verwendeten Konstellation nicht den vollständigen mehrzeiligen Zertifikatsinhalt lieferte.

Das Kubernetes-Secret enthielt zunächst nur 27 Bytes:

```text
-----BEGIN CERTIFICATE-----
```

Ursache war die Verwendung von:

```bash
gopass show -o "$gp"
```

Die Speicherung in gopass war korrekt. Geändert werden musste ausschließlich die Verarbeitung im Seed-Skript.

Die korrigierte Verarbeitung verwendet `gopass show` und entfernt die Metadatenzeile sowie die unmittelbar folgende Trennzeile:

```bash
value="$(gopass show "$gp" 2>/dev/null |
  awk 'NR == 1 && /^Secret: / { next }
       NR == 2 && /^$/ { next }
       { print }')" \
  || die "gopass-Eintrag '$gp' fehlt."
```

Damit bleiben mehrzeilige PEM-Inhalte vollständig erhalten.

Die Syntax des Skripts wird vor der Ausführung geprüft:

```bash
bash -n scripts/openbao.sh
```

Anschließend werden die Secrets erneut eingespielt:

```bash
make openbao-seed
```

## 5. External Secrets Operator

Der External Secrets Operator verbindet sich über einen `ClusterSecretStore` mit OpenBao.

Konfiguration:

| Einstellung | Wert |
|---|---|
| SecretStore | `openbao` |
| OpenBao Service | `http://openbao.openbao.svc:8200` |
| KV Mount | `secret` |
| KV Version | `v2` |
| Auth Method | Kubernetes |
| Auth Role | `eso` |
| ServiceAccount | `eso` |
| Namespace | `external-secrets` |

Die OpenBao-Policy erlaubt dem ESO-ServiceAccount das Lesen der benötigten KV-Daten und Metadaten.

### 5.1 S3-Zugangsdaten

Das ExternalSecret `velero-credentials` erzeugt das Kubernetes-Secret:

```text
velero/velero-credentials
```

Es stellt die Zugangsdaten als `cloud`-Credentials-Datei für den AWS-Plugin-Provider bereit.

### 5.2 CA-Zertifikat

Das ExternalSecret `rustfs-ca` erzeugt:

```text
velero/rustfs-ca
```

Der Kubernetes-Secret-Key lautet:

```text
ca.crt
```

Die CA wird aus OpenBao unter `secret/infrastructure/rustfs/tls` gelesen.

Nach einer Änderung kann ESO gezielt zur erneuten Synchronisierung aufgefordert werden:

```bash
kubectl -n velero annotate externalsecret rustfs-ca \
  force-sync="$(date +%s)" --overwrite
```

## 6. Velero installieren

### 6.1 Helm Chart

Velero wird über Helm und Argo CD verwaltet.

Helm Repository:

```text
https://vmware-tanzu.github.io/helm-charts
```

Festgelegte Versionen:

| Komponente | Version |
|---|---|
| Helm Chart | 12.2.6 |
| Velero Image | `velero/velero:v1.19.0` |
| AWS Plugin | `velero/velero-plugin-for-aws:v1.15.0` |

Die Chart-Werte und CRDs wurden vor der Installation untersucht:

```bash
helm show chart vmware-tanzu/velero --version 12.2.6

helm show values vmware-tanzu/velero \
  --version 12.2.6

helm show crds vmware-tanzu/velero \
  --version 12.2.6
```

### 6.2 Wesentliche Konfiguration

| Einstellung | Wert |
|---|---|
| Namespace | `velero` |
| Provider | `aws` |
| Bucket | `k8s-backup` |
| Region | `eu-central-1` |
| S3 URL | `https://s3-rustfs.htdom.lan` |
| Path Style | aktiviert |
| BackupStorageLocation | `default` |
| CA Secret | `rustfs-ca` |
| Credentials Secret | `velero-credentials` |
| Node Agent | deaktiviert |
| Volume Snapshots | deaktiviert |
| CRD Upgrade | aktiviert |

Die BackupStorageLocation verwendet:

```yaml
configuration:
  backupStorageLocation:
    - name: default
      provider: aws
      bucket: k8s-backup
      default: true
      accessMode: ReadWrite
      caCertRef:
        name: rustfs-ca
        key: ca.crt
      config:
        region: eu-central-1
        s3Url: https://s3-rustfs.htdom.lan
        s3ForcePathStyle: "true"
```

Die Zugangsdaten werden über das bestehende Kubernetes-Secret eingebunden:

```yaml
credentials:
  useSecret: true
  existingSecret: velero-credentials
```

Das AWS-Plugin wird als Init-Container installiert und stellt das Plugin-Verzeichnis für Velero bereit.

### 6.3 Volume Backups

Aktuell sind folgende Funktionen deaktiviert:

- Node Agent / File System Backup
- Volume Snapshots

Damit ist die aktuelle Implementierung zunächst auf Kubernetes-Ressourcen und deren Metadaten ausgerichtet.

Persistente Volume-Daten sind damit noch nicht automatisch gesichert. Eine spätere Erweiterung um CSI-Snapshots oder File System Backup muss gesondert geplant werden.

## 7. Netzwerkarchitektur und Fehlersuche

Die Verbindung zwischen Kubernetes-Pods und RustFS war der aufwendigste Teil der Implementierung.

### 7.1 Netzwerkübersicht

| System | IP-Adresse |
|---|---|
| RustFS / Caddy Host `mina` | `192.168.178.3` |
| Kubernetes Master | `192.168.178.210` |
| Kubernetes Worker 1 | `192.168.178.213` |
| Kubernetes Worker 2 | `192.168.178.214` |

Die Pod-Netze sind nodebezogen aufgeteilt:

| Node | Pod-CIDR |
|---|---|
| Master 1 | `172.20.210.0/24` |
| Worker 1 | `172.20.213.0/24` |
| Worker 2 | `172.20.214.0/24` |

Cilium arbeitet im Native-Routing-Modus. Die Pod-Netze liegen im übergeordneten Bereich:

```text
172.20.0.0/16
```

Die LAN-Verbindung der Nodes erfolgt über `enp0s8`.

### 7.2 Erste Diagnose: DNS

Zunächst wurde geprüft, ob der Pod den RustFS-Endpunkt korrekt auflösen kann.

```bash
kubectl -n velero exec netcheck -- \
  nslookup s3-rustfs.htdom.lan
```

Die Namensauflösung funktionierte:

```text
s3-rustfs.htdom.lan
  CNAME mina.htdom.lan

mina.htdom.lan
  A 192.168.178.3
```

Damit war DNS nicht die Ursache.

### 7.3 Zweite Diagnose: TCP-Verbindung

Ein Test direkt auf dem Kubernetes-Node funktionierte:

```bash
nc -zvw5 192.168.178.3 443
```

Aus dem Pod heraus lief derselbe Test zunächst in einen Timeout.

Ein Test-Pod wurde dafür gezielt auf Worker 1 gestartet:

```bash
kubectl run netcheck \
  -n velero \
  --restart=Never \
  --overrides='{"spec":{"nodeName":"flatcar-worker1"}}' \
  --image=nicolaka/netshoot \
  --command -- sleep 600
```

Anschließend:

```bash
kubectl -n velero exec netcheck -- \
  curl -iks https://s3-rustfs.htdom.lan
```

### 7.4 Cilium und Hubble

Hubble wurde zur Analyse des Paketflusses verwendet.

Die Verbindung konnte bis zum Host-Netzwerk verfolgt werden. Es wurde kein Cilium-Network-Policy-Drop festgestellt.

Die SYN-Pakete erreichten den RustFS-Host.

Damit war Cilium nicht die Ursache des beobachteten Timeouts.

### 7.5 Entscheidende Diagnose: fehlende Rückroute

Auf dem RustFS-Host wurde mit tcpdump geprüft, ob Pakete ankamen und wie die Antwortpakete geroutet wurden.

```bash
sudo tcpdump -ni any 'tcp port 443'
```

Dabei zeigte sich:

- Der Pod sendete SYN-Pakete an `192.168.178.3`.
- RustFS antwortete mit SYN/ACK.
- Der Rückweg wurde jedoch über das Default Gateway `192.168.178.1` geroutet.

Die Ursache war eine fehlende Route zu den Kubernetes-Pod-Netzen auf dem RustFS-Host.

Die entscheidende Prüfung:

```bash
ip route get 172.20.213.35
```

Vor der Korrektur:

```text
172.20.213.35 via 192.168.178.1 dev eth0
```

Die Antwortpakete nahmen damit den falschen Rückweg.

### 7.6 Temporärer Routing-Test

Zunächst wurde eine breite Route getestet:

```bash
sudo ip route add 172.20.0.0/16 \
  via 192.168.178.213 dev eth0
```

Danach funktionierte die TCP-Verbindung aus dem Pod.

Der Test bestätigte eindeutig, dass eine fehlende Rückroute die Ursache war.

Die breite Route wurde anschließend wieder entfernt und durch drei nodebezogene Routen ersetzt:

```bash
sudo ip route del 172.20.0.0/16 \
  via 192.168.178.213

sudo ip route add 172.20.210.0/24 via 192.168.178.210
sudo ip route add 172.20.213.0/24 via 192.168.178.213
sudo ip route add 172.20.214.0/24 via 192.168.178.214
```

Diese Routen sind aktuell auf `mina` gesetzt.

**Wichtig:** Die Routen sind momentan flüchtig. Sie müssen nach einem Neustart des Raspberry Pi erneut eingerichtet werden. Eine persistente Konfiguration ist noch ausstehend.

### 7.7 Warum MetalLB nicht verantwortlich war

MetalLB wurde als mögliche Fehlerquelle untersucht.

Der S3-Endpunkt löst direkt auf:

```text
192.168.178.3
```

Die MetalLB-IP-Adresse für Traefik liegt dagegen bei:

```text
192.168.178.230
```

Der S3-Datenverkehr läuft somit direkt zum RustFS-Host und nicht über einen MetalLB-Service.

MetalLB und Traefik waren daher nicht Ursache des Problems.

## 8. TLS-Fehler und Zertifikatskorrektur

Nach Behebung des Netzwerkproblems konnte der RustFS-Endpunkt erreicht werden.

Ein anonymer HTTP-Test aus dem Pod lieferte:

```text
HTTP/2 403
Server: RustFS
via: 1.1 Caddy
```

Das ist für einen nicht authentifizierten S3-Request ein erwartbares Ergebnis. Es bestätigt, dass HTTPS bis zum RustFS-Dienst funktioniert.

Velero meldete anschließend jedoch:

```text
tls: failed to verify certificate:
x509: certificate signed by unknown authority
```

Die Untersuchung des Kubernetes-Secrets ergab, dass `ca.crt` nur 27 Bytes enthielt.

Nach Korrektur des OpenBao-Seed-Skripts wurde das Secret erneut synchronisiert.

### 8.1 Zertifikatsprüfung

Prüfung des Kubernetes-Secrets:

```bash
kubectl -n velero get secret rustfs-ca \
  -o jsonpath='{.data.ca\.crt}' |
  base64 -d |
  openssl x509 -noout \
    -subject -issuer -fingerprint -sha256
```

Ergebnis:

```text
subject=CN = Caddy Local Authority - 2026 ECC Root
issuer=CN = Caddy Local Authority - 2026 ECC Root

sha256 Fingerprint=
25:C3:3D:B7:60:AC:42:49:13:63:E4:A5:49:55:E5:1A:74:20:26:D6:EE:FF:7F:7D:65:90:3A:12:7B:D1:B4:75
```

Der Fingerprint stimmt mit dem bekannten Caddy-Root-Zertifikat überein.

Die Zertifikatskette ist damit für Velero korrekt hinterlegt.

## 9. Aktueller Status

Die entscheidende Kubernetes-Ressource ist der BackupStorageLocation.

Prüfung:

```bash
kubectl -n velero get backupstoragelocation

kubectl -n velero describe backupstoragelocation default
```

Aktuelles Ergebnis:

```text
NAME      PHASE       LAST VALIDATED   AGE   DEFAULT
default   Available   58s              77m   true
```

Die Ressource enthält:

```text
Provider: aws
Bucket: k8s-backup
Region: eu-central-1
S3 URL: https://s3-rustfs.htdom.lan
CA Secret: rustfs-ca
Access Mode: ReadWrite
Phase: Available
```

Damit sind aktuell folgende Komponenten erfolgreich miteinander verbunden:

- Velero
- AWS S3 Plugin
- Caddy Reverse Proxy
- RustFS
- OpenBao
- External Secrets Operator
- Kubernetes Secrets

Der BackupStorageLocation ist verfügbar und erfolgreich validiert.

## 10. Betriebs- und Diagnosebefehle

### Velero

```bash
kubectl get pods -n velero

kubectl -n velero get backupstoragelocation

kubectl -n velero describe backupstoragelocation default

kubectl -n velero get backups
```

### External Secrets

```bash
kubectl -n velero get externalsecrets

kubectl -n velero describe externalsecret rustfs-ca

kubectl -n velero describe externalsecret velero-credentials

kubectl -n velero get secrets
```

### Zertifikat prüfen

```bash
kubectl -n velero get secret rustfs-ca \
  -o jsonpath='{.data.ca\.crt}' |
  base64 -d |
  openssl x509 -noout -subject -issuer -fingerprint -sha256
```

### Netzwerk prüfen

Auf dem Kubernetes-Node:

```bash
nc -zvw5 192.168.178.3 443
```

Auf dem RustFS-Host:

```bash
ip route get 172.20.213.35

ip route show | grep 172.20

sudo tcpdump -ni any 'tcp port 443'
```

Aus einem Test-Pod:

```bash
kubectl -n velero exec netcheck -- \
  curl -iks https://s3-rustfs.htdom.lan
```

## 11. Noch ausstehende Arbeiten

Die Implementierung der Infrastruktur ist abgeschlossen. Die eigentliche Backup- und Restore-Funktion muss noch praktisch verifiziert werden.

### 11.1 Erster Test-Backup

```bash
velero backup create test-rustfs \
  --include-namespaces default \
  --wait
```

Status und Logs:

```bash
velero backup describe test-rustfs --details

velero backup logs test-rustfs

velero backup get
```

Anschließend muss geprüft werden, ob die Backup-Objekte im RustFS-Bucket `k8s-backup` vorhanden sind.

### 11.2 Restore-Test

Ein erfolgreicher Backup-Lauf allein beweist noch nicht, dass die Wiederherstellung funktioniert.

Deshalb soll ein Restore-Test in einem separaten Namespace durchgeführt werden.

Dabei sind insbesondere folgende Punkte zu prüfen:

- Wiederherstellung der Kubernetes-Ressourcen.
- Korrekte Zuordnung von Namespaces.
- Vollständigkeit der wiederhergestellten Objekte.
- Verhalten bei persistenten Volumes.

### 11.3 Routing persistent machen

Die drei statischen Routen auf `mina` sind momentan nicht rebootfest.

Aktuelle Routen:

```text
172.20.210.0/24 via 192.168.178.210
172.20.213.0/24 via 192.168.178.213
172.20.214.0/24 via 192.168.178.214
```

Die Netzwerkkonfiguration von Ubuntu 24.04 muss noch geprüft werden, bevor die Routen dauerhaft in Netplan bzw. dem zuständigen Netzwerk-Renderer hinterlegt werden.

Alternativ können die Routen in das vorhandene Setup-Skript `samba_dns_network.sh` aufgenommen werden. Dieses Skript muss dafür idempotent und beim Systemstart zuverlässig ausgeführt werden.

### 11.4 Backup-Strategie erweitern

Für den produktiveren Betrieb sind weitere Entscheidungen notwendig:

- Backup-Zeitpläne und Aufbewahrungsfristen.
- Backup zusätzlicher Namespaces.
- Einbindung persistenter Volume-Daten.
- CSI-Snapshot-Unterstützung oder File System Backup.
- Wiederherstellung nach vollständigem Clusterverlust.
- Regelmäßige Restore-Tests.
- Überwachung fehlgeschlagener Backups.

---

## 12. Fazit

Die Verbindung zwischen Kubernetes und RustFS wurde erfolgreich hergestellt.

Während der Implementierung wurden zwei voneinander unabhängige Fehlerursachen identifiziert und behoben:

1. **Netzwerk:** Der RustFS-Host hatte keine Rückroute zu den Kubernetes-Pod-Netzen. Dadurch liefen die TCP-Verbindungen aus Pods in einen Timeout.
2. **TLS:** Das CA-Zertifikat wurde durch die Verwendung von `gopass show -o` unvollständig in OpenBao übertragen. Die Korrektur im Seed-Skript stellte den vollständigen PEM-Inhalt wieder her.

Die Secret-Verwaltung bleibt vollständig GitOps-kompatibel und basiert auf gopass als dauerhafter Quelle, OpenBao als Secret Store und ESO zur Synchronisierung in Kubernetes.

Der BackupStorageLocation steht inzwischen auf `Available`.

**Der nächste wichtige Meilenstein ist der erste erfolgreiche Velero-Backup-Lauf mit anschließendem Restore-Test.**
