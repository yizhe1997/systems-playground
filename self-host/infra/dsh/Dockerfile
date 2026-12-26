FROM node:26-bookworm-slim

ARG DSH_VERSION=0.3.0-rc.5
# npm --before installs the dependency versions that existed on this date. Only the top-level package is pinned by
# DSH_VERSION; its ~240 @deepseek-ai sub-packages float, so a later sub-package release can change the files
# patch-remote-settings.js edits. Set it just after the last sub-package of DSH_VERSION was published (they trail the
# top-level package by hours), and move it only together with a check that the patch still applies.
ARG DSH_DEPS_BEFORE=2026-12-18T00:00:00Z

RUN apt-get update \
 && apt-get install -y --no-install-recommends socat curl git ripgrep ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && npm install -g --before="${DSH_DEPS_BEFORE}" "@deepseek-ai/dsh@${DSH_VERSION}" \
 && mkdir -p /home/node/.dsh /workspace \
 && chown node:node /home/node/.dsh /workspace

COPY patch-remote-settings.js /tmp/patch-remote-settings.js
RUN node /tmp/patch-remote-settings.js && rm /tmp/patch-remote-settings.js

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY settings.seed.yaml /opt/dsh/settings.seed.yaml
RUN sed -i 's/\r$//' /usr/local/bin/entrypoint.sh /opt/dsh/settings.seed.yaml \
 && chmod 755 /usr/local/bin/entrypoint.sh

USER node
WORKDIR /workspace
ENV DSH_HOME=/home/node/.dsh
# dsh's native-addon loader copies its .node file to /tmp and loads it from there, but the compose file mounts /tmp
# noexec. Load it in place from the image instead, which keeps /tmp noexec.
ENV NARB_DISABLE_NATIVE_CACHE=1
EXPOSE 3081
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
