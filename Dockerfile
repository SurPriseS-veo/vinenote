# Image unique de VineNote : le serveur Node et l'application web qu'il sert.
#
#   docker build -t vinenote:local .
#
# Tout est construit depuis les sources du dépôt, sans artefact local. La première
# construction télécharge le SDK Flutter : compter plusieurs minutes.

# --- 1. Application web ---
FROM ubuntu:24.04 AS web
ARG FLUTTER_REVISION=9584c6713b324636289d067944a46fd6b49df14b
ARG FLUTTER_VERSION=3.47.4
ENV DEBIAN_FRONTEND=noninteractive FLUTTER_ROOT=/opt/flutter PUB_CACHE=/opt/pub-cache
ENV PATH="/opt/flutter/bin:/opt/flutter/bin/cache/dart-sdk/bin:${PATH}"
# Le SDK est pris à une révision précise, vérifiée contre son étiquette de version.
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git unzip xz-utils libglu1-mesa \
    && rm -rf /var/lib/apt/lists/* \
    && git init /opt/flutter \
    && git -C /opt/flutter remote add origin https://github.com/flutter/flutter.git \
    && git -C /opt/flutter fetch --depth 1 origin "refs/tags/${FLUTTER_VERSION}:refs/tags/${FLUTTER_VERSION}" \
    && git -C /opt/flutter checkout "${FLUTTER_REVISION}" \
    && test "$(git -C /opt/flutter describe --tags --exact-match HEAD)" = "${FLUTTER_VERSION}" \
    && flutter config --no-analytics --enable-web \
    && flutter precache --web
WORKDIR /app
COPY App-mobile/pubspec.yaml App-mobile/pubspec.lock ./
RUN flutter pub get --enforce-lockfile
COPY App-mobile/ ./
# --no-web-resources-cdn : la PWA charge son moteur depuis l'instance, pas depuis un serveur tiers.
RUN flutter build web --release --no-pub --no-web-resources-cdn

# --- 2. Serveur ---
FROM node:24.18.0-alpine
WORKDIR /app
COPY backend/package.json backend/package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts && npm cache clean --force \
    && mkdir /data && chown node:node /data
# Le code et l'application appartiennent à root : le compte du serveur les lit sans pouvoir les modifier.
COPY backend/src ./src
COPY --from=web /app/build/web ./web
USER node
# La base SQLite et les photos vivent dans /data : y monter un volume pour les conserver.
ENV NODE_ENV=production PORT=8080 DATA_DIR=/data WEB_DIR=/app/web
VOLUME /data
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD wget -q --spider "http://127.0.0.1:${PORT:-8080}/healthz" || exit 1
CMD ["node", "src/server.js"]
