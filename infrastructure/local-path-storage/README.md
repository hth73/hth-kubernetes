# local-path-storage – Default-StorageClass

<img src="https://img.shields.io/badge/Kubernetes-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/Kustomize-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" />

---

* [Rancher local-path-provisioner](https://github.com/rancher/local-path-provisioner)

---

[Back to home](../../README.md)

---

## Übersicht

Der **local-path-provisioner** legt für jeden `PersistentVolumeClaim` automatisch ein Verzeichnis auf
dem Node an, auf dem der Pod läuft, und bindet es als `PersistentVolume` ein. Das ist die einfachste
Form von dynamischem Storage ohne externes Storage-System.

| Eigenschaft | Wert |
| ----------- | ---- |
| Version | `v0.0.31` (gepinnt) |
| StorageClass | `local-path` (Default-StorageClass) |
| Namespace | `local-path-storage` |
| Ablage auf dem Node | Standard des Upstream-Manifests (`/opt/local-path-provisioner`) |
| Zugriffsmodus | `ReadWriteOnce`, Volume ist an den Node gebunden |

## Dateien

| Datei | Inhalt |
| ----- | ------ |
| [kustomization.yaml](kustomization.yaml) | lädt das Upstream-Manifest `v0.0.31` von GitHub und wendet den Patch an |
| [storageclass-default.yaml](storageclass-default.yaml) | Patch: Annotation `storageclass.kubernetes.io/is-default-class: "true"` |

## Installation

Im Repository-Root (Teil von `make k3s` und `make k8s`):

```bash
make deploy-local-path-storage
# entspricht: kubectl apply -k ./infrastructure/local-path-storage
```

## Prüfen

```bash
kubectl get storageclass
# NAME                   PROVISIONER             ...
# local-path (default)   rancher.io/local-path   ...

kubectl get pods -n local-path-storage
kubectl get pvc -A
```

Test-PVC:

```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: local-path-test
  namespace: default
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 128Mi
EOF
kubectl get pvc local-path-test   # bleibt "Pending", bis ein Pod den PVC nutzt (WaitForFirstConsumer)
kubectl delete pvc local-path-test
```

## Hinweise

- Die Daten liegen nur auf **einem** Node. Fällt der Node aus oder wird die VM neu aufgebaut, sind die
  Daten weg. Für Daten, die bleiben sollen, gibt es den [TrueNAS iSCSI Storage](../iscsi-storage/README.md).
- Der Pod wird nach dem ersten Start an den Node seines Volumes gebunden.
- Vor einem Update das aktuelle Release auf GitHub prüfen und die Version in
  [kustomization.yaml](kustomization.yaml) anpassen.
