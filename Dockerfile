FROM ubuntu:24.04

ARG RUNNER_VERSION
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git jq unzip zip tar gnupg build-essential python3 \
    && rm -rf /var/lib/apt/lists/*

# Trust extra CA certificates, for example the root of a TLS-inspecting proxy.
# Put PEM files that end in .crt in certs/. See the README.
COPY certs/ /usr/local/share/ca-certificates/extra/
RUN update-ca-certificates
# The runner's Node actions ignore the system store unless this variable points at it.
ENV NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt

RUN useradd -m -s /bin/bash runner
WORKDIR /home/runner/actions-runner

RUN test -n "${RUNNER_VERSION}" \
 && case "$(dpkg --print-architecture)" in \
      amd64) A=x64 ;; \
      arm64) A=arm64 ;; \
      *) echo "unsupported arch" >&2; exit 1 ;; \
    esac \
 && curl -fsSL -o runner.tgz \
      "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-${A}-${RUNNER_VERSION}.tar.gz" \
 && tar xzf runner.tgz && rm runner.tgz \
 && ./bin/installdependencies.sh \
 && rm -rf /var/lib/apt/lists/* \
 && chown -R runner:runner /home/runner

COPY --chown=runner:runner entrypoint.sh /home/runner/entrypoint.sh
RUN chmod +x /home/runner/entrypoint.sh

USER runner
ENTRYPOINT ["/home/runner/entrypoint.sh"]
