# Jenkins controller with every CLI the pipeline needs baked in:
#   az, terraform, kubectl (+kubelogin), helm, docker CLI, python3/venv, git, jq
# Docker builds run against the docker:dind sidecar (see docker-compose.yml), not your PC's Docker engine.
FROM jenkins/jenkins:lts-jdk21

ARG HELM_VERSION=v3.17.3
ARG DOCKER_CLI_VERSION=27.5.1
# empty = latest Terraform release at build time
ARG TERRAFORM_VERSION=

USER root

RUN apt-get update && apt-get install -y --no-install-recommends \
        curl ca-certificates unzip jq git python3 python3-venv python3-pip \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    case "$ARCH" in amd64) DARCH=x86_64 ;; arm64) DARCH=aarch64 ;; *) echo "unsupported $ARCH"; exit 1 ;; esac; \
    # --- Terraform ---
    TFV="${TERRAFORM_VERSION:-$(curl -fsSL https://checkpoint-api.hashicorp.com/v1/check/terraform | jq -r .current_version)}"; \
    curl -fsSLo /tmp/tf.zip "https://releases.hashicorp.com/terraform/${TFV}/terraform_${TFV}_linux_${ARCH}.zip"; \
    unzip -o /tmp/tf.zip terraform -d /usr/local/bin; rm /tmp/tf.zip; \
    # --- kubectl (latest stable) ---
    KV="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"; \
    curl -fsSLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KV}/bin/linux/${ARCH}/kubectl"; \
    chmod +x /usr/local/bin/kubectl; \
    # --- helm ---
    curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-${ARCH}.tar.gz" | tar -xz -C /tmp; \
    mv "/tmp/linux-${ARCH}/helm" /usr/local/bin/helm; rm -rf "/tmp/linux-${ARCH}"; \
    # --- docker CLI only (the engine is the dind sidecar) ---
    curl -fsSL "https://download.docker.com/linux/static/stable/${DARCH}/docker-${DOCKER_CLI_VERSION}.tgz" | tar -xz -C /tmp; \
    mv /tmp/docker/docker /usr/local/bin/docker; rm -rf /tmp/docker

# --- Azure CLI in its own venv (works on any Debian release) ---
RUN python3 -m venv /opt/az \
    && /opt/az/bin/pip install --no-cache-dir azure-cli \
    && ln -s /opt/az/bin/az /usr/local/bin/az

USER jenkins

# Print versions in the build log (and fail the build if anything is missing)
RUN terraform version && kubectl version --client && helm version && docker --version && az version -o table

# --- plugins + configuration-as-code (no setup wizard) ---
COPY --chown=jenkins:jenkins plugins.txt /usr/share/jenkins/ref/plugins.txt
RUN jenkins-plugin-cli --plugin-file /usr/share/jenkins/ref/plugins.txt
COPY --chown=jenkins:jenkins casc.yaml /usr/share/jenkins/casc.yaml
ENV CASC_JENKINS_CONFIG=/usr/share/jenkins/casc.yaml \
    JAVA_OPTS="-Djenkins.install.runSetupWizard=false"
