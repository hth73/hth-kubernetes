# Headlamp Kubernetes UI

<p>
  <img src="../../images/headlamp_dashboard.jpg" width="50%" height="50%" />
</p>

---

* [Headlamp Kubernetes UI](https://headlamp.dev/)

---

[Back to home](../../README.md)

---

## Description

Headlamp is a web-based Kubernetes headlamp for inspecting and managing Kubernetes resources through a graphical interface.

## Features

- Web-based Kubernetes management UI
- Resource inspection and YAML editing
- Pod logs and terminal access where supported by the container image
- TLS encryption via cert-manager
- Ingress access through Traefik
- RBAC-based access control

## Architecture

- **Namespace:** `headlamp`
- **Application:** Headlamp `v0.45.0`
- **Service:** `headlamp` (port 80 → container port 4466)
- **Ingress:** `headlamp.htdom.lan`
- **TLS:** cert-manager with `htdom-sub-ca`
- **RBAC:** Custom cluster-wide editor role and namespace-specific developer bindings

## Access

Open Headlamp in your browser:

[https://headlamp.htdom.lan](https://headlamp.htdom.lan)

A Kubernetes ServiceAccount token is used for authentication in the current lab setup.

## RBAC

- **DevOps:** Cluster-wide read and selected write permissions through `headlamp-cluster-editor`.
- **Developers:** The built-in `edit` ClusterRole bound within selected namespaces (`petclinic`, `podinfo`, `todo`, and `yelb`).

The effective permissions depend on the active Kubernetes identity and its RBAC bindings.

## Deployment

Deploy the manifests using Kustomize:

```bash
kubectl apply -k infrastructure/headlamp
```

Check the deployment:

```bash
kubectl get pods,svc,ingress -n headlamp
kubectl get certificate -n headlamp
kubectl auth can-i patch deployments \
  --all-namespaces \
  --as=system:serviceaccount:headlamp:headlamp
```

Create Access Token for the headlamp and developer Serviceaccount

```bash
# Create a new admin access token for the Headlamp UI
kubectl create token headlamp -n headlamp

# A permanent admin access token is created via headlamp-token.yaml
kubectl -n headlamp get secret headlamp-token -o jsonpath='{.data.token}' | base64 --decode

# Store permanent admin access token in gopass
kubectl -n headlamp get secret headlamp-token -o jsonpath='{.data.token}' | base64 --decode | gopass insert privat/homelab/headlamp/token --force

# Use gopass to retrieve the token for the Headlamp UI logging.
gopass show -o privat/homelab/headlamp/token
gopass show -o -c privat/homelab/headlamp/token
gopass show --password --clip privat/homelab/headlamp/token

# Create new read access token for the headlamp
kubectl create token developer -n todo
```

## Notes

- Headlamp complements `kubectl` and `k9s` with a graphical interface.
- Changes made directly in Headlamp are not automatically committed to Git. Update the manifests in `hth-kubernetes` to preserve tested changes.
- Containers without a shell cannot provide an interactive shell through the normal terminal feature. Use an appropriate debugging method when necessary.
