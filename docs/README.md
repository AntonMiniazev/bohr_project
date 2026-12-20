# Architecture Documentation

## Overview
C4-like documentation for the Iceberg home-lab platform. The diagrams show VM provisioning, Kubernetes bootstrap, and the deployed services, including Airflow, Spark Connect, Lakekeeper, the private Flight SQL endpoint, PostgreSQL, MinIO, and the CDC stack with Apicurio Registry.


## Diagram inventory
| View | Focus | Source | Rendered Output |
| --- | --- | --- | --- |
| System Context | Developer, key external systems, and the home-lab/public cluster boundaries | [`docs/diagrams/context.puml`](diagrams/context.puml) | `docs/images/Context.svg` |
| Internal Cluster Containers | Core infrastructure and runtime services within the home-lab cluster | [`docs/diagrams/Internal-Cluster-Containers.puml`](diagrams/Internal-Cluster-Containers.puml) | `docs/images/Internal-Cluster-Containers.svg` |
| Deployment Workflow | Terraform + Cloud-Init + kubeadm provisioning, followed by Helmfile services | [`docs/diagrams/workflow.puml`](diagrams/workflow.puml) | `docs/images/Workflow.svg` |


## Diagrams
[![System Context](images/Context.svg)](images/Context.svg)

[![Internal Cluster Containers](images/Internal-Cluster-Containers.svg)](images/Internal-Cluster-Containers.svg)

[![Deployment Workflow](images/Workflow.svg)](images/Workflow.svg)

## Rendering
`.github/workflows/render-diagrams.yml` renders any updated `.puml` files in CI. When a pull request or push touches `docs/diagrams/**`, the workflow:
1. Installs Java and Graphviz, then verifies the pinned PlantUML download. The diagrams use the C4 library bundled with that release.
2. Generates SVGs inside `docs/images`.
3. Commits the refreshed diagrams back to the branch via `git-auto-commit-action`.

If working locally, run PlantUML against the `.puml` files and export SVGs to `docs/images`.
