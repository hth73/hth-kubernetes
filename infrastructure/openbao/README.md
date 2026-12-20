# OpenBao – Secrets für den Cluster

<img src="https://img.shields.io/badge/OpenBao-4A4A55?style=flat&logo=vault&labelColor=ffffff&logoColor=4A4A55" /> <img src="https://img.shields.io/badge/External%20Secrets-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/gopass-3e484d?style=flat&logo=gnuprivacyguard&logoColor=white" /> <img src="https://img.shields.io/badge/Argo%20CD-EF7B4D?style=flat&logo=argo&labelColor=ffffff&logoColor=EF7B4D" />

---

* [OpenBao Dokumentation](https://openbao.org/docs/)
* [OpenBao Helm-Chart](https://github.com/openbao/openbao-helm)
* [External Secrets Operator](https://external-secrets.io/) – siehe auch [README External Secrets](../external-secrets/README.md)

---

[Back to home](../../README.md)

---

### Inhaltsverzeichnis

- [Übersicht](#übersicht)
- [Grundsätze](#grundsätze)
- [Dateien](#dateien)
- [Einordnung in den Aufbau](#einordnung-in-den-aufbau)
- [Voraussetzungen](#voraussetzungen)
- [Schnellstart](#schnellstart)
- [Was `make openbao` im Detail macht](#was-make-openbao-im-detail-macht)
- [gopass-Struktur](#gopass-struktur)
- [Ein Secret für eine App bereitstellen](#ein-secret-für-eine-app-bereitstellen)
- [Betrieb](#betrieb)
- [Fehlersuche](#fehlersuche)
- [Sicherheit](#sicherheit)

---

## Übersicht

OpenBao ist ein Open-Source-Fork von HashiCorp Vault und hat dieselbe API. Im Homelab ist es die
**Verteilstelle für Secrets innerhalb des Clusters**. Der External Secrets Operator (ESO) liest
die Werte aus OpenBao und legt daraus normale Kubernetes-Secrets an, die die Apps wie gewohnt nutzen.

```text
gopass (Laptop)          make openbao-seed          OpenBao (secret/...)
  Quelle, dauerhaft  ─────────────────────────────▶  Verteilstelle im Cluster
                                                            │
                                         ClusterSecretStore │  Auth kubernetes, Role eso,
                                               "openbao"    │  Policy eso-read (nur lesen)
                                                            ▼
                                            External Secrets Operator
                                                            │  ExternalSecret je App
                                                            ▼
                                     Kubernetes-Secret (z. B. yelb/yelb-db-secret)
                                                            │
                                                            ▼
                                                      Pod der App
```

## Grundsätze

| Entscheidung | Bedeutung |
| ------------ | --------- |
| **Pro Cluster und kurzlebig** | OpenBao verwaltet nur die Secrets dieses Clusters. Wird der Cluster neu gebaut, entsteht auch ein neuer, leerer Tresor. |
| **gopass ist die Quelle** | Alle echten Werte (Passwörter, Tokens) liegen dauerhaft in gopass. `make openbao-seed` spielt sie nach jedem Neuaufbau ein. Ein Backup von OpenBao ist deshalb nicht nötig. |
| **Unseal-Keys und Root-Token in gopass** | `make openbao-init` schreibt sie direkt nach gopass, sie erscheinen nie auf dem Bildschirm und nie in Git. |
| **Manuelles Entsperren als Tor** | OpenBao startet versiegelt. Argo CD hält die root-app an dieser Stelle an, bis `make openbao-unseal` gelaufen ist. Danach werden ESO und die Apps ausgerollt. |
| **Standalone** | Ein Pod, Storage-Backend `pebbledb` auf einem PVC (`local-path`). Kein HA, kein Raft-Cluster. |
| **Nur lesen für ESO** | Die Policy `eso-read` erlaubt nur `read`/`list`. Geschrieben wird ausschließlich vom Laptop mit dem Root-Token. |

## Dateien

| Datei | Inhalt |
| ----- | ------ |
| [values.yaml](values.yaml) | Helm-Values: Standalone, PVC 2Gi `local-path`, Worker-Nodes, Ingress `bao.htdom.lan` mit `k8s-sub-ca`, UI an, Injector aus |
| [policies/eso-read.hcl](policies/eso-read.hcl) | Policy für ESO: `read` auf `secret/data/*`, `read`/`list` auf `secret/metadata/*` |
| [seed.conf](seed.conf) | Welche Werte in OpenBao eingespielt werden, echte Geheimnisse nur als `gopass:<pfad>` |
| [../argocd-apps/openbao.yaml](../argocd-apps/openbao.yaml) | Argo CD Application, Wave `20`, Multi-Source (Chart + Values aus diesem Repo) |
| [../../scripts/openbao.sh](../../scripts/openbao.sh) | Init, Unseal, Konfiguration und Seed. Aufruf über die Make-Targets `openbao*` |
| [../external-secrets/](../external-secrets/) | ESO-Konfiguration: ServiceAccount `eso`, ClusterSecretStore `openbao` |

## Einordnung in den Aufbau

```text
hth-ansible-wks   Packer → Vagrant → KubeOne (Kubernetes + Cilium) → cert-manager, Traefik
hth-kubernetes    make cluster: ... → export-ca-certs → local-path → hubble → Argo CD + root-app → make openbao
Argo CD           root-app rollt die Applications Wave für Wave aus:
```

| Wave | Application | Wartet auf |
| ---- | ----------- | ---------- |
| 0 | metallb | – |
| 10 | metallb-config | CRDs aus Wave 0 |
| **20** | **openbao** | IP für Traefik aus Wave 10. **Bleibt `Progressing`, bis OpenBao entsperrt ist.** |
| 30 | external-secrets | OpenBao entsperrt |
| 40 | external-secrets-config | CRDs aus Wave 30, OpenBao konfiguriert |
| 50 | headlamp | – |
| 55 / 60 | AppProjects / podinfo, petclinic, yelb, todo | Secrets über ESO |

Dass Argo CD an einer Wave wirklich wartet, liegt am eigenen Health-Check für `Application` in
[argocd-patch.yaml](../argocd/argocd-patch.yaml) (`resource.customizations.health.argoproj.io_Application`).
Ohne ihn gilt jede Child-Application sofort als healthy, und alle Waves würden direkt nacheinander angelegt.

Der Readiness-Check des OpenBao-Pods ruft `bao status` auf. Solange OpenBao versiegelt ist, ist der
Pod `0/1`, die Application `openbao` ist `Progressing`, und die root-app wartet. `make cluster` ruft am
Ende `make openbao` auf. Das Skript wartet, bis der Pod existiert, und entsperrt ihn. Danach läuft der
Rest von selbst weiter.

## Voraussetzungen

| Was | Wofür | Prüfen |
| --- | ----- | ------ |
| `bao`-CLI, gleiche Version wie im Cluster (`2.7.4`) | `configure`, `seed`, eigene Abfragen | `bao version` |
| `gopass` mit eingerichtetem Store | Unseal-Keys, Root-Token, App-Secrets | `gopass ls homelab` |
| `jq`, `kubectl` | Skript | |
| DNS bzw. `/etc/hosts`: `bao.htdom.lan` → `192.168.178.230` | lokales CLI über Traefik | `getent hosts bao.htdom.lan` |
| `k8s-root-ca.crt` im Repo-Root | TLS-Prüfung des CLI (`BAO_CACERT`) | `make export-ca-certs` |

`bao`-CLI unter Ubuntu installieren (Version an den Cluster anpassen):

```bash
mkdir -p ~/Downloads/openbao && cd ~/Downloads/openbao
curl -fLO https://github.com/openbao/openbao/releases/download/v2.7.4/openbao_2.7.4_linux_amd64.deb
curl -fLO https://github.com/openbao/openbao/releases/download/v2.7.4/checksums.txt
grep 'openbao_2.7.4_linux_amd64.deb$' checksums.txt | sha256sum -c -
sudo apt install ./openbao_2.7.4_linux_amd64.deb
bao version
```

## Schnellstart

```bash
make openbao
```

Das reicht für einen frisch gebauten Cluster. Einzelschritte:

| Target | Was passiert | Wann |
| ------ | ------------ | ---- |
| `make openbao` | `wait` + `init` + `unseal` + `configure` + `seed` | Neuaufbau, läuft automatisch am Ende von `make cluster` |
| `make openbao-status` | Seal-Status und Zustand des ClusterSecretStore | jederzeit |
| `make openbao-init` | warten, dann einmalig initialisieren | Neuaufbau |
| `make openbao-unseal` | entsperren mit 3 Keys aus gopass | nach jedem Neustart des Pods, z. B. `vagrant halt` / `vagrant up` |
| `make openbao-configure` | KV v2, Auth kubernetes, Policies, Role `eso` | nach Änderungen an Policies oder Role |
| `make openbao-seed` | Werte aus [seed.conf](seed.conf) schreiben | nach Änderungen an `seed.conf` oder an Werten in gopass |

Alle Schritte sind wiederholbar: Was schon erledigt ist, wird übersprungen. Einstellungen lassen sich
per Umgebungsvariable überschreiben (Kopf von [scripts/openbao.sh](../../scripts/openbao.sh)), z. B.
`OPENBAO_GOPASS_INIT` für einen anderen gopass-Pfad.

## Was `make openbao` im Detail macht

Hier sind die Schritte so beschrieben, wie man sie von Hand ausführen würde. Zum Verstehen und für
die Fehlersuche.

### 1. Warten auf den Pod (`wait`)

Argo CD installiert OpenBao in Wave 20. Das Skript wartet bis zu 15 Minuten, bis `bao status` im Pod antwortet.

```bash
kubectl exec -n openbao openbao-0 -- bao status
```

`Initialized false` und `Sealed true` sind direkt nach der Installation richtig.

### 2. Initialisieren (`init`)

```bash
kubectl exec -n openbao openbao-0 -- bao operator init -key-shares=5 -key-threshold=3 -format=json \
  | gopass insert -f -m homelab/openbao/kubeone/init
```

- Erzeugt 5 Unseal-Teilschlüssel (Shamir), von denen 3 zum Entsperren nötig sind, und den Root-Token.
- Diese Werte gibt es **genau einmal**. Das Skript prüft deshalb nach dem Speichern, ob gopass sie
  wirklich enthält. Schlägt das fehl, legt es sie in `~/openbao-init-<zeit>.json` (nur für dich
  lesbar) ab, statt sie zu verlieren.
- Ein vorhandener gopass-Eintrag stammt von einem früheren, nicht mehr existierenden Tresor und wird
  überschrieben. Die alte Version bleibt in der Git-Historie von gopass.

### 3. Entsperren (`unseal`)

```bash
kubectl exec -n openbao openbao-0 -- bao operator unseal \
  "$(gopass show homelab/openbao/kubeone/init | jq -r '.unseal_keys_b64[0]')"
# ... dasselbe mit [1] und [2]
```

- Init und Unseal laufen über `kubectl exec`, nicht über den Ingress: Solange OpenBao versiegelt ist,
  ist der Pod nicht Ready, und Traefik antwortet mit `503 no available server`.
- Ein angefangener Unseal-Vorgang wird vorher mit `bao operator unseal -reset` verworfen.
- Nach dem dritten Key: `Sealed false`, der Pod wird `1/1`, die Application `openbao` `Healthy`, und
  Argo CD rollt die nächsten Waves aus.

### 4. Konfigurieren (`configure`)

Ab hier arbeitet das lokale `bao`-CLI über `https://bao.htdom.lan` mit dem Root-Token aus gopass.
Das Skript setzt ihn nur als Umgebungsvariable `BAO_TOKEN`, ohne ihn auszugeben.

```bash
export BAO_ADDR=https://bao.htdom.lan
export BAO_CACERT=./k8s-root-ca.crt
export BAO_TOKEN="$(gopass show homelab/openbao/kubeone/init | jq -r .root_token)"

# Secret Engine KV v2 unter secret/
bao secrets enable -path=secret kv-v2

# Auth Method kubernetes: Pods weisen sich mit ihrem ServiceAccount-Token aus
bao auth enable kubernetes
bao write auth/kubernetes/config kubernetes_host="https://kubernetes.default.svc:443"

# Policy: was darf ESO?
bao policy write eso-read infrastructure/openbao/policies/eso-read.hcl

# Role: wer bekommt die Policy?
bao write auth/kubernetes/role/eso \
  bound_service_account_names=eso \
  bound_service_account_namespaces=external-secrets \
  policies=eso-read \
  ttl=1h \
  max_ttl=24h
```

Die drei Bausteine der Anmeldung:

| Baustein | Frage | Hier |
| -------- | ----- | ---- |
| Auth Method `kubernetes` | Wie weist sich ein Pod aus? | Mit dem Token seines ServiceAccounts. OpenBao lässt ihn per TokenReview vom API-Server prüfen. |
| Policy `eso-read` | Was darf er? | `read` auf `secret/data/*`, `read`/`list` auf `secret/metadata/*` |
| Role `eso` | Wer bekommt welche Policy? | ServiceAccount `eso` im Namespace `external-secrets` → `eso-read`, Token 1 h gültig |

Hinweise:
- `kubernetes_host` ist die interne Adresse des API-Servers. CA-Zertifikat und eigener Token kommen
  automatisch aus dem Pod (`/var/run/secrets/kubernetes.io/serviceaccount/`). Das Recht für die
  TokenReview (`system:auth-delegator`) legt das Helm-Chart als ClusterRoleBinding an.
- Jede Datei `policies/<name>.hcl` wird zur Policy `<name>`. Eine neue Policy ist also nur eine neue
  Datei plus `make openbao-configure`.
- **Die Pfad-Falle bei KV v2:** Im CLI heißt der Pfad `secret/yelb/db`, intern liegen die Daten
  unter `secret/data/yelb/db` und die Metadaten unter `secret/metadata/yelb/db`. In Policies
  gilt der interne Pfad.

### 5. Werte einspielen (`seed`)

Das Skript liest [seed.conf](seed.conf), fasst alle Zeilen eines Pfads zu einem Secret zusammen und
schreibt es mit `bao kv put`. Werte der Form `gopass:<pfad>` liest es aus gopass. Die Werte gehen per
stdin an `bao`, damit sie nicht in der Prozessliste auftauchen.

```text
# <kv-pfad>  <schlüssel>  <wert>
yelb/db      database     yelbdatabase
yelb/db      username     postgres
yelb/db      password     gopass:homelab/apps/yelb/db-password
```

entspricht

```bash
bao kv put secret/yelb/db database=yelbdatabase username=postgres \
  password="$(gopass show -o homelab/apps/yelb/db-password)"
```

Jeder Lauf legt bei KV v2 eine neue Version an. Ältere Versionen bleiben abrufbar
(`bao kv get -version=1 secret/yelb/db`).

### Test ohne ESO

So prüft man die Anmeldung genau so, wie ESO sie macht:

```bash
bao write auth/kubernetes/login role=eso \
  jwt="$(kubectl create token eso -n external-secrets)"
# token_policies ["default" "eso-read"]

BAO_TOKEN=<token-von-oben> bao kv get secret/yelb/db      # klappt
BAO_TOKEN=<token-von-oben> bao kv put secret/yelb/db x=y  # permission denied
```

## gopass-Struktur

| Pfad | Inhalt | Lebensdauer |
| ---- | ------ | ----------- |
| `homelab/openbao/kubeone/init` | JSON aus `bao operator init`: `unseal_keys_b64`, `root_token`, ... | pro Cluster, wird beim Neuaufbau überschrieben |
| `homelab/apps/<app>/<name>` | ein Wert je Eintrag (erste Zeile), z. B. `homelab/apps/yelb/db-password` | dauerhaft, die eigentliche Quelle |

Neuen Wert anlegen:

```bash
gopass generate homelab/apps/<app>/<name> 24
```

Vorhandenen Wert setzen:

```bash
gopass insert -f homelab/apps/<app>/<name>
```

## Ein Secret für eine App bereitstellen

Am Beispiel yelb (PostgreSQL), siehe [apps/yelb/db/external-secret.yaml](../../apps/yelb/db/external-secret.yaml).

1. **Wert in gopass anlegen**

   ```bash
   gopass generate homelab/apps/yelb/db-password 24
   ```

2. **In [seed.conf](seed.conf) eintragen und einspielen**

   ```text
   yelb/db  database  yelbdatabase
   yelb/db  username  postgres
   yelb/db  password  gopass:homelab/apps/yelb/db-password
   ```

   ```bash
   make openbao-seed
   ```

3. **ExternalSecret neben die App legen** und in deren `kustomization.yaml` aufnehmen

   ```yaml
   apiVersion: external-secrets.io/v1
   kind: ExternalSecret
   metadata:
     name: yelb-db-secret
     namespace: yelb
     annotations:
       # vor dem Rest der App anlegen, damit der Pod das Secret beim Start vorfindet
       argocd.argoproj.io/sync-wave: "-1"
   spec:
     refreshInterval: 1h
     secretStoreRef:
       kind: ClusterSecretStore
       name: openbao
     target:
       name: yelb-db-secret       # gleicher Name wie das bisherige Secret
       template:
         type: Opaque
         metadata:
           labels:
             app.kubernetes.io/name: yelb
             app.kubernetes.io/component: db
             app: yelb
     dataFrom:
       - extract:
           key: yelb/db           # alle Felder aus secret/yelb/db
   ```

4. **Committen und pushen.** Argo CD legt das ExternalSecret an, ESO erzeugt das Secret.

   ```bash
   kubectl get externalsecret,secret -n yelb
   ```

   Erwartet: `SecretSynced`, `READY True`.

Vorher prüfen: **Liest die App den Wert wirklich aus dem Secret?** Das yelb-Image
`mreferre/yelb-appserver:0.7` hat das Datenbank-Passwort fest im Code und
ignoriert das Secret. Deshalb steht in gopass für yelb genau dieser öffentliche Standardwert aus dem
yelb-Projekt (`yelb-appserver/modules/restaurantsdbread.rb`). Mehr zu
`data` vs. `dataFrom`, Refresh und Fehlerbildern: [README External Secrets](../external-secrets/README.md).

## Betrieb

| Situation | Was tun |
| --------- | ------- |
| Cluster gestoppt und wieder gestartet (`vagrant halt` / `vagrant up`) | `make openbao-unseal`. Die Daten liegen auf dem PVC, kein neues `init`. |
| Cluster komplett neu gebaut (`vagrant destroy`) | `make cluster` bzw. `make openbao`: neuer Tresor, neue Keys in gopass, Werte aus gopass eingespielt |
| Wert in gopass geändert | `make openbao-seed`, dann ESO sofort abgleichen lassen (siehe unten) |
| Neue Policy oder geänderte Role | Datei unter `policies/` bzw. Skript anpassen, `make openbao-configure` |
| Chart-Update | `targetRevision` in [openbao.yaml](../argocd-apps/openbao.yaml) erhöhen. Das StatefulSet nutzt `updateStrategyType: OnDelete`: Den Pod danach selbst löschen und neu entsperren. |

ESO sofort abgleichen lassen, statt auf `refreshInterval` zu warten:

```bash
kubectl annotate externalsecret <name> -n <namespace> force-sync="$(date +%s)" --overwrite
```

**Datenbank-Passwörter haben zwei Orte:** Ein Postgres-Image übernimmt `POSTGRES_PASSWORD` nur beim
allerersten Start mit leerem Datenverzeichnis. Ändert sich der Wert später, aktualisiert ESO zwar das
Secret, das Passwort in der Datenbank bleibt aber das alte. Dann zusätzlich in der Datenbank ändern:

```bash
kubectl exec -n yelb yelb-db-0 -- psql -U postgres -c "ALTER USER postgres PASSWORD '<neues-passwort>';"
```

## Fehlersuche

| Symptom | Ursache | Lösung |
| ------- | ------- | ------ |
| `503 no available server` auf `https://bao.htdom.lan` | OpenBao versiegelt, Pod nicht Ready. Traefik schickt nur an Endpoints mit `serving: true`. | `make openbao-unseal` |
| Pod `0/1`, Events `Readiness probe failed` mit `Sealed true` | gewollt, solange OpenBao versiegelt ist | `make openbao-unseal` |
| root-app bleibt bei Wave 20 stehen | OpenBao versiegelt, Application `openbao` ist `Progressing` | `make openbao-unseal` |
| `Unseal Progress` bleibt bei `x/3` | Keys stammen von einem anderen Tresor (alter gopass-Eintrag) | Keys prüfen; nach einem Neuaufbau ohne `init` ist der Tresor leer und braucht `make openbao-init` |
| `permission denied` beim Lesen mit ESO-Token | Policy-Pfad ohne `data/` oder falscher Mount | Policy mit `secret/data/*` schreiben, `make openbao-configure` |
| Login: `service account name not authorized` | ServiceAccount oder Namespace passen nicht zur Role | `bao read auth/kubernetes/role/eso` mit dem ServiceAccount vergleichen |
| `Error loading CA File` im lokalen CLI | `k8s-root-ca.crt` fehlt oder ist leer | `make export-ca-certs` |
| App bekommt keine Verbindung, Secret ist aber `SecretSynced` | App liest den Wert nicht aus dem Secret, oder Datenbank hat noch das alte Passwort | Logs der App und der Datenbank prüfen, siehe [Betrieb](#betrieb) |

Nützliche Befehle:

```bash
make openbao-status
kubectl get pods,pvc,ingress -n openbao
kubectl logs -n openbao openbao-0
bao secrets list
bao auth list
bao policy read eso-read
bao read auth/kubernetes/role/eso
bao kv get secret/yelb/db
```

## Sicherheit

- **Root-Token:** unbegrenzt gültig und mit allen Rechten. Er liegt nur in gopass. Das Skript nutzt
  ihn als Umgebungsvariable und schreibt ihn nirgends hin. Nach einem manuellen `bao login` speichert
  der Token-Helper ihn im Klartext in einer Datei im Home-Verzeichnis. Das ist für ein kurzlebiges
  Homelab-OpenBao vertretbar.
- **Unseal-Keys:** Beim Entsperren stehen sie kurz in der Prozessliste des Laptops (Argument von
  `kubectl exec`). Für ein Homelab in Ordnung.
- **TLS:** Endet an Traefik (Zertifikat von `k8s-sub-ca`). Zwischen Traefik bzw. ESO und OpenBao
  läuft HTTP im Cluster-Netz, das Cilium per WireGuard zwischen den Nodes verschlüsselt.
- **Keine Geheimnisse in Git:** [seed.conf](seed.conf) enthält nur Nicht-Geheimes und gopass-Pfade.
  Die sops-Dateien unter `secrets/` werden für Apps, die auf ESO umgestellt sind, nicht mehr gebraucht.
