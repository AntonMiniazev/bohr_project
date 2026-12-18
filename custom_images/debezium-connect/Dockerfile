# syntax=docker/dockerfile:1
FROM quay.io/strimzi/kafka:0.51.0-kafka-4.2.0

USER root
ADD --checksum=sha256:7a4f5899fd31977ff1f1b7166619ed81c3df243cc3fbc29ebc7a89b5f0d61ebd https://repo.maven.apache.org/maven2/io/debezium/debezium-connector-postgres/3.4.3.Final/debezium-connector-postgres-3.4.3.Final-plugin.tar.gz /tmp/debezium-postgres.tar.gz
RUN mkdir -p /opt/kafka/plugins \
    && tar -xzf /tmp/debezium-postgres.tar.gz -C /opt/kafka/plugins \
    && rm /tmp/debezium-postgres.tar.gz
# Keep Apicurio and Debezium in the same Kafka Connect plugin classloader.
ADD --checksum=sha256:7745bcbde8897ec20efd47d614942cab636276ab87a7f9c16f1184d38f4de087 https://repo.maven.apache.org/maven2/io/apicurio/apicurio-registry-distro-connect-converter/3.3.6/apicurio-registry-distro-connect-converter-3.3.6.tar.gz /tmp/apicurio.tar.gz
RUN set -eu; set -- /opt/kafka/plugins/debezium-connector-postgres*; \
    test "$#" -eq 1 && test -d "$1"; \
    tar -xzf /tmp/apicurio.tar.gz -C "$1"; \
    rm /tmp/apicurio.tar.gz
USER 1001
