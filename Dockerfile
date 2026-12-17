# syntax=docker/dockerfile:1

FROM node:24-bookworm-slim AS webui-builder

WORKDIR /app
COPY webui/package.json webui/package-lock.json ./webui/
WORKDIR /app/webui
RUN npm ci
COPY webui/ ./
COPY packages/client-events/ /app/packages/client-events/
COPY nanobot/command/locales/ /app/nanobot/command/locales/
COPY nanobot/channels/ /app/nanobot/channels/
RUN mkdir -p /app/nanobot/web && npm run build

FROM node:24-bookworm-slim AS cli-tools

# CLI tools installed with npm. This stage has no dependency on the nanobot
# source tree, so it stays cached while the application layers rebuild.
ARG GWS_VERSION=0.22.5
ARG LARK_CLI_VERSION=1.0.101
ARG CODEGRAPH_VERSION=1.6.7
ARG CF_VERSION=1.1.0

RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates curl

# npm install scripts are opt-in; @larksuite/cli and workerd (a cf dependency)
# fetch their platform binaries in postinstall. Versions are pinned, so this
# layer only rebuilds when a tool version changes. The npm @googleworkspace/cli
# package ships a glibc>=2.39 binary that bookworm cannot run, so its musl
# static build replaces it right away.
RUN --mount=type=cache,target=/root/.npm \
    npm install -g --prefix /opt/cli --no-fund --no-audit \
        --allow-scripts=@larksuite/cli,workerd \
        "@googleworkspace/cli@${GWS_VERSION}" \
        "@larksuite/cli@${LARK_CLI_VERSION}" \
        "@colbymchenry/codegraph@${CODEGRAPH_VERSION}" \
        "cf@${CF_VERSION}" && \
    case "$(dpkg --print-architecture)" in \
        amd64) gws_arch=x86_64 ;; \
        arm64) gws_arch=aarch64 ;; \
        *) echo "unsupported architecture for gws" >&2; exit 1 ;; \
    esac && \
    curl -fsSL "https://github.com/googleworkspace/cli/releases/download/v${GWS_VERSION}/google-workspace-cli-${gws_arch}-unknown-linux-musl.tar.gz" \
        | tar -xz -C /opt/cli/lib/node_modules/@googleworkspace/cli/bin ./gws && \
    chmod 0755 /opt/cli/lib/node_modules/@googleworkspace/cli/bin/gws && \
    cp "$(command -v node)" /opt/cli/bin/node && \
    PATH="/opt/cli/bin:${PATH}" gws --version

FROM ghcr.io/astral-sh/uv:python3.12-bookworm-slim

# Install system dependencies, the GitHub CLI and the Aliyun CLI in one layer.
# apt lists live in BuildKit cache mounts, so nothing is left in the layer.
RUN --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt,sharing=locked \
    apt-get update && \
    apt-get install -y --no-install-recommends ca-certificates curl gnupg git bubblewrap openssh-client libmagic1 libstdc++6 && \
    mkdir -p /etc/apt/keyrings && \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | gpg --dearmor -o /etc/apt/keyrings/githubcli-archive-keyring.gpg && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends gh && \
    curl -fsSL "https://aliyuncli.alicdn.com/aliyun-cli-linux-latest-$(dpkg --print-architecture).tgz" | tar -xz -C /usr/local/bin aliyun && \
    chmod 0755 /usr/local/bin/aliyun && \
    apt-get purge -y gnupg && \
    apt-get autoremove -y

# Node runtime and the npm CLIs from the cli-tools stage, in a single layer
# placed before the application sources so source changes do not invalidate it.
COPY --from=cli-tools /opt/cli /opt/cli
ENV PATH="/opt/cli/bin:${PATH}"

WORKDIR /app

# Keep the runtime environment writable by the non-root nanobot user. Enabled
# channels may install their manifest-declared dependencies at startup.
ENV VIRTUAL_ENV=/app/.venv
ENV PATH="/app/.venv/bin:$PATH"
RUN uv venv --seed "$VIRTUAL_ENV"

ARG NANOBOT_EXTRAS=
COPY pyproject.toml ./
RUN set -- && \
    for extra in $(printf '%s' "$NANOBOT_EXTRAS" | tr ',' ' '); do \
        set -- "$@" --extra "$extra"; \
    done && \
    uv pip install --python "$VIRTUAL_ENV/bin/python" --no-cache -r pyproject.toml "$@"

COPY README.md LICENSE THIRD_PARTY_NOTICES.md hatch_build.py ./
COPY docs/ docs/
COPY nanobot/ nanobot/
COPY scripts/install_channel_dependencies.py scripts/
COPY --from=webui-builder /app/nanobot/web/dist/ nanobot/web/dist/
RUN NANOBOT_SKIP_WEBUI_BUILD=1 uv pip install --python "$VIRTUAL_ENV/bin/python" --no-cache --no-deps .

# Preinstall selected channel dependencies from their manifests. A comma-separated
# list keeps the image configurable; fork default covers Discord/WeChat/QQ/Feishu.
ARG NANOBOT_CHANNELS=discord,weixin,qq,feishu
RUN for channel in $(printf '%s' "$NANOBOT_CHANNELS" | tr ',' ' '); do \
        python -m scripts.install_channel_dependencies "$channel"; \
    done

# Keep the Render template outside the data directory so a mounted disk won't hide it.
COPY render-config.json ./

RUN useradd -m -u 1000 -s /bin/bash nanobot && \
    mkdir -p /home/nanobot/.nanobot && \
    chown -R nanobot:nanobot /home/nanobot /app/.venv

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN sed -i 's/\r$//' /usr/local/bin/entrypoint.sh && chmod +x /usr/local/bin/entrypoint.sh

# Render mounts its persistent disk as root. entrypoint.sh fixes ownership before dropping privileges.
USER root
ENV HOME=/home/nanobot
# Ensure crash output reaches Render logs (app output is otherwise swallowed on
# non-graceful exit).
ENV PYTHONUNBUFFERED=1 PYTHONFAULTHANDLER=1

EXPOSE 18790 8765

ENTRYPOINT ["entrypoint.sh"]
CMD ["status"]
