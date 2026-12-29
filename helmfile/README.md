# Helmfile: Cluster Services Deployment

This Helmfile configuration deploys the Iceberg platform after the control plane and workers are ready. It installs cert-manager, Cilium Gateway API resources, External Secrets Operator, KEDA, Spark Operator, monitoring, PostgreSQL, MinIO, Airflow, Spark Connect, Lakekeeper, and the read-only Flight SQL service, with secrets managed by SOPS and Azure Key Vault.

Guide
- [Helmfile: Cluster Services Deployment](#helmfile-cluster-services-deployment)
  - [Prerequisites](#prerequisites)
  - [Detailed description of deployed infrastructure](#detailed-description-of-deployed-infrastructure)
  - [Steps of deployment](#steps-of-deployment)

## Release map and monitoring

Browse the [generated release map](RELEASES.md) for release names, domains, charts, and dependency order. Related releases share an operator-facing directory, such as `services/catalog/lakekeeper/` and `services/orchestration/airflow/`. Add a `domain` label to new releases and declare ordering via `needs`. Run `python helmfile/inventory.py` from the repository root to refresh the map and inventory. CI checks both outputs.

Open **Platform deployments** in Grafana for Helm status and revision, workload availability, and CDC task health. The dashboard uses the existing kube-state-metrics and Prometheus. Alertmanager delivery is disabled in the current Helmfile values.

The PostgreSQL CDC path uses the Strimzi-managed Kafka Connect worker, Debezium, and Apicurio Registry. Kafka keys and non-null values use Avro with a magic byte followed by a four-byte Registry global ID. Kafbat provides interactive inspection.

## Prerequisites

Required tools
- `kubectl`
- `helm`
- `helmfile`
- `sops`
- Helm plugins: `diff`, `secrets`

Make az login or configure secret decryption environment (Azure Key Vault):
```bash
export AZURE_TENANT_ID=...
export AZURE_CLIENT_ID=...
export AZURE_CLIENT_SECRET=...
export AZURE_KEYVAULT_URL=...
```

Cluster access
- Ensure `KUBECONFIG` points at the target cluster.
- Ensure Cilium Gateway API support and the standard Gateway API CRDs are installed by Terraform bootstrap.

## Detailed description of deployed infrastructure

Namespaces
- `cert-manager`: cert-manager CRDs and controllers.
- `ampere-gateway`: the shared Cilium Gateway, HTTP-to-HTTPS redirect, and TLS Secret.
- `external-secrets`: External Secrets Operator.
- `keda`: KEDA operator and metrics components.
- `monitoring`: Prometheus and Grafana monitoring stack.
- `spark-operator`: Spark Operator control plane.
- `ampere`: application workloads (PostgreSQL, MinIO, Airflow) and HTTPRoutes.

Services and roles
- [cert-manager](https://cert-manager.io/) (jetstack chart): issues the shared TLS certificate used by the Gateway.
- [Cilium Gateway API](https://docs.cilium.io/en/stable/network/servicemesh/gateway-api/gateway-api/): routes internal HTTP/S traffic through the host-network Gateway provisioned by Cilium.
- [External Secrets Operator](https://external-secrets.io/) (external-secrets chart): syncs external secret stores into Kubernetes Secrets.
- External Secrets resources (external-secrets chart): SecretStore and ExternalSecret manifests for Key Vault-backed secrets.
- [kube-prometheus-stack](https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack) (prometheus-community chart): Prometheus metrics collection with Grafana dashboards.
- [Spark Operator](https://github.com/kubeflow/spark-operator) (spark-operator chart): runs SparkApplication workloads for ETL and batch processing.
- [Ivy cache](services/storage/ivy-cache) (custom chart): shared PVC for Spark JARs in `shared-jars/` and DuckDB extensions in `shared-duckdb-extensions/`. The [inventory](services/storage/ivy-cache/ivy_cache_inventory.yaml) records object paths and consumers.
- [Airflow Spark RBAC](services/orchestration/airflow/spark-rbac) (custom chart): grants the Airflow worker service account permissions to create SparkApplication CRs.
- [Gateway resources](services/networking/gateway/resources) (custom chart): shared Gateway listeners, local CA certificates, and internal TLS configuration.
- [Gateway routes](services/networking/gateway/routes) (custom chart): HTTPRoutes for Airflow, MinIO, Grafana, and Lakekeeper, plus the Spark Connect GRPCRoute.
- [PostgreSQL](services/storage/postgresql) (custom chart): metadata and operational databases for Airflow and application workloads, exposed through a dedicated NodePort and the Ubuntu host TCP proxy.
- [MinIO](services/storage/minio) (custom chart): S3-compatible object storage.
- [Airflow](https://airflow.apache.org/docs/helm-chart/1.18.0/) (apache-airflow chart): orchestration for pipelines and DAG execution.
- [KEDA](https://github.com/kedacore/charts) (kedacore chart): event-driven autoscaling for Airflow workers.
- [Spark Connect](services/compute/spark/connect) (custom chart): On-demand Spark Connect endpoint for remote notebooks and clients, with zero replicas by default. The Ivy cache bootstrap Job downloads its pinned JARs before Spark Connect starts. The server mounts the cache read only.
- [Spark History Server](services/compute/spark/history) runs on node2 and reads completed applications from `s3a://ampere-monitoring/spark-events/`. MinIO expires event logs after 30 days. The Spark runtime uses `spark-event-writer` to write logs, and History Server uses `spark-event-reader`. Both Secrets provide `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`.

- [Lakekeeper](services/catalog/lakekeeper/server) (official chart): Iceberg REST catalog and web UI, backed by PostgreSQL and MinIO.
- [Ampere Flight SQL](services/serving/ampere-flight-sql) (custom chart): read-only DuckDB query service over standard Arrow Flight SQL. It attaches the Lakekeeper `ampere-gold` warehouse as `iceberg_gold`. Gold tables are available under `iceberg_gold.ampere_gold`. Curie reaches the service through Tailscale on TCP 8815.
- [Airflow DAG source](services/orchestration/airflow/dags-source) (custom chart): publishes the complete `main` branch DAG tree every 60 seconds.

The host forwards Spark traffic from `192.168.1.8` to a dedicated TLS listener. Connect uses `sc://sparkconnect.local:443/;use_ssl=true`. The live UI is at `https://spark-connect-ui.local` while Connect is running. Completed applications are available at `https://spark-history.local`.

Versions (current defaults)
- cert-manager chart `1.21.1`: [`helmfile.yaml`](helmfile.yaml)
- External Secrets chart `0.10.5`: [`helmfile.yaml`](helmfile.yaml)
- kube-prometheus-stack chart `80.6.0`: [`helmfile.yaml`](helmfile.yaml)
- spark-operator chart `2.4.0`: [`helmfile.yaml`](helmfile.yaml)
- KEDA chart `2.16.0`: [`helmfile.yaml`](helmfile.yaml)
- Airflow chart `1.18.0`: [`helmfile.yaml`](helmfile.yaml)
- Airflow image tag: [`env.yaml`](env.yaml)
- PostgreSQL image tag `16`: [`env.yaml`](env.yaml)
- MinIO image tag `RELEASE.2025-09-07T16-13-09Z-cpuv1`: [`env.yaml`](env.yaml)

Secrets handling
- PostgreSQL and Airflow credentials are referenced via `secrets:` entries in [`helmfile.yaml`](helmfile.yaml) and decrypted by the helm-secrets plugin.
- MinIO credentials are stored as a SOPS-encrypted Secret manifest and applied via a `preapply` hook.
- External Secrets Operator uses SOPS-decrypted Key Vault credentials to sync secrets into Kubernetes.

Credential templates
- [`services/storage/postgresql/postgresql.credentials_template.yaml`](services/storage/postgresql/postgresql.credentials_template.yaml)
- [`services/orchestration/airflow/server/airflow.credentials_template.yaml`](services/orchestration/airflow/server/airflow.credentials_template.yaml)
- [`services/orchestration/airflow/server/airflow.webserver-secret_template.yaml`](services/orchestration/airflow/server/airflow.webserver-secret_template.yaml)
- [`services/orchestration/airflow/server/git-credentials_template.yaml`](services/orchestration/airflow/server/git-credentials_template.yaml)
- [`services/storage/minio/minio.credentials_template.yaml`](services/storage/minio/minio.credentials_template.yaml)
- [`services/security/external-secrets/external-secrets.credentials_template.yaml`](services/security/external-secrets/external-secrets.credentials_template.yaml)
- [`services/observability/kube-prometheus-stack/grafana.credentials_template.yaml`](services/observability/kube-prometheus-stack/grafana.credentials_template.yaml)

Configuration inputs
- Environment values: [`env.yaml`](env.yaml)
- Release definitions: [`helmfile.yaml`](helmfile.yaml)
- Service values and charts: [`services/`](services/)
  - PostgreSQL allowlist CIDRs are defined under `postgresql.access.allowedCidrs`.
  - PostgreSQL TLS can be toggled with `postgresql.tls.enabled` (disabled by default).
  - PostgreSQL uses `postgresql.service.nodePort`; `oppie-server` forwards TCP traffic to that NodePort.
  - Helm installs are atomic with cleanup-on-fail enabled by default.
  - Spark Operator job namespaces are defined under `spark.jobNamespaces`.
  - Ivy cache settings (PVC size, mount path, node) are defined under `ivyCache.*`.

## Steps of deployment

1) Configure environment values
- Update node selectors, images, and service settings in [`env.yaml`](env.yaml).

2) Prepare secrets from templates
- Copy each `*_template.yaml` to its non-template name, fill in values, then encrypt with SOPS.

3) Deploy all services
```bash
cd helmfile
helmfile -e ampere apply --skip-diff-on-install
```
The `ampere` environment is defined in [`environments.yaml`](environments.yaml).

Files to review
- [`helmfile.yaml`](helmfile.yaml)
- [`env.yaml`](env.yaml)
- [`services/storage/postgresql`](services/storage/postgresql)
- [`services/storage/minio`](services/storage/minio)
- [`services/orchestration/airflow/server`](services/orchestration/airflow/server)
- [`services/orchestration/airflow/spark-rbac`](services/orchestration/airflow/spark-rbac)
- [`services/storage/ivy-cache`](services/storage/ivy-cache)
- [`services/orchestration/keda`](services/orchestration/keda)
- [`services/security/external-secrets`](services/security/external-secrets)
- [`services/compute/spark/connect`](services/compute/spark/connect)
- [`services/catalog/lakekeeper/server`](services/catalog/lakekeeper/server)
- [`services/serving/ampere-flight-sql`](services/serving/ampere-flight-sql)
- [`services/orchestration/airflow/dags-source`](services/orchestration/airflow/dags-source)
