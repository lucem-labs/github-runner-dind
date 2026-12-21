# syntax=docker/dockerfile:1
#
# Ephemeral self-hosted GitHub Actions runner, designed to run next to a Docker-in-Docker
# sidecar (compose.yaml) and to be started by the supervisor with a single-use
# just-in-time runner config (supervisor/runner-supervisor.ps1). The image holds no secrets. Every tool is pinned to an exact version and verified against
# its published checksum or signed package repository. Bump versions in this file only,
# through a reviewed pull request; see README.md "Updating".

FROM aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36 AS trivy
FROM ghcr.io/betterleaks/betterleaks:v1.10.1@sha256:f345c1ac502abc51ec334c3d815ad18a79fb1509555fc4496b2cb88e760681b3 AS betterleaks
FROM ghcr.io/google/osv-scanner:v2.7.1@sha256:a70ffffc2bfd33482953e5d6b64c6fcdb30239717a07b0f0d3ab2859ce3e4cde AS osv-scanner
FROM ghcr.io/zizmorcore/zizmor:1.33.1@sha256:ecd3ffe6158de1322e05a044ed43749bee12b1dccb7e1a7859bc6ac4b2a1c516 AS zizmor
FROM ghcr.io/astral-sh/uv:0.13.15@sha256:9e1afff0fa28872489c48436636abdb8b81f1a7cb4ad2052e73cb28b834f0027 AS uv

# Base image pinned by digest (Dependabot keeps it current).
FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391

# GitHub Actions runner: https://github.com/actions/runner/releases (SHA-256 from the release notes)
ARG RUNNER_VERSION=2.339.0
ARG RUNNER_SHA256=f0838d46be1acab720e7d01fdb60ff7b3b5b6c763c3de9d045aadfcbbb4a1599
# PowerShell: https://github.com/PowerShell/PowerShell/releases (SHA-256 from the release notes / hashes.sha256)
ARG POWERSHELL_VERSION=7.7.1
ARG POWERSHELL_SHA256=a65a8c81e51dbc4d4f492c737b0a0c635444107748bfb470b04819932dde79eb
# Node.js: https://nodejs.org/dist/v<version>/SHASUMS256.txt
ARG NODE_VERSION=24.24.0
ARG NODE_SHA256=e18f625c59096773a08eabc889e41a9b44a265478ca3ad36441b66f8216dde17
# npm: upgraded from the version bundled with Node.js to pick up fixes in its dependencies.
ARG NPM_VERSION=11.21.3
# .NET SDKs, side by side: https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/<channel>/releases.json (SHA-512)
ARG DOTNET_SDK_10_VERSION=10.0.405
ARG DOTNET_SDK_10_SHA512=04194d97c08e371b9a91fa0617ad23dc6b228d3f7c776201c01af1433d569f95f3f30c88c6617c3bbc70f54eb8b4c4333a8b02bdb3ec80fb684dce54e2a37da5
ARG DOTNET_SDK_11_VERSION=11.0.101
ARG DOTNET_SDK_11_SHA512=295c0ef8402bc44557afca3ec502aae5cff0fd3b0311e3aa617b15b04d5346bec039012c109fc27f116ab4db2b96f3af0846d72b38dfc5fd7d1aa2c0fc2d6c06
# Docker CLI (client only) from Docker's signed apt repository; keep in step with the dind sidecar.
ARG DOCKER_CLI_VERSION=29.10.2
ARG DOCKER_REPO_SIGNING_FPR=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
# Docker Compose plugin: https://github.com/docker/compose/releases (docker-compose-linux-x86_64.sha256)
ARG COMPOSE_VERSION=5.8.1
ARG COMPOSE_SHA256=cf2713394ca63900da5d00e0be12045634cea93a504e1ab2f2ae24eed7f2d359
# Playwright Chromium and its OS dependencies, baked in so e2e jobs don't download browsers.
# Match the consumers' @playwright/test version: each release needs its own browser build.
ARG PLAYWRIGHT_VERSION=1.63.0

ENV DEBIAN_FRONTEND=noninteractive \
    DOTNET_ROOT=/usr/share/dotnet \
    DOTNET_NOLOGO=1 \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    POWERSHELL_TELEMETRY_OPTOUT=1 \
    PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
    # The Docker-in-Docker sidecar shares this container's network namespace (compose.yaml).
    DOCKER_HOST=tcp://localhost:2376 \
    DOCKER_TLS_VERIFY=1 \
    DOCKER_CERT_PATH=/certs/client

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Base packages.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      apt libapt-pkg6.0t64 libc6 libc-bin login passwd ca-certificates curl git gnupg jq tar unzip xz-utils \
      # IANA time zone data: .NET resolves zones such as Europe/London through it.
      tzdata \
      libicu74 libssl3t64 libstdc++6 zlib1g libgcc-s1 \
 && rm -rf /var/lib/apt/lists/*

# Docker CLI from Docker's apt repository, after checking the signing key's fingerprint.
RUN install -m 0755 -d /etc/apt/keyrings \
 && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /tmp/docker.asc \
 && gpg --show-keys --with-colons /tmp/docker.asc | grep -q "^fpr:::::::::${DOCKER_REPO_SIGNING_FPR}:" \
 && gpg --dearmor -o /etc/apt/keyrings/docker.gpg /tmp/docker.asc && rm /tmp/docker.asc \
 && echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu noble stable" \
      > /etc/apt/sources.list.d/docker.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends "docker-ce-cli=5:${DOCKER_CLI_VERSION}-1~ubuntu.24.04~noble" \
 && rm -rf /var/lib/apt/lists/*

# Docker Compose plugin.
RUN curl -fsSL -o /tmp/docker-compose "https://github.com/docker/compose/releases/download/v${COMPOSE_VERSION}/docker-compose-linux-x86_64" \
 && echo "${COMPOSE_SHA256}  /tmp/docker-compose" | sha256sum -c - \
 && install -D -m 0755 /tmp/docker-compose /usr/local/lib/docker/cli-plugins/docker-compose \
 && rm /tmp/docker-compose

# PowerShell 7.
RUN curl -fsSL -o /tmp/pwsh.tar.gz "https://github.com/PowerShell/PowerShell/releases/download/v${POWERSHELL_VERSION}/powershell-${POWERSHELL_VERSION}-linux-x64.tar.gz" \
 && echo "${POWERSHELL_SHA256}  /tmp/pwsh.tar.gz" | sha256sum -c - \
 && mkdir -p /opt/microsoft/powershell/7 \
 && tar -xzf /tmp/pwsh.tar.gz -C /opt/microsoft/powershell/7 \
 && chmod +x /opt/microsoft/powershell/7/pwsh \
 && ln -s /opt/microsoft/powershell/7/pwsh /usr/bin/pwsh \
 && rm /tmp/pwsh.tar.gz

# Node.js.
RUN curl -fsSL -o /tmp/node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" \
 && echo "${NODE_SHA256}  /tmp/node.tar.xz" | sha256sum -c - \
 && mkdir -p /opt/node \
 && tar -xJf /tmp/node.tar.xz -C /opt/node --strip-components=1 \
 && ln -s /opt/node/bin/node /usr/local/bin/node \
 && ln -s /opt/node/bin/npm /usr/local/bin/npm \
 && ln -s /opt/node/bin/npx /usr/local/bin/npx \
 && rm /tmp/node.tar.xz \
 && npm install --global --no-fund --no-audit "npm@${NPM_VERSION}" \
 && rm -rf /root/.npm

# .NET SDKs.
RUN mkdir -p "${DOTNET_ROOT}" \
 && for sdk in "${DOTNET_SDK_10_VERSION} ${DOTNET_SDK_10_SHA512}" "${DOTNET_SDK_11_VERSION} ${DOTNET_SDK_11_SHA512}"; do \
      set -- $sdk \
      && curl -fsSL -o /tmp/dotnet.tar.gz "https://builds.dotnet.microsoft.com/dotnet/Sdk/$1/dotnet-sdk-$1-linux-x64.tar.gz" \
      && echo "$2  /tmp/dotnet.tar.gz" | sha512sum -c - \
      && tar -xzf /tmp/dotnet.tar.gz -C "${DOTNET_ROOT}" \
      && rm /tmp/dotnet.tar.gz || exit 1; \
    done \
 && ln -s "${DOTNET_ROOT}/dotnet" /usr/bin/dotnet

# Playwright Chromium with its OS dependencies (npm verifies the package's registry signature).
RUN npx --yes "playwright@${PLAYWRIGHT_VERSION}" install --with-deps chromium \
 && rm -rf /root/.npm /var/lib/apt/lists/*

# The runner. Every job gets a brand-new container (docker run --rm), so it is unpacked straight
# into the runner user's home. It runs JavaScript actions with its bundled Node.js binaries only, so the npm and corepack
# copies bundled with them (never used, and carrying vulnerable dependencies) are removed.
RUN useradd --create-home --uid 1001 --shell /bin/bash runner \
 && curl -fsSL -o /tmp/runner.tar.gz "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz" \
 && echo "${RUNNER_SHA256}  /tmp/runner.tar.gz" | sha256sum -c - \
 && mkdir -p /home/runner/actions-runner \
 && tar -xzf /tmp/runner.tar.gz -C /home/runner/actions-runner \
 && /home/runner/actions-runner/bin/installdependencies.sh \
 && rm -rf /home/runner/actions-runner/externals/node*/lib/node_modules/npm \
           /home/runner/actions-runner/externals/node*/lib/node_modules/corepack \
           /home/runner/actions-runner/externals/node*/bin/npm \
           /home/runner/actions-runner/externals/node*/bin/npx \
           /home/runner/actions-runner/externals/node*/bin/corepack \
 && rm -rf /tmp/runner.tar.gz /var/lib/apt/lists/* \
 && mkdir -p /ms-playwright /home/runner/.nuget /home/runner/.npm \
 && chown -R runner:runner /home/runner /ms-playwright

COPY --from=trivy /usr/local/bin/trivy /usr/local/bin/trivy
COPY --from=betterleaks /usr/bin/betterleaks /usr/local/bin/betterleaks
COPY --from=osv-scanner /osv-scanner /usr/local/bin/osv-scanner
COPY --from=zizmor /usr/bin/zizmor /usr/local/bin/zizmor
COPY --from=uv /uv /uvx /usr/local/bin/
# Semgrep has no standalone binary or glibc image, so it is installed from tools/semgrep/uv.lock
# (every wheel hash-checked; Dependabot bumps the pin and the lockfile) into its own virtual
# environment on Ubuntu's Python. Metrics and the version check are off by default.
ENV SEMGREP_SEND_METRICS=off \
    SEMGREP_ENABLE_VERSION_CHECK=0
COPY tools/semgrep/pyproject.toml tools/semgrep/uv.lock /opt/semgrep/
RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 \
 && rm -rf /var/lib/apt/lists/* \
 && cd /opt/semgrep \
 && UV_PYTHON_DOWNLOADS=never UV_PYTHON=/usr/bin/python3 UV_PROJECT_ENVIRONMENT=/opt/semgrep/venv \
      uv sync --frozen --no-dev --no-cache --compile-bytecode \
 && ln -s /opt/semgrep/venv/bin/semgrep /usr/local/bin/semgrep
RUN trivy --version && betterleaks version && osv-scanner --version && zizmor --version && uv --version && uvx --version && semgrep --version
ENV CI_SCANNER_BETTERLEAKS=/usr/local/bin/betterleaks     CI_SCANNER_OSV_SCANNER=/usr/local/bin/osv-scanner     CI_SCANNER_SEMGREP=/usr/local/bin/semgrep     CI_SCANNER_TRIVY=/usr/local/bin/trivy     CI_SCANNER_UV=/usr/local/bin/uv     CI_SCANNER_ZIZMOR=/usr/local/bin/zizmor

COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

# No secrets and no root at run time: the supervisor passes a single-use JIT runner config.
USER runner
WORKDIR /home/runner
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
