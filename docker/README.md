# Platform images

| Build context | Purpose | GitHub Actions workflow |
| --- | --- | --- |
| [ampere-flight-sql](ampere-flight-sql/) | Go service for read-only Arrow Flight SQL access to Gold Iceberg | [Build Flight SQL](../.github/workflows/build-flight-sql-image.yml) |
| [debezium-connect](debezium-connect/) | Strimzi Kafka Connect with Debezium and Apicurio Avro converters | [Build Debezium Connect](../.github/workflows/build-debezium-connect-image.yml) |
| [minio](minio/) | MinIO built from a pinned upstream commit | [Build MinIO](../.github/workflows/build-minio-image.yml) |

Each workflow uses the corresponding image directory as its build context. Keep Dockerfiles and image tags aligned with the consuming Helmfile release when publishing a new version.
