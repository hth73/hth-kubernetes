# Monitoring mit Dash0 und OpenTelemetry

<img src="https://img.shields.io/badge/Kubernetes-326CE5?style=flat&logo=kubernetes&labelColor=ffffff&logoColor=326CE5" /> <img src="https://img.shields.io/badge/OpenTelemetry-425CC7?style=flat&logo=opentelemetry&labelColor=ffffff&logoColor=425CC7" /> <img src="https://img.shields.io/badge/Dash0-111111?style=flat&labelColor=ffffff" />

---

[Back to home](../../README.md)

---

### Inhaltsverzeichnis

* [Beschreibung](#beschreibung)
* [Dateien im Repository](#dateien-im-repository)
* [Installation und Einrichtung](#installation-und-einrichtung)
* [Monitoring pro Namespace aktivieren](#monitoring-pro-namespace-aktivieren)
* [Zusammenspiel mit dem restlichen Cluster](#zusammenspiel-mit-dem-restlichen-cluster)
* [Schaubild: Datenfluss im Cluster](#schaubild-datenfluss-im-cluster)
* [Vergleich mit Prometheus, Loki und Grafana](#vergleich-mit-prometheus-loki-und-grafana)
* [Fünf Grundprinzipien](#fünf-grundprinzipien)
* [Der Java-Agent im App-Pod](#der-java-agent-im-app-pod)
* [Wie der Collector die Logs einsammelt](#wie-der-collector-die-logs-einsammelt)
* [Welche Metriken der Kubelet liefert](#welche-metriken-der-kubelet-liefert)
* [Der OpenTelemetry Collector im DaemonSet](#der-opentelemetry-collector-im-daemonset)
* [Der Cluster-Metrics-Collector](#der-cluster-metrics-collector)
* [Die Rolle des Dash0 Operators](#die-rolle-des-dash0-operators)
* [OTLP: wie die Daten zu Dash0 kommen](#otlp-wie-die-daten-zu-dash0-kommen)
* [Wie Dash0 die Daten speichert](#wie-dash0-die-daten-speichert)
* [Ansichten in der Dash0-UI](#ansichten-in-der-dash0-ui)
* [Erkenntnisse aus der Einrichtung](#erkenntnisse-aus-der-einrichtung)
* [Nützliche Befehle](#nützliche-befehle)
* [Fehlersuche: Instrumentierung von Petclinic](#fehlersuche-instrumentierung-von-petclinic)
* [Lastgenerator für Petclinic](#lastgenerator-für-petclinic)
* [Anhang: Collector als systemd-Dienst außerhalb des Clusters](#anhang-collector-als-systemd-dienst-außerhalb-des-clusters)
* [Offene Punkte](#offene-punkte)
* [Quellen](#quellen)

---

## Beschreibung

Diese Seite erklärt, wie das Monitoring des Homelab-Clusters `hth-homelab` mit Dash0 funktioniert (Dash0-Projekt `HTDOM`). Installiert ist der Dash0 Kubernetes Operator per Helm im Namespace `dash0-system`. Er betreibt OpenTelemetry Collector im Cluster, die Metriken, Logs, Events und Traces einsammeln und per OTLP an Dash0 schicken.

Ein eigener Prometheus-Server, Loki oder Grafana wird dafür nicht benötigt.

---

## Dateien im Repository

| Datei | Inhalt |
| ----- | ------ |
| [values-tolerations.yaml](values-tolerations.yaml) | Helm-Values: Collector-DaemonSet auch auf dem Control-Plane-Node einplanen |
| [scripts/enable_dash0_monitoring.sh](../../scripts/enable_dash0_monitoring.sh) | legt in allen Namespaces eine `Dash0Monitoring`-Resource an |
| [apps/petclinic/dash0-monitoring.yaml](../../apps/petclinic/dash0-monitoring.yaml) | `Dash0Monitoring` für Petclinic mit Trace-Filter für `/actuator/*` |

Der Operator selbst ist nicht Teil von Argo CD, sondern wird von Hand per Helm installiert.
Token und Endpoints stehen nicht im Repository.

---

## Installation und Einrichtung

### 1. Dash0 vorbereiten

In der Dash0-UI unter **Organization Settings** werden benötigt:

| Wert | Wo in der UI | Variable unten |
| ---- | ------------ | -------------- |
| OTLP/gRPC-Endpoint | Endpoints → OTLP/gRPC | `DASH0_OTLP_ENDPOINT` |
| API-Endpoint | Endpoints → API | `DASH0_API_ENDPOINT` |
| Auth-Token | Auth Tokens | `DASH0_AUTH_TOKEN` |

Das Dataset (hier `HTDOM`) kann im Operator als Ziel angegeben werden.

```bash
# Werte nur in der aktuellen Shell setzen, nicht ins Repo schreiben
export DASH0_OTLP_ENDPOINT="YOUR_OTLP_GRPC_ENDPOINT"
export DASH0_API_ENDPOINT="YOUR_API_ENDPOINT"
export DASH0_AUTH_TOKEN="YOUR_DASH0_AUTH_TOKEN"
```

### 2. Operator installieren

```bash
# ----------------------------------------------------------------
# Namespace und Token-Secret
# ----------------------------------------------------------------
kubectl create namespace dash0-system
kubectl create secret generic dash0-authorization-secret \
  --namespace dash0-system \
  --from-literal=token="${DASH0_AUTH_TOKEN}"

# ----------------------------------------------------------------
# Helm-Chart
# ----------------------------------------------------------------
helm repo add dash0-operator https://dash0hq.github.io/dash0-operator
helm repo update dash0-operator

helm install dash0-operator dash0-operator/dash0-operator \
  --wait \
  --namespace dash0-system \
  --set operator.clusterName=hth-homelab \
  --set operator.dash0Export.enabled=true \
  --set operator.dash0Export.endpoint="${DASH0_OTLP_ENDPOINT}" \
  --set operator.dash0Export.apiEndpoint="${DASH0_API_ENDPOINT}" \
  --set operator.dash0Export.secretRef.name=dash0-authorization-secret \
  --set operator.dash0Export.secretRef.key=token
```

Danach stehen die CRDs des Operators zur Verfügung (`kubectl api-resources | grep dash0`), u. a.
`Dash0Monitoring`, `Dash0OperatorConfiguration`, `Dash0SyntheticCheck`, `Dash0View`,
`Dash0SpamFilter`, `Dash0NotificationChannel`.

### 3. Collector auch auf dem Control-Plane-Node

Ohne Toleration läuft das Collector-DaemonSet nur auf den beiden Workern, und Logs und Node-Metriken
von `flatcar-master1` fehlen. [values-tolerations.yaml](values-tolerations.yaml):

```yaml
operator:
  collectors:
    daemonSetTolerations:
      - key: "node-role.kubernetes.io/control-plane"
        operator: "Exists"
        effect: "NoSchedule"
```

```bash
helm upgrade dash0-operator dash0-operator/dash0-operator \
  --namespace dash0-system --reuse-values \
  -f infrastructure/dash0/values-tolerations.yaml

kubectl get ds -n dash0-system          # DESIRED 3
```

### 4. Python- und Ruby-Instrumentation

Beide sind im Chart standardmäßig aktiv. Explizit setzen:

```bash
helm show values dash0-operator/dash0-operator | grep -i -B2 -A2 -E "python|ruby"

helm upgrade dash0-operator dash0-operator/dash0-operator \
  --namespace dash0-system --reuse-values \
  --set operator.instrumentation.enablePythonAutoInstrumentation=true \
  --set operator.instrumentation.enableRubyAutoInstrumentation=true
```

---

## Monitoring pro Namespace aktivieren

Der Operator tut nichts, solange in einem Namespace keine `Dash0Monitoring`-Resource liegt.

**Petclinic** hat eine eigene Resource mit Trace-Filter
([apps/petclinic/dash0-monitoring.yaml](../../apps/petclinic/dash0-monitoring.yaml)):

```bash
kubectl apply -f apps/petclinic/dash0-monitoring.yaml
kubectl get dash0monitoring -n petclinic
# NAME               INSTRUMENT WORKLOADS   COLLECT LOGS   PROMETHEUS SCRAPING   AVAILABLE
# dash0-monitoring   all                    true           true                  True

# StatefulSet neu starten, damit der Webhook greift
kubectl rollout restart statefulset/petclinic -n petclinic
kubectl rollout status statefulset/petclinic -n petclinic
```

**Alle übrigen Namespaces** aktiviert [scripts/enable_dash0_monitoring.sh](../../scripts/enable_dash0_monitoring.sh):

```bash
cd ~/repo-privat/github/hth-kubernetes
bash scripts/enable_dash0_monitoring.sh
```

Das Skript

- überspringt `dash0-system` (den Operator selbst),
- überspringt Namespaces, in denen schon eine `Dash0Monitoring` existiert (z. B. `petclinic`),
- setzt für `kube-system`, `kube-public`, `kube-node-lease` `instrumentWorkloads.mode: none`
  (dort ist keine Instrumentierung erlaubt),
- aktiviert sonst `mode: all`, Logs, Events und Prometheus-Scraping.

Neue Namespaces (z. B. nach einem neuen Argo-CD-Sync) erfordern einen erneuten Lauf.

---

## Zusammenspiel mit dem restlichen Cluster

| Komponente | Bezug zu Dash0 |
| ---------- | -------------- |
| [Cilium](../cilium/README.md) | Die App sendet per OTLP an `$(DASH0_NODE_IP):40318`, also an den hostPort des Collectors auf demselben Node; der Verkehr verlässt den Node nicht. Der Export zu Dash0 geht über `enp0s3` (NAT) ins Internet, maskiert von Cilium. |
| [CoreDNS / node-local-dns](../coredns/README.md) | `node-local-dns` hat Scrape-Annotationen (Port `9253`). CoreDNS wurde per Patch annotiert (Port `9153`), damit seine Metriken in Dash0 ankommen. |
| [MetalLB](../metallb/README.md) | Prometheus-Scraping in `metallb-system` ist abgeschaltet (siehe Erkenntnisse). |
| [Traefik](../traefik/README.md) | Go-Anwendung: Logs und Metriken, keine Traces. Die Petclinic-Requests im Trace beginnen erst im Petclinic-Pod. |
| [Argo CD](../argocd/README.md) | Verwaltet die Apps, aber nicht den Operator. Die `Dash0Monitoring` für Petclinic liegt im App-Verzeichnis, ist aber noch nicht in dessen `kustomization.yaml` eingetragen (siehe Offene Punkte). Dashboards und Check-Rules könnte der Operator per `PersesDashboard`/`PrometheusRule` aus dem Repo nach Dash0 synchronisieren. |
| [cert-manager](../cert-manager/README.md) | Die Lasttests gehen gegen `https://petclinic.htdom.lan`; das Zertifikat stammt von der eigenen Sub-CA, darum `curl -k`. |
| Petclinic | Muss als JVM-Image laufen, nicht als GraalVM Native Image, sonst entstehen keine Traces ([apps/petclinic](../../apps/petclinic/README.md)). |

---

## Schaubild: Datenfluss im Cluster

```mermaid
flowchart LR
  subgraph cluster["Kubernetes-Cluster hth-homelab"]
    subgraph node["Worker-Node (läuft auf jedem Node)"]
      app["Petclinic-Pod<br/>App + Java-Agent"]
      pods["Andere Pods<br/>schreiben Logs"]
      kubelet["Kubelet<br/>Node-/Pod-Metriken"]
      col["Collector (DaemonSet)<br/>OTLP empfangen<br/>Log-Dateien lesen<br/>Kubelet abfragen<br/>Prometheus scrapen"]
      app -->|"OTLP :40318"| col
      pods -->|"/var/log/pods"| col
      kubelet -->|"/stats/summary"| col
    end
    cm["Cluster-Metrics-Collector<br/>liest Kubernetes-API"]
    op["Dash0 Operator<br/>Webhook und Konfiguration"]
    op -.->|"konfiguriert"| col
    op -.->|"konfiguriert"| cm
    op -.->|"instrumentiert"| app
  end
  subgraph dash0["Dash0 (SaaS)"]
    ingest["Ingest<br/>OTLP-Endpoint"] --> store["Speicher<br/>alle Signale"] --> ui["Dash0-UI<br/>Auswertung"]
  end
  col -->|"OTLP/gRPC + TLS + Token"| ingest
  cm -->|"OTLP/gRPC + TLS + Token"| ingest
```

Durchgezogene Pfeile sind Datenfluss, gestrichelte Pfeile sind Steuerung. Durch den Operator selbst fließen keine Daten.

---

## Vergleich mit Prometheus, Loki und Grafana

| Bekannt aus dem Prometheus/Loki-Stack | Entsprechung mit Dash0 |
|---|---|
| node-exporter auf jedem Server | Collector-DaemonSet fragt den Kubelet nach Node- und Pod-Metriken |
| kube-state-metrics | Cluster-Metrics-Collector liest Deployments, Pods, Restarts usw. aus der Kubernetes-API |
| Prometheus scrapt `/metrics` | Collector scrapt Pods mit `prometheus.io/scrape`-Annotation |
| promtail / Grafana Alloy liest Logs | Collector liest die Log-Dateien unter `/var/log/pods` des Nodes |
| Prometheus-TSDB + Loki (+ Tempo) | Dash0-Backend, ein gemeinsamer Speicher für alle Signale |
| Grafana | Dash0-UI |
| `prometheus.yml`, promtail-Konfiguration | Dash0 Operator erzeugt die Collector-Konfiguration aus `Dash0Monitoring`-Resourcen |

---

## Fünf Grundprinzipien

**1. Ein Agent für alles.** Der OpenTelemetry Collector ersetzt node-exporter, Prometheus und promtail in einem Prozess. Er hat Receiver für verschiedene Quellen (Kubelet, Log-Dateien, Prometheus-Endpoints, OTLP) und Exporter für das Ziel. Grafana Alloy ist selbst eine Variante des OpenTelemetry Collectors.

**2. Push statt Pull zum Backend.** Lokal sammelt der Collector teils per Pull ein, so wie Prometheus scrapt. Zu Dash0 schickt er alles aktiv per OTLP. Der Cluster baut nur ausgehende Verbindungen auf, authentifiziert mit dem Dash0-Token. Eine Portfreigabe im Router ist nicht nötig.

**3. Traces sind die neue Datenart.** Metriken sagen „wie viel“, Logs sagen „was ist passiert“. Ein Trace zeigt den Weg eines einzelnen Requests durch die App: Er kommt an `/owners` an, ruft den Controller auf, der macht SQL-Abfragen, Antwort nach 230 ms. Jeder Schritt ist ein Span mit Start, Dauer und Attributen. Das muss in der App gemessen werden, dafür ist der Java-Agent da.

**4. Der Operator ist nur der Verwalter.** Er beobachtet die `Dash0Monitoring`-Resourcen und baut daraus die Collector-Konfiguration. Über einen Webhook hängt er beim Pod-Start den Agent ein und setzt `OTEL_EXPORTER_OTLP_ENDPOINT` auf den Collector des eigenen Nodes.

**5. Alles hängt über Attribute zusammen.** Jede Metrik, jede Logzeile und jeder Span trägt dieselben Kubernetes-Attribute (`k8s.cluster.name`, `k8s.node.name`, `k8s.namespace.name`, `k8s.pod.name`). App-Logs tragen zusätzlich die Trace-ID. Darum kann Dash0 von einem langsamen Request direkt zu dessen Logs und zur CPU-Kurve des Pods springen.

---

## Der Java-Agent im App-Pod

Der Java-Agent ist der OpenTelemetry Java Agent, eine JAR-Datei, die beim Start in die JVM geladen wird. Der Dash0-Injector hängt ihn per `-javaagent:...` über `JAVA_TOOL_OPTIONS` ein. Die Datei liegt im Image-Volume unter `/__otel_auto_instrumentation`.

**Klassen beim Laden verändern.** Über die Instrumentation-API bearbeitet der Agent den Bytecode bekannter Bibliotheken, bevor sie benutzt werden: Tomcat, Spring MVC, JDBC, HTTP-Clients, Logback. Dort baut er eine Zeitmessung ein. Der Code der App selbst bleibt unverändert.

**Spans und Traces erzeugen.** Jede Messung wird ein Span. Weil der Agent sich im Thread-Kontext merkt, welcher Span aktiv ist, hängen die Spans eines Requests als Baum zusammen:

```
GET /owners                    Tomcat/Spring MVC   230 ms
├── OwnerController.processFindForm               225 ms
│   ├── SELECT owners          JDBC                 12 ms
│   └── SELECT pets            JDBC                  8 ms
└── render owners/ownersList   Thymeleaf           190 ms
```

Ruft eine App eine andere per HTTP auf, schreibt der Agent die Trace-ID in den `traceparent`-Header, und die Gegenseite setzt den Trace fort.

**Metriken und Logs.** Ohne Konfiguration in der App liefert der Agent JVM-Metriken (Heap, GC, Threads, CPU) und HTTP-Metriken pro Route und Statuscode, vergleichbar mit Spring Actuator plus Prometheus-Endpoint. Logzeilen, die während eines Requests geschrieben werden, bekommen die Trace-ID.

**Versand.** Die Daten werden gebündelt alle paar Sekunden per OTLP an `OTEL_EXPORTER_OTLP_ENDPOINT` geschickt, also an den Collector auf demselben Node (Port 40318), mit Resource-Attributen wie `service.name=petclinic`.

**Kosten.** Längerer Start, im Betrieb einige Prozent CPU und etwas zusätzlicher Heap.

**Wichtig:** In einem GraalVM Native Image funktioniert das nicht. Dort ist der Bytecode schon zur Build-Zeit in Maschinencode übersetzt, es gibt keine JVM und keine Klassen, die beim Laden verändert werden könnten.

---

## Wie der Collector die Logs einsammelt

**Die Runtime schreibt Dateien.** Alles, was ein Container auf stdout oder stderr ausgibt, schreibt containerd auf dem Node in eine Datei:

```
/var/log/pods/<namespace>_<pod>_<pod-uid>/<container>/<restart-nr>.log
```

Jede Zeile hat das CRI-Format: Zeitstempel, Stream (`stdout`/`stderr`), Kennzeichen `F` (vollständig) oder `P` (Teilstück) und die Nachricht. Das ist dieselbe Datei, die `kubectl logs` anzeigt.

**Der Collector liest sie vom Host.** Das DaemonSet mountet `/var/log/pods` per `hostPath`. Jeder Collector sieht nur die Dateien seines Nodes. Der `filelog`-Receiver verhält sich wie `tail -f` über viele Dateien und merkt sich die Leseposition, damit nach einem Neustart nichts doppelt oder verloren geht.

**Zerlegen und anreichern.** Das CRI-Format wird geparst, Teilstücke werden zusammengesetzt. Namespace, Pod und Container stehen im Pfad; über die Kubernetes-API kommen Labels, Node und Besitzer (StatefulSet, Deployment) hinzu. Das entspricht der `kubernetes_sd`-Relabel-Konfiguration bei promtail.

**Der Operator bestimmt, was gelesen wird.** In der Collector-Konfiguration stehen nur die Pfade der Namespaces mit `Dash0Monitoring` und `logCollection.enabled: true`. Eine neue Resource führt zu neuer Konfiguration und einem Neustart der Collector.

**Einschränkung:** Der Collector sieht nur stdout und stderr. Logs, die nur in eine Datei im Container geschrieben werden, kommen nicht an. Dafür gibt es das Sidecar-Muster (`tail -f` auf die Datei).

---

## Welche Metriken der Kubelet liefert

Der `kubeletstats`-Receiver fragt den Kubelet jedes Nodes an Port 10250 nach `/stats/summary`. Die Zahlen stammen aus cAdvisor und der Container-Runtime, also derselben Quelle wie `container_cpu_usage_seconds_total` in Prometheus.

| Ebene | Typische Metriken | Wofür |
|---|---|---|
| Node | `k8s.node.cpu.usage`, `k8s.node.memory.working_set`, `k8s.node.memory.available`, `k8s.node.filesystem.usage` / `.capacity`, `k8s.node.network.io` | Auslastung der VMs, volle Disks |
| Pod | `k8s.pod.cpu.usage`, `k8s.pod.memory.working_set`, `k8s.pod.network.io` | Verbrauch pro Pod |
| Container | `container.cpu.usage`, `container.memory.working_set`, `container.memory.rss` | Verbrauch pro Container |
| Volume | `k8s.volume.available`, `k8s.volume.capacity`, `k8s.volume.inodes` | Füllstand von Volumes |

Die exakten Namen können je nach Collector-Version abweichen; im Metric Explorer nach `k8s.node` oder `container.` suchen. `memory.working_set` ist der Wert, an dem Kubernetes über einen OOM-Kill entscheidet.

Der Kubelet liefert keine Objekt-Zustände (Restarts, Pod-Phase, Replicas), die kommen aus dem Cluster-Metrics-Collector. Er liefert auch keine OS-Details wie Load Average oder I/O pro Blockdevice. Fehlen Metriken mit `system.`-Präfix in Dash0 und werden sie gebraucht, kann ein node-exporter als DaemonSet mit `prometheus.io/scrape`-Annotation ergänzt werden.

---

## Der OpenTelemetry Collector im DaemonSet

Der Collector ist ein Datenrohr mit Steckplätzen. Er besteht aus drei Arten von Bausteinen, die pro Datenart (Metriken, Logs, Traces) zu einer Pipeline verkettet werden:

| Baustein | Aufgabe | Beispiele |
|---|---|---|
| Receiver | Daten hereinholen (Push oder Pull) | `otlp`, `filelog`, `kubeletstats`, `prometheus` |
| Processor | Daten unterwegs bearbeiten | `memory_limiter`, `k8sattributes`, `resourcedetection`, `filter`, `batch` |
| Exporter | Daten ans Ziel schicken | `otlp` an Dash0 |

Dazu kommen Extensions außerhalb des Datenflusses, etwa der Health-Check auf Port 13133 oder ein Dateispeicher für die Lese-Positionen der Log-Dateien.

Vereinfachte Struktur der Konfiguration (Illustration, nicht die exakte Dash0-Konfiguration):

```yaml
# ----------------------------------------------------------------
# Vereinfachte Struktur einer Collector-Konfiguration (Agent-Modus)
# ----------------------------------------------------------------
receivers:
  otlp:                 # Push von instrumentierten Apps (Java-Agent)
    protocols:
      grpc: {}          # bei Dash0 über hostPort 40317
      http: {}          # bei Dash0 über hostPort 40318
  filelog:              # tail -f auf /var/log/pods/... des Nodes
    include: [/var/log/pods/petclinic_*/*/*.log]
  kubeletstats:         # /stats/summary des lokalen Kubelet
    collection_interval: 20s
  prometheus:           # Pods mit prometheus.io/scrape auf diesem Node
    config: {}

processors:
  memory_limiter: {}    # schützt den Collector vor OOM
  k8sattributes: {}     # ergänzt Namespace, Pod, Labels, Owner
  resourcedetection: {} # ergänzt Cluster- und Node-Infos
  filter: {}            # Regeln aus spec.filter der Dash0Monitoring
  batch: {}             # bündelt Daten vor dem Versand

exporters:
  otlp/dash0:           # Ziel: Dash0-Ingest mit Auth-Token
    endpoint: <dash0-ingress-endpoint>

service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [memory_limiter, k8sattributes, filter, batch]
      exporters: [otlp/dash0]
    metrics:
      receivers: [otlp, kubeletstats, prometheus]
      processors: [memory_limiter, k8sattributes, resourcedetection, filter, batch]
      exporters: [otlp/dash0]
    logs:
      receivers: [otlp, filelog]
      processors: [memory_limiter, k8sattributes, filter, batch]
      exporters: [otlp/dash0]
```

Weil dieselben Processor in allen Pipelines laufen, tragen alle Signale identische Kubernetes-Attribute.

**Warum ein DaemonSet (Agent-Modus)?** Log-Dateien liegen lokal unter `/var/log/pods`, der Kubelet ist pro Node, und Apps sollen ihre OTLP-Daten an einen Collector auf demselben Node schicken. Der DaemonSet-Pod öffnet dafür `hostPort` 40317/40318; jeder App-Pod erreicht „seinen“ Collector über `$(DASH0_NODE_IP)`. Die Ports weichen von den Standardports 4317/4318 ab, um Kollisionen auf dem Node zu vermeiden.

**Warum 2/2 Container?** Neben dem Collector läuft ein Hilfs-Container für die vom Operator erzeugte Konfiguration. Der Collector führt nur aus, was in seiner Konfiguration steht.

---

## Der Cluster-Metrics-Collector

Das Gegenstück zu kube-state-metrics. Er beschreibt, in welchem Zustand die Kubernetes-Objekte sind, und schaut ausschließlich auf die Kubernetes-API. Der `k8s_cluster`-Receiver registriert sich als Watcher, hält ein Abbild des Clusters im Speicher und gibt es regelmäßig als Metriken aus.

| Dash0 / OpenTelemetry | kube-state-metrics | Aussage |
|---|---|---|
| `k8s.container.restarts` | `kube_pod_container_status_restarts_total` | Crashloops, OOM-Kills |
| `k8s.container.ready` | `kube_pod_container_status_ready` | Readiness-Probe erfüllt? |
| `k8s.pod.phase` | `kube_pod_status_phase` | Pending, Running, Failed |
| `k8s.deployment.desired` / `.available` | `kube_deployment_spec_replicas` / `..._available` | fehlen Replicas? |
| `k8s.statefulset.*`, `k8s.daemonset.*` | `kube_statefulset_*`, `kube_daemonset_*` | z. B. DaemonSet nur auf 2 von 3 Nodes |
| `k8s.node.condition` | `kube_node_status_condition` | Ready, MemoryPressure, DiskPressure |
| `k8s.container.cpu_request` / `memory_limit` | `kube_pod_container_resource_requests` / `_limits` | reservierte Ressourcen |
| `k8s.job.*`, `k8s.cronjob.active_jobs` | `kube_job_*`, `kube_cronjob_*` | Batch-Jobs |

Zusätzlich liefert er Metadaten (welcher Pod gehört zu welchem StatefulSet, Labels, Node). Daraus baut Dash0 die Resources-Ansicht.

Er läuft als Deployment mit `replicas: 1`, weil jede Instanz das ganze Cluster sieht und mehrere Instanzen Daten doppelt liefern würden.

Der Mehrwert entsteht in Kombination mit den Kubelet-Daten: `container.memory.working_set` geteilt durch `k8s.container.memory_limit` zeigt, wie nah ein Container am Limit ist. Sinnvolle erste Alerts: steigende Restarts, `desired` ungleich `available`, Pods lange in `Pending`, Nodes nicht `Ready`.

Kubernetes-Events (`FailedScheduling`, `BackOff`, `OOMKilling`) werden über `eventCollection` in `Dash0Monitoring` gesammelt und kommen als Logs bei Dash0 an.

---

## Die Rolle des Dash0 Operators

Der Operator ist die Steuerungsebene, die Collector sind die Datenebene. Vergleichbar mit dem Prometheus Operator: Dort wird aus `ServiceMonitor` eine `prometheus.yml`, hier aus `Dash0Monitoring` die Collector-Konfiguration.

**Collector aufbauen und pflegen.** Grundlage ist die clusterweite Resource `Dash0OperatorConfiguration`, die Helm automatisch als `dash0-operator-configuration-auto-resource` anlegt (Endpoint, Token-Secret, Clustername, Schalter). Daraus entstehen DaemonSet, Cluster-Metrics-Deployment, ConfigMaps, Services und RBAC.

**Namespaces in Konfiguration übersetzen.** Für jede `Dash0Monitoring`-Resource werden Log-Pfade, Prometheus-Scraping, Filter und Transforms in die Collector-Konfiguration eingebaut und die Collector neu ausgerollt.

**Apps instrumentieren.** Bestehende Workloads patcht der Controller direkt (mit kurzzeitigem `dash0.com/webhook-ignore-once`). Neue oder geänderte Workloads fängt der Mutating Webhook ab. Ergebnis im Pod-Spec: Image-Volume mit den Agents, `LD_PRELOAD`, `OTEL_*`-Variablen und Labels wie `dash0.com/instrumented=true`. Wird die Monitoring-Resource entfernt, baut der Operator das wieder aus.

**Eingaben prüfen.** Validierende Webhooks lehnen fehlerhafte Resourcen ab. Mit `kubectl apply --dry-run=server` läuft diese Prüfung, ohne etwas zu speichern.

**Konfiguration nach Dash0 synchronisieren.** Über den API-Endpoint kann der Operator `PersesDashboard`- und `PrometheusRule`-Resourcen als Dashboards und Check-Rules in Dash0 anlegen. Damit lassen sich Dashboards und Alerts per ArgoCD aus dem Repo verwalten.

**Ausfall des Operators.** Die Datenebene läuft weiter. Nur Änderungen greifen nicht mehr, und neue Pods werden möglicherweise nicht instrumentiert.

### Optionen der `Dash0Monitoring`-Resource

```yaml
# ----------------------------------------------------------------
# Dash0Monitoring – Beispiel mit Health-Check-Filter
# ----------------------------------------------------------------
apiVersion: operator.dash0.com/v1beta1
kind: Dash0Monitoring
metadata:
  name: dash0-monitoring
  namespace: petclinic
spec:
  instrumentWorkloads:
    mode: all                   # all | created-and-updated | none
  logCollection:
    enabled: true
  eventCollection:
    enabled: true
  prometheusScraping:
    enabled: true               # Pods mit prometheus.io/scrape
  filter:
    traces:
      span:
        # Kubelet-Probes und Actuator-Endpunkte nicht als Traces speichern
        - 'IsMatch(attributes["http.route"], "^/actuator/.*")'
```

`mode: created-and-updated` instrumentiert nur neue oder geänderte Workloads, laufende Pods werden nicht neu gestartet. Mit `filter` (OTTL-Bedingungen) werden Daten schon im Collector verworfen, mit `transform` umgeschrieben, etwa `truncate_all(span.attributes, 1024)` zum Kürzen langer Attribute. Ein Log-Filter wie `severity_number < SEVERITY_NUMBER_WARN` wirft alle INFO-Logs weg und ist zum Lernen ungeeignet.

---

## OTLP: wie die Daten zu Dash0 kommen

OTLP (OpenTelemetry Protocol) ist das herstellerneutrale Übertragungsformat von OpenTelemetry. Statt `remote_write` für Metriken und der Loki-Push-API für Logs transportiert OTLP Metriken, Logs, Traces und Profile mit einem Protokoll und einem Datenmodell. Ein Wechsel auf ein anderes OTLP-fähiges Backend ist ohne Änderung an Apps oder Agents möglich.

| Variante | Standardport | Eigenschaften |
|---|---|---|
| OTLP/gRPC | 4317 | Protobuf über HTTP/2, effizient, üblich zwischen Collector und Backend |
| OTLP/HTTP | 4318 | `POST` auf `/v1/traces`, `/v1/metrics`, `/v1/logs`, Protobuf oder JSON |

**Etappe 1, im Cluster:** Der Java-Agent sendet per OTLP/HTTP an `$(DASH0_NODE_IP):40318`, unverschlüsselt, weil der Node nicht verlassen wird. Logs aus Dateien und Kubelet-Metriken holt der Collector selbst.

**Etappe 2, ins Internet:** Der Collector sendet per OTLP/gRPC mit TLS an den Dash0-Ingress-Endpoint, mit dem Token als `Authorization: Bearer ...`. Nur ausgehende Verbindungen.

Unterwegs bündelt und komprimiert der Batch-Processor die Daten. Bei Verbindungsproblemen hält der Exporter Pakete in einer begrenzten Warteschlange im Speicher und versucht es erneut. Bei längeren Ausfällen oder einem Neustart des Collectors gehen Daten verloren.

### OTLP zum Anfassen

```bash
# ----------------------------------------------------------------
# Test-Log per OTLP/HTTP an den Collector schicken
# ----------------------------------------------------------------
# Terminal 1: Collector-Service lokal erreichbar machen
kubectl port-forward -n dash0-system svc/dash0-operator-opentelemetry-collector-service 4318:4318

# Terminal 2: Log-Eintrag senden
curl -s -X POST http://localhost:4318/v1/logs \
  -H "Content-Type: application/json" \
  -d '{
    "resourceLogs": [{
      "resource": {
        "attributes": [
          {"key": "service.name", "value": {"stringValue": "otlp-test"}}
        ]
      },
      "scopeLogs": [{
        "logRecords": [{
          "timeUnixNano": "'"$(date +%s%N)"'",
          "severityText": "INFO",
          "body": {"stringValue": "Hallo Dash0 aus dem hth-homelab"}
        }]
      }]
    }]
  }'
```

Antwort `{}` oder `{"partialSuccess":{}}` heißt angenommen. In Dash0 unter Logs nach `service.name = otlp-test` filtern.

Das Datenmodell ist an der Verschachtelung erkennbar: **Resource** (wer sendet: Service, Pod, Namespace, Node) → **Scope** (welche Bibliothek hat die Daten erzeugt) → die eigentlichen Einträge. Traces und Metriken sind genauso aufgebaut (`resourceSpans`, `resourceMetrics`).

---

## Wie Dash0 die Daten speichert

Grundlage ist ein Technik-Artikel von Dash0 auf dem ClickHouse-Blog (April 2025), Details können sich geändert haben.

**Ein Speicher für alles.** Statt Prometheus-TSDB, Loki und Tempo nutzt Dash0 ClickHouse als Hauptspeicher für alle OpenTelemetry-Daten; PostgreSQL nur für Kundeneinstellungen. Weil alle Signale in einer Datenbank liegen, sind Verknüpfungen (Trace → Logs → Metriken) Abfragen innerhalb desselben Systems.

**Spaltenorientiert.** Alle Werte einer Spalte liegen hintereinander. Ähnliche benachbarte Werte lassen sich stark komprimieren, und Abfragen lesen nur die benötigten Spalten.

**Sortierung.** Der Primärschlüssel ist ein Hash aus allen Resource-Attributen (ResourceHash), gefolgt vom Zeitstempel. Daten desselben Pods liegen nebeneinander, was Kompression und Abfragen wie „alles von `petclinic-0`“ beschleunigt. Partitioniert wird nach Tag.

**Kardinalität.** Attribute liegen als flexible Key-Value-Struktur vor, häufig genutzte wie `service.name` zusätzlich als eigene Spalten. Viele verschiedene Pod-Namen oder Trace-IDs sind kein Problem, anders als bei der Prometheus-TSDB.

**Heiß und kalt.** Die letzten ein bis zwei Tage liegen auf lokalen Disks, danach auf S3. Im beschriebenen Setup werden Metriken nach 13 Monaten gelöscht; Logs und Spans werden kürzer gehalten. Die konkrete Aufbewahrung hängt vom Dash0-Tarif ab.

Selbst zu steuern ist nur, **was** im Speicher landet: welche Namespaces Logs liefern und welche Filter gesetzt sind. Das beeinflusst Übersichtlichkeit und abgerechnetes Volumen.

---

## Ansichten in der Dash0-UI

Empfohlene Reihenfolge für den Einstieg. Direktlinks über das `goto`-Schema von `https://app.dash0.com`.

| Schritt | Ansicht | Direktlink | Wofür |
|---|---|---|---|
| 1 | Resources | `/goto/resources/table`, `/goto/resources/map` | Cluster als Baum (Cluster → Namespace → Pod), Metriken und Logs pro Pod |
| 2 | Logs Explorer | `/goto/logs` | Filtern nach `k8s.namespace.name`, Patterns-Tab, Spam-Button gegen Lärm |
| 3 | Metric Explorer | `/goto/metrics/explorer` | Metriknamen finden, Abfragen mit PromQL |
| 4 | Services und Tracing | `/goto/services/catalog`, `/goto/traces/explorer` | Rate, Fehler, Latenz pro Service, Traces, Sprung zu den Logs |
| 5 | Dashboards und Check Rules | `/goto/dashboards`, `/goto/alerting/check-rules` | Visualisierung und Alerting |

**Resources.** Bester Einstieg, weil hier sofort Daten sind. In der Pod-Detailansicht laufen Kubelet-Metriken, Objekt-Zustände und Logs zusammen.

**Logs Explorer.** Dash0 leitet bei unstrukturierten Logs Severity-Level ab und extrahiert Attribute automatisch. Der Patterns-Tab fasst gleichartige Zeilen zusammen. Über Filter plus Spam-Button lassen sich unerwünschte Logs dauerhaft ausschließen.

**Metric Explorer.** Abgefragt wird mit PromQL. Logs und Spans stehen als synthetische Metriken bereit (`dash0.logs`, `dash0.spans`), z. B. für „ERROR-Logs pro Namespace“ als Zeitreihe ohne Recording Rules.

**Services und Tracing.** Service-Katalog und Abhängigkeitskarte entstehen aus Trace-Daten. Ohne instrumentierte App bleiben diese Ansichten leer.

**Dashboards und Check Rules.** Erste Check-Rule: steigende `k8s.container.restarts`. Bei einem Alarm zeigt Dash0 die passenden Logs, Spans und Metriken. Dashboards und Regeln lassen sich als Code verwalten (Operator-Synchronisation oder Terraform-Provider).

In der UI gibt es außerdem Agent0, einen KI-Assistenten, der unter anderem PromQL aus normaler Sprache erzeugt.

---

## Erkenntnisse aus der Einrichtung

**Label-Selector für Logs.** `app.kubernetes.io/part-of=dash0-operator` steht nur auf den Helm-Objekten, nicht auf den Pods. `kubectl logs -l` matcht Pods, daher die Selectors unten verwenden.

**DaemonSet nur auf zwei Nodes.** Der Control-Plane-Node hat einen Taint, ohne Toleration läuft dort kein Collector. Dann fehlen Logs und Node-Metriken dieses Nodes. Den passenden Values-Key mit `helm show values dash0-operator/dash0-operator | rg -i -B2 -A8 toleration` ermitteln.

**Native Image statt JVM.** `docker.io/springcommunity/spring-petclinic:3.5.6` ist ein GraalVM Native Image (erkennbar an „Starting AOT-processed …“ und Startzeiten im Millisekundenbereich). Der Pod wird als instrumentiert markiert, es entstehen aber keine Traces. Lösung: Petclinic als JVM-Image bauen. Umgesetzt: [statefulset.yaml](../../apps/petclinic/statefulset.yaml) nutzt jetzt `hellemon/spring-petclinic:3.5.6-jvm` (gebaut mit [Dockerfile](../../apps/petclinic/Dockerfile)).

**Injector statt Init-Container.** Operator 0.162.0 bringt die Agents per Image-Volume und lädt sie per `LD_PRELOAD` (`libotelinject.so`). `JAVA_TOOL_OPTIONS` steht deshalb nicht im Pod-Spec, sondern wird zur Laufzeit gesetzt. Nachweis im App-Log: `Picked up JAVA_TOOL_OPTIONS` mit `-javaagent:` und eine Zeile `opentelemetry-javaagent - version`.

**Doppelte Logs bei Petclinic.** Mit `LOGGING_FILE_NAME` schreibt Spring Boot zusätzlich in eine Datei; der Sidecar gibt sie per `tail -f` erneut aus. Jede Zeile erscheint zweimal in Dash0. Für das Monitoring Sidecar und `LOGGING_FILE_NAME` weglassen.

**Python und Ruby.** Auto-Instrumentation für Python und Ruby ist im Chart bereits standardmäßig aktiv (`enablePythonAutoInstrumentation`, `enableRubyAutoInstrumentation`). Kandidaten: Todo-Backend (Python 3.11, FastAPI), Yelb-Appserver (Ruby, Version prüfen).

**CoreDNS ohne Scrape-Annotation.** Im Gegensatz zu `node-local-dns` (`prometheus.io/scrape: true`, Port `9253`) hat CoreDNS keine Annotation. Patch:

```bash
kubectl patch deployment coredns -n kube-system --type merge -p '{
  "spec": {"template": {"metadata": {"annotations": {
    "prometheus.io/scrape": "true",
    "prometheus.io/port": "9153"
  }}}}
}'
kubectl rollout status deployment/coredns -n kube-system
```

Der Patch liegt nicht im Repository und kann bei einem `kubeone apply` verloren gehen.

**MetalLB-Scraping abgeschaltet.** Für `metallb-system` ist das Prometheus-Scraping deaktiviert:

```bash
kubectl patch dash0monitoring dash0-monitoring -n metallb-system \
  --type merge -p '{"spec":{"prometheusScraping":{"enabled":false}}}'
```

**Toleration prüfen.** Kommt der Collector trotz Upgrade nicht auf den Master:

```bash
helm get values dash0-operator -n dash0-system | grep -A6 -i daemonSetTolerations
kubectl get ds -n dash0-system dash0-operator-opentelemetry-collector-agent-daemonset \
  -o jsonpath='{.spec.template.spec.tolerations}{"\n"}'
kubectl get pods -n dash0-system -l app.kubernetes.io/name=dash0-operator
kubectl describe ds -n dash0-system dash0-operator-opentelemetry-collector-agent-daemonset | tail -20
```

**Go-Workloads.** Cilium, CoreDNS, Traefik, cert-manager, ArgoCD, Forgejo und podinfo sind in Go geschrieben und lassen sich nicht per Agent instrumentieren. Sie liefern Logs und Metriken, aber keine Traces.

---

## Nützliche Befehle

```bash
# ----------------------------------------------------------------
# Operator- und Collector-Logs
# ----------------------------------------------------------------
kubectl logs -n dash0-system -l app.kubernetes.io/name=dash0-operator --all-containers --tail=100
kubectl logs -n dash0-system -l app.kubernetes.io/name=opentelemetry-collector --all-containers --prefix --tail=100
kubectl logs -n dash0-system -l app.kubernetes.io/component=cluster-metrics-collector --all-containers --tail=100

# ----------------------------------------------------------------
# Status der Monitoring-Resourcen
# ----------------------------------------------------------------
kubectl get dash0monitoring -A

# ----------------------------------------------------------------
# Instrumentierung eines Pods prüfen
# ----------------------------------------------------------------
kubectl get pods -n petclinic --show-labels
kubectl get pod petclinic-0 -n petclinic -o yaml | rg -n -A2 "LD_PRELOAD|OTEL_EXPORTER_OTLP_ENDPOINT|image:"
kubectl logs -n petclinic petclinic-0 -c petclinic | rg -i "picked up|javaagent"

# ----------------------------------------------------------------
# Verteilung der Collector-Pods und Node-Taints
# ----------------------------------------------------------------
kubectl get pods -n dash0-system -l app.kubernetes.io/name=opentelemetry-collector -o wide
kubectl get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints[*].key

# ----------------------------------------------------------------
# Tatsächliche Collector-Konfiguration anzeigen
# ----------------------------------------------------------------
kubectl get configmap -n dash0-system
kubectl get configmap -n dash0-system <agent-configmap> -o yaml | less
```

---

## Fehlersuche: Instrumentierung von Petclinic

```bash
# ----------------------------------------------------------------
# 1. Ist der Pod instrumentiert? (Labels dash0.com/instrumented=true)
# ----------------------------------------------------------------
kubectl get pods -n petclinic --show-labels

# ----------------------------------------------------------------
# 2. Was hat der Webhook ins Pod-Spec geschrieben?
# ----------------------------------------------------------------
kubectl get pod petclinic-0 -n petclinic -o yaml \
  | grep -n -A2 -E "LD_PRELOAD|OTEL_EXPORTER_OTLP_ENDPOINT|DASH0_OTEL_COLLECTOR|mountPath|image:"

# ----------------------------------------------------------------
# 3. Kam JAVA_TOOL_OPTIONS in der JVM an? Läuft der Java-Agent?
# ----------------------------------------------------------------
kubectl logs -n petclinic petclinic-0 -c petclinic | grep -i -E "picked up|tool_options"
kubectl logs -n petclinic petclinic-0 -c petclinic | grep -i -E "opentelemetry|javaagent" | head -20

# ----------------------------------------------------------------
# 4. Wohin sendet der Agent?
# ----------------------------------------------------------------
kubectl exec -n petclinic petclinic-0 -c petclinic -- env | grep -i -E "OTLP|DASH0|PRELOAD"

# ----------------------------------------------------------------
# 5. Läuft auf dem Node von Petclinic ein Collector, und meldet er Fehler?
# ----------------------------------------------------------------
kubectl get pod petclinic-0 -n petclinic -o wide
kubectl get pods -n dash0-system -l app.kubernetes.io/name=opentelemetry-collector -o wide
# <collector-pod> = DaemonSet-Pod auf demselben Node wie petclinic-0
kubectl logs -n dash0-system <collector-pod> --all-containers --tail=200 \
  | grep -i -E "error|refused|denied|drop|fail"

# ----------------------------------------------------------------
# 6. Hat der Operator beim Instrumentieren etwas gemeldet?
# ----------------------------------------------------------------
kubectl logs -n dash0-system -l app.kubernetes.io/name=dash0-operator --all-containers --tail=300 \
  | grep -i -E "petclinic|inject|error"
```

---

## Lastgenerator für Petclinic

Damit in Dash0 Traces, Fehler und Latenzen zu sehen sind:

```bash
# -k wegen der eigenen CA aus cert-manager
for i in $(seq 1 300); do
  curl -sk -o /dev/null https://petclinic.htdom.lan/
  curl -sk -o /dev/null https://petclinic.htdom.lan/vets.html
  curl -sk -o /dev/null "https://petclinic.htdom.lan/owners?lastName="
  curl -sk -o /dev/null https://petclinic.htdom.lan/owners/$(( (i % 10) + 1 ))
  [ $(( i % 10 )) -eq 0 ] && curl -sk -o /dev/null https://petclinic.htdom.lan/oups   # erzeugt einen Fehler
  sleep 1
done
```

---

## Anhang: Collector als systemd-Dienst außerhalb des Clusters

Für einen OpenTelemetry Collector (`otelcol-contrib`), der direkt als systemd-Dienst auf einem Host
läuft und an Dash0 sendet:

```bash
# 1. Zählt der Collector angenommene und gesendete Daten?
curl -s http://localhost:8888/metrics \
  | grep -E "otelcol_receiver_(accepted|refused)|otelcol_exporter_(sent|send_failed)" | grep -v "^#"

# 2. Warnungen und Fehler seit dem Start
journalctl -u otelcol-contrib --since "15 min ago" | grep -iE "error|warn|fail" | tail -20

# 3. Kommt der Endpoint im Prozess an? (nur der Endpoint, nicht das Token ausgeben)
sudo cat /proc/$(systemctl show -p MainPID --value otelcol-contrib)/environ \
  | tr '\0' '\n' | grep DASH0_OTLP_ENDPOINT

# 4. Mit welcher Konfiguration startet der Dienst?
systemctl cat otelcol-contrib | grep -E "EnvironmentFile|ExecStart"
```

---

## Offene Punkte

- [ ] `dash0-monitoring.yaml` in [apps/petclinic/kustomization.yaml](../../apps/petclinic/kustomization.yaml) eintragen, damit Argo CD sie verwaltet
- [ ] Operator-Installation (Helm-Values ohne Token) ins Repo bzw. nach Argo CD überführen
- [ ] CoreDNS-Scrape-Annotation dauerhaft hinterlegen (statt `kubectl patch`)
- [ ] Erste Check-Rule: steigende `k8s.container.restarts`
- [ ] Todo-Backend (Python) und Yelb-Appserver (Ruby) auf Traces prüfen

---

## Quellen

* [Dash0 Operator: Übersicht](https://www.dash0.com/docs/dash0/monitoring/kubernetes/dash0-operator/overview)
* [Dash0 Operator: Installation](https://www.dash0.com/docs/dash0/monitoring/kubernetes/dash0-operator/installation)
* [Dash0 Operator: Konfiguration](https://www.dash0.com/docs/dash0/monitoring/kubernetes/dash0-operator/configuration)
* [Dash0 Operator: Metriken und Prometheus-Scraping](https://www.dash0.com/docs/dash0/monitoring/kubernetes/dash0-operator/metrics-and-scraping)
* [Dash0: Resources Explorer](https://www.dash0.com/docs/dash0/monitoring/resources/explore-resources)
* [Dash0: Logging](https://www.dash0.com/docs/dash0/telemetry/logging/about-logging)
* [Dash0: Deeplink-URLs](https://www.dash0.com/documentation/dash0/key-concepts/deeplink-urls)
* [ClickHouse-Blog: Building an Observability Solution with ClickHouse at Dash0](https://clickhouse.com/blog/building-an-observability-solution-with-clickhouse-at-dash0)
