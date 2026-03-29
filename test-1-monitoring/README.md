# Test 1 — Monitoring Stack

## Part A: Tool Selection & Justification

### Logging Stack: Promtail + Loki + Grafana

**Tools chosen:** Promtail → Loki → Grafana

**Why this stack:**

- Ease of setup: the `loki-stack` Helm chart bundles Loki, Promtail and Grafana in a single
  install command. Promtail auto-discovers pods via Kubernetes Service Discovery with no
  per-application configuration required.

- Resource usage: Loki indexes only labels (namespace, pod, container) rather than full log
  content. This makes it significantly lighter than ELK — Elasticsearch alone typically needs
  4–8 GB RAM. The full PLG stack runs comfortably on 2x t3.medium EKS nodes.

- EKS compatibility: Promtail runs as a DaemonSet and automatically scales to new nodes added
  by the EKS autoscaler. It reads logs from `/var/log/pods` on the host with no additional
  node configuration.

- Cost: fully open-source, no licensing cost. Loki's compressed chunk storage keeps S3/EBS
  costs low if persistence is added later.

- Maintainability: Grafana provides a single UI for both logs and metrics. LogQL is intentionally
  similar to PromQL so engineers familiar with Prometheus can pick it up quickly.

**Why not ELK:** Elasticsearch requires significantly more compute and memory. On t3.medium nodes
it would consume most available resources and leave little headroom for workloads.

**Why not CloudWatch Logs:** Introduces AWS vendor lock-in and per-GB ingestion costs. Lacks the
flexible dashboard and alerting capabilities of Grafana without additional tooling.

---

### Metrics Stack: Prometheus + Grafana (kube-prometheus-stack)

**Tools chosen:** Prometheus + Alertmanager + kube-state-metrics + node-exporter → Grafana

**Why this stack:**

- Ease of setup: `kube-prometheus-stack` Helm chart deploys Prometheus, Alertmanager,
  node-exporter and kube-state-metrics in one install with pre-built cluster dashboards.

- EKS compatibility: Prometheus uses Kubernetes Service Discovery natively, automatically
  scraping metrics from pods, nodes and control plane components without manual target config.

- Industry standard: Prometheus is the de facto standard for Kubernetes metrics. Most Kubernetes
  components expose `/metrics` endpoints in the Prometheus format by default.

- Unified UI: Prometheus is added as a second data source in the same Grafana instance already
  deployed by loki-stack — one dashboard environment for both logs and metrics.

**Why not Datadog/New Relic:** Paid SaaS tools. Unnecessary cost when running on AWS credits.

**Why not AWS Managed Prometheus (AMP):** Adds IRSA and IAM complexity out of scope for this
assessment. Worth noting as a production upgrade path.

---



## Part B: Setup Steps

### Prerequisites
- AWS CLI configured (`aws configure`)
- kubectl installed and kubeconfig set:
  ```bash
  aws eks update-kubeconfig --name abhi-eks-FfAYzrSy --region us-west-1
  ```
- Helm v4 installed

### EKS Cluster
Cluster provisioned via Terraform. Source in `/terraform-eks`.
- Cluster name: `abhi-eks-FfAYzrSy`
- Region: `us-west-1`
- Nodes: 2x t3.medium, Kubernetes v1.32.9-eks-ecaa3a6

### Deploy Loki + Promtail + Grafana
```bash
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update
helm install loki grafana/loki-stack --values config/loki.yml
```

Get Grafana admin password:
```bash
kubectl get secret --namespace default loki-grafana \
  -o jsonpath="{.data.admin-password}" | base64 --decode ; echo
```

Access Grafana:
```bash
kubectl port-forward service/loki-grafana 3000:80
# http://localhost:3000 — admin / <password above>
```

### Deploy Prometheus
```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm install prometheus prometheus-community/kube-prometheus-stack \
  --set grafana.enabled=false \
  --set prometheus.prometheusSpec.serviceMonitorSelectorNilUsesHelmValues=false \
  --timeout 10m
```

> Note: `config/prometheus-values.yml` documents the equivalent configuration as a values file.
> In production this would be passed via `--values config/prometheus-values.yml` for repeatability.

Add Prometheus data source in Grafana:
- URL: `http://prometheus-kube-prometheus-prometheus:9090`

---

## Part C: Dashboards

### Dashboard 1 — Cluster Health Overview
Shows CPU usage, memory usage, running pod count and failed pod count across the cluster.
Useful for a quick health check of the entire cluster at a glance.

Panels:
- CPU Usage % per node (Prometheus): `100 - (avg by(instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)`
- Memory Usage % per node (Prometheus): `(1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)) * 100`
- Running pods (Prometheus): `count(kube_pod_status_phase{phase="Running"})`
- Failed pods (Prometheus): `count(kube_pod_status_phase{phase="Failed"}) or vector(0)`

Exported to: `dashboards/cluster-health.json`

---

### Dashboard 2 — Application Logs
Shows logs from all pods, filterable by namespace and pod name. Includes an error count
over time panel to spot log-level regressions quickly.

Panels:
- Log stream (Loki, Logs panel): `{namespace=~"$namespace", pod=~"$pod"}`
- Error count over time (Loki, Time series): `sum(count_over_time({namespace=~"$namespace"} |= "error" [$__interval]))`

Template variables: `$namespace` and `$pod` — allows filtering to any pod in any namespace
without editing the dashboard.

Exported to: `dashboards/application-logs.json`

---

### Dashboard 3 — On-Call: CrashLoop & Pod Restarts

**Why this dashboard:** CrashLoopBackOff is the most disruptive and common incident type on
Kubernetes. When an on-call engineer gets paged at 2am, they need to immediately see which
pods are crashing, how often they are restarting, and what the logs say — all in one view
without switching between tools or running kubectl commands manually.

Panels:
- Top 10 restarting pods (Prometheus): `topk(10, increase(kube_pod_container_status_restarts_total[1h]))`
- Pods in CrashLoopBackOff right now (Prometheus): `count(kube_pod_container_status_waiting_reason{reason="CrashLoopBackOff"}) or vector(0)`
- OOMKilled containers (Prometheus): `count(kube_pod_container_status_last_terminated_reason{reason="OOMKilled"}) or vector(0)`
- Recent logs from crashing pods (Loki): `{namespace=~"$namespace", pod=~"$pod"} |= "error"`

Exported to: `dashboards/oncall-crashloop.json`

---

## Part C: Alerts

### Alert 1 — PodCrashLoopBackOff (critical)
Fires when a pod has been in CrashLoopBackOff state for more than 5 minutes.

```promql
kube_pod_container_status_waiting_reason{reason="CrashLoopBackOff"} == 1
```

For: 5 minutes | Severity: critical

Config: `alerts/crashloop.yaml`

---

### Alert 2 — NodeHighCPU (warning)
Fires when node CPU usage exceeds 80% for more than 3 minutes.

```promql
100 - (avg by(instance) (rate(node_cpu_seconds_total{mode="idle"}[2m])) * 100) > 80
```

For: 3 minutes | Severity: warning

Config: `alerts/node-cpu.yaml`

---

### Alert 3 — PersistentVolumeAlmostFull (warning)

**Why this alert:** Disk pressure is a silent killer. When a PersistentVolume fills up, pods
get evicted or crash without obvious CPU or memory symptoms — it is easy to miss until it is
too late. An early warning at 85% gives the on-call engineer time to expand the volume or
clean up data before the cluster starts evicting pods at 100%.

```promql
(kubelet_volume_stats_used_bytes / kubelet_volume_stats_capacity_bytes) * 100 > 85
```

For: 5 minutes | Severity: warning

Config: `alerts/pvc-full.yaml`

> Note: Alert rules were configured via the Grafana UI during the live demo. The YAML files
> in `alerts/` document the equivalent Prometheus rule definitions as code — in production
> these would be applied via `kubectl apply -f alerts/` or loaded through the Prometheus
> Operator using a `PrometheusRule` CRD.

---

