# syntax=docker/dockerfile:1
FROM quay.io/strimzi/kafka:0.51.0-kafka-4.2.0

USER root
ADD --checksum=sha256:7a4f5899fd31977ff1f1b7166619ed81c3df243cc3fbc29ebc7a89b5f0d61ebd https://repo.maven.apache.org/maven2/io/debezium/debezium-connector-postgres/3.4.3.Final/debezium-connector-postgres-3.4.3.Final-plugin.tar.gz /tmp/debezium-postgres.tar.gz
RUN mkdir -p /opt/kafka/plugins \
    && tar -xzf /tmp/debezium-postgres.tar.gz -C /opt/kafka/plugins \
    && rm /tmp/debezium-postgres.tar.gz
USER 1001
