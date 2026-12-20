# External Secrets Operator – Secrets aus OpenBao

<img src="https://img.shields.io/badge/External%20Secrets-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/OpenBao-4A4A55?style=flat&logo=vault&labelColor=ffffff&logoColor=4A4A55" /> <img src="https://img.shields.io/badge/Argo%20CD-EF7B4D?style=flat&logo=argo&labelColor=ffffff&logoColor=EF7B4D" />

---

* [External Secrets Operator Dokumentation](https://external-secrets.io/)
* [Provider HashiCorp Vault](https://external-secrets.io/latest/provider/hashicorp-vault/) (gilt auch für OpenBao)
* Aufbau und Konfiguration von OpenBao: [README OpenBao](../openbao/README.md)

---

[Back to home](../../README.md)

---

## Übersicht

Der External Secrets Operator (ESO) holt Werte aus einem externen Secret-Speicher und legt daraus
normale Kubernetes-Secrets an. Die Apps merken davon nichts: Sie lesen ihr Secret wie bisher.

```text
ExternalSecret (im Namespace der App)
   │  "hole secret/yelb/db aus dem Store openbao, lege Secret yelb-db-secret an"
   ▼
ESO-Controller ──(ServiceAccount eso)──▶ OpenBao auth/kubernetes (Role eso)
   │                                        │ Token mit Policy eso-read
   │◀───────────── secret/data/yelb/db ─────┘
   ▼
Secret yelb/yelb-db-secret  ──▶  Pod
```

ESO gleicht regelmäßig ab (`refreshInterval`). Ändert sich der Wert in OpenBao, aktualisiert ESO
das Kubernetes-Secret, ohne dass jemand Git oder den Cluster anfasst.

## Dateien

| Datei | Inhalt |
| ----- | ------ |
| [../argocd-apps/external-secrets.yaml](../argocd-apps/external-secrets.yaml) | Application, Wave `30`: Helm-Chart `external-secrets` `3.0.0` (Controller, Webhook, cert-controller, CRDs) |
| [../argocd-apps/external-secrets-config.yaml](../argocd-apps/external-secrets-config.yaml) | Application, Wave `40`: Inhalt von [config/](config/) |
| [config/serviceaccount.yaml](config/serviceaccount.yaml) | ServiceAccount `eso`, mit dem sich ESO bei OpenBao anmeldet |
| [config/cluster-secret-store.yaml](config/cluster-secret-store.yaml) | ClusterSecretStore `openbao` |
| [config/kustomization.yaml](config/kustomization.yaml) | fasst beide zusammen |

## Installation über Argo CD

Zwei Applications, nach demselben Muster wie `metallb` / `metallb-config`:

| Wave | Application | Warum getrennt |
| ---- | ----------- | -------------- |
| 30 | `external-secrets` | Installiert die CRDs. Sie müssen existieren, bevor ein `ClusterSecretStore` angelegt werden kann. |
| 40 | `external-secrets-config` | ServiceAccount und ClusterSecretStore. Braucht die CRDs aus Wave 30 und ein entsperrtes, konfiguriertes OpenBao. |

Besonderheiten der Application `external-secrets`:

- **`ServerSideApply=true`:** Die CRDs von ESO sind sehr groß. Ohne Server-Side Apply scheitert der
  Sync an der Größenbegrenzung der Annotation `last-applied-configuration`.
- **`ignoreDifferences` + `RespectIgnoreDifferences=true`:** Der cert-controller von ESO erzeugt
  ein eigenes Zertifikat für den Webhook und trägt es zur Laufzeit als `caBundle` in die beiden
  `ValidatingWebhookConfiguration` ein. Ohne die Ausnahme sähe Argo CD das als Abweichung von Git,
  und `selfHeal` würde das Feld immer wieder löschen.

Besonderheit von `external-secrets-config`: `SkipDryRunOnMissingResource=true` als Sicherheitsnetz,
falls die CRDs beim Dry-Run noch fehlen.

## ClusterSecretStore `openbao`

Ein **SecretStore** beschreibt, *wo* die Secrets liegen und *wie* sich ESO dort anmeldet. Die
Variante **Cluster**SecretStore gilt für alle Namespaces, damit nicht jede App ihre eigene Verbindung
definieren muss.

| Feld | Wert | Bedeutung |
| ---- | ---- | --------- |
| `spec.provider.vault` | – | OpenBao ist API-kompatibel zu Vault, daher der Provider `vault` |
| `server` | `http://openbao.openbao.svc:8200` | interne Service-Adresse, nicht über Traefik |
| `path` | `secret` | Mount der KV-Engine |
| `version` | `v2` | KV v2: ESO ergänzt `data/` im Pfad selbst |
| `auth.kubernetes.mountPath` | `kubernetes` | Pfad der Auth Method in OpenBao |
| `auth.kubernetes.role` | `eso` | Role in OpenBao |
| `auth.kubernetes.serviceAccountRef` | `eso` in `external-secrets` | ESO holt sich für diesen ServiceAccount über die TokenRequest-API einen kurzlebigen Token. Beim ClusterSecretStore muss der Namespace angegeben werden. |

Prüfen:

```bash
kubectl get clustersecretstore openbao
```

Erwartet: `STATUS Valid`, `READY True`. `CAPABILITIES ReadWrite` beschreibt nur, was der Provider
grundsätzlich kann (Lesen per `ExternalSecret`, Schreiben per `PushSecret`). Was wirklich erlaubt ist,
entscheidet die Policy `eso-read` in OpenBao, und die erlaubt nur Lesen.

## ExternalSecret schreiben

Ein `ExternalSecret` liegt **im Namespace der App** und gehört zu deren Manifesten.

### Einzelne Felder: `data`

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: test-secret
  namespace: podinfo
spec:
  refreshInterval: 1m
  secretStoreRef:
    kind: ClusterSecretStore
    name: openbao
  target:
    name: test-secret           # Name des Kubernetes-Secrets
  data:
    - secretKey: hallo          # Schlüssel im Kubernetes-Secret
      remoteRef:
        key: test               # secret/test in OpenBao (ohne "secret/" und ohne "data/")
        property: hallo         # Feld im OpenBao-Secret
```

```text
OpenBao  secret/test  { hallo: welt }
                 │            │
        remoteRef.key   remoteRef.property
                              ▼
Kubernetes  Secret podinfo/test-secret  { hallo: welt }
                              ▲
                          secretKey
```

### Alle Felder: `dataFrom.extract`

```yaml
  dataFrom:
    - extract:
        key: yelb/db            # alle Felder aus secret/yelb/db
```

Die Feldnamen in OpenBao werden direkt zu den Schlüsseln im Kubernetes-Secret. Beispiel aus dem
Repo: [apps/yelb/db/external-secret.yaml](../../apps/yelb/db/external-secret.yaml).

### Weitere Felder

| Feld | Zweck |
| ---- | ----- |
| `target.template.type`, `target.template.metadata.labels` | Typ und Labels des erzeugten Secrets, z. B. um ein bisheriges Secret 1:1 nachzubilden |
| `target.creationPolicy` | Standard `Owner`: Das Secret bekommt das ExternalSecret als Besitzer (ownerReference). Wird das ExternalSecret gelöscht, löscht Kubernetes auch das Secret. |
| `target.deletionPolicy` | Standard `Retain`: Verschwindet der Wert in OpenBao, bleibt das Kubernetes-Secret mit dem letzten Stand erhalten |
| `refreshInterval` | Abgleich-Intervall. Zum Testen `1m`, sonst `1h` |
| Annotation `argocd.argoproj.io/sync-wave: "-1"` | Argo CD legt das ExternalSecret vor dem Rest der App an und wartet, bis es healthy ist (eingebauter Health-Check). So findet der Pod sein Secret beim Start vor. |

## Betrieb

Sofort abgleichen, statt auf `refreshInterval` zu warten:

```bash
kubectl annotate externalsecret <name> -n <namespace> force-sync="$(date +%s)" --overwrite
```

Zustand prüfen:

```bash
kubectl get externalsecret -A
kubectl describe externalsecret <name> -n <namespace>
kubectl logs -n external-secrets deploy/external-secrets
```

**Umgebungsvariablen vs. Dateien:** Ein Pod liest Umgebungsvariablen aus einem Secret nur beim
Start. Nach einer Änderung muss der Pod neu starten (`kubectl rollout restart`). Als Volume
eingebundene Secrets aktualisiert Kubernetes nach kurzer Verzögerung von selbst.

## Fehlersuche

| Symptom | Ursache | Lösung |
| ------- | ------- | ------ |
| ClusterSecretStore `InvalidProviderConfig` / nicht `Valid` | OpenBao versiegelt, nicht konfiguriert oder Role passt nicht | `make openbao-status`, `make openbao-configure` |
| ExternalSecret `SecretSyncedError`, Event `permission denied` | Policy erlaubt den Pfad nicht | Policy und Pfad vergleichen, `data/` beachten |
| ExternalSecret `SecretSyncedError`, Event `secret not found` | Pfad oder Feld existiert nicht in OpenBao | `bao kv get secret/<pfad>`, ggf. `make openbao-seed` |
| Argo CD: App `external-secrets` springt zwischen Synced und OutOfSync | `caBundle` der Webhooks wird verglichen | `ignoreDifferences` und `RespectIgnoreDifferences=true` prüfen |
| Secret ist `SecretSynced`, App kann sich trotzdem nicht anmelden | App liest den Wert nicht aus dem Secret (z. B. yelb-appserver) oder Datenbank hat das alte Passwort | siehe [README OpenBao, Betrieb](../openbao/README.md#betrieb) |
