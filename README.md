## Overview
This repository provisions a KVM/libvirt VM fleet and an Iceberg data platform on Kubernetes. Terraform and Cloud-Init bootstrap the VMs; Helmfile deploys Cilium Gateway, cert-manager, External Secrets Operator, PostgreSQL, MinIO, Airflow, Spark Operator, Spark Connect, Lakekeeper, a read-only Arrow Flight SQL service, KEDA, and Prometheus/Grafana. PostgreSQL stores application and Lakekeeper metadata; MinIO stores Iceberg data. Services use Gateway API routes and private TCP forwarding for internal access.

## Repository layout
- [`terraform/`](terraform/) VM provisioning with libvirt, Cloud-Init, and kubeadm.
- [`helmfile/`](helmfile/) Helmfile releases and service charts for cluster workloads.
- [`docker/`](docker/) Platform image build contexts and Go Flight SQL source.
- [`docs/`](docs/) C4-style architecture docs and diagrams.
  - [System Context diagram](docs/images/Context.svg)
  - [Internal Cluster Containers diagram](docs/images/Internal-Cluster-Containers.svg)
  - [Deployment workflow diagram](docs/images/Workflow.svg)

## Guides
- [Terraform guide](terraform/README.md)
- [Helmfile guide](helmfile/README.md)
- [Architecture docs](docs/README.md)

## High-level workflow
1) Provision VMs on the KVM host with Terraform.
2) Bootstrap Kubernetes with kubeadm + Cilium.
3) Deploy platform services, ingress, and secrets with Helmfile.

## Access endpoints
- `airflow.local`
- `minio.local`
- `s3.minio.local`
- `sparkconnect.local`
- `lakekeeper.local`
