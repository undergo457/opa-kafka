# syntax=docker/dockerfile:1
ARG KAFKA_VERSION=4.2.1

# ---- Stage 1: build the (patched) opa-kafka-plugin against the target Kafka version
FROM eclipse-temurin:17-jdk AS plugin-build
ARG KAFKA_VERSION
# keep equal to the jackson-databind version bundled in apache/kafka (check kafka/libs)
ARG JACKSON_VERSION=2.21.2
ARG PLUGIN_REPO=https://github.com/open-policy-agent/opa-kafka-plugin
# upstream main HEAD at time of writing (v1.5.1 + post-donation updates)
ARG PLUGIN_COMMIT=977e4addd58a3597de4ca55aaa6a1e9e9e3075f6
RUN apt-get update && apt-get install -y --no-install-recommends git ca-certificates && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git init -q . && git remote add origin ${PLUGIN_REPO} \
 && git fetch -q --depth 1 origin ${PLUGIN_COMMIT} && git checkout -q FETCH_HEAD
COPY opa-plugin/patches/ /patches/
RUN git apply --verbose /patches/*.patch
# Tests need a local OPA (startOpa task); only compile main + the unit test sources here.
RUN --mount=type=cache,target=/root/.gradle \
    ./gradlew --no-daemon -PkafkaVersion=${KAFKA_VERSION} -PjacksonVersion=${JACKSON_VERSION} shadowJar compileTestScala compileTestJava \
 && ls -l build/libs

# ---- Stage 2: Kafka with the plugin
FROM apache/kafka:${KAFKA_VERSION}
COPY --from=plugin-build /src/build/libs/*-all.jar /opt/kafka/libs/
COPY --chown=appuser:appuser server.properties /opt/kafka/config/opa-server.properties.tpl
COPY --chown=appuser:appuser clients/ /opt/kafka/config/clients/
COPY --chown=appuser:appuser --chmod=755 start.sh /opt/kafka/bin/start.sh
COPY --chown=appuser:appuser --chmod=755 init-topics.sh /opt/kafka/bin/init-topics.sh
USER root
RUN apk add --no-cache curl jq
RUN mkdir -p /var/lib/kafka/data && chown -R appuser:appuser /var/lib/kafka /opt/kafka/config
USER appuser
ENTRYPOINT ["/opt/kafka/bin/start.sh"]
