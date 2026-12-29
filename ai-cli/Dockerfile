# syntax = docker/dockerfile:1
#
# The AI sign-in service: the four vendors' own command-line tools and the small server that
# runs them (server.mjs). It holds each person's sign-in under /data, so mount a volume there,
# and keep its port private to the app's web and worker containers.

FROM node:24-bookworm-slim

ARG CLAUDE_CODE_VERSION=2.1.358
ARG CODEX_VERSION=0.157.0
ARG GROK_VERSION=1.0.106

RUN apt-get update -qq \
    && apt-get install --no-install-recommends -y ca-certificates curl \
    && rm -rf /var/lib/apt/lists /var/cache/apt/archives

RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" "@openai/codex@${CODEX_VERSION}" \
    && claude --version \
    && codex --version

# Grok and Antigravity ship their own installers. Copy the binaries to a path every owner's
# user can run.
RUN curl -fsSL https://x.ai/cli/install.sh | bash -s "${GROK_VERSION}" \
    && rm -f /usr/local/bin/grok \
    && cp -L "$HOME/.grok/bin/grok" /usr/local/bin/grok \
    && curl -fsSL https://antigravity.google/cli/install.sh | bash \
    && cp -L "$HOME/.local/bin/agy" /usr/local/bin/agy \
    && chmod 755 /usr/local/bin/grok /usr/local/bin/agy \
    && rm -rf "$HOME/.grok" "$HOME/.local" \
    && grok --version \
    && agy --version

WORKDIR /app
COPY server.mjs providers.mjs ./

ENV AI_CLI_DATA_DIR=/data \
    PORT=8787
VOLUME /data
EXPOSE 8787

# The server starts as root only so it can run each person's tool as a separate user.
HEALTHCHECK CMD curl -fsS "http://127.0.0.1:${PORT}/health" || exit 1
CMD ["node", "server.mjs"]
