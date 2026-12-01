# Image unique de VineNote : le serveur Node et l'application web qu'il sert.
#
#   docker build -t vinenote:local .
#
# Tout est construit depuis les sources du dépôt, sans artefact local. La première
# construction télécharge le SDK Flutter : compter plusieurs minutes.
#
# L'application web et les dépendances du serveur (du JavaScript, le même pour tous les
# processeurs) sont construites sur la machine de construction, et l'étape finale ne lance
# aucune commande : l'image se construit ainsi pour une autre architecture sans émulation
# (tools/release-image.sh). BuildKit, le constructeur par défaut de Docker, est requis.

# --- 1. Application web ---
FROM --platform=$BUILDPLATFORM ubuntu:24.04 AS web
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

# --- 2. Dépendances du serveur ---
FROM --platform=$BUILDPLATFORM node:24.18.0-alpine AS deps
WORKDIR /app
COPY backend/package.json backend/package-lock.json ./
# /data : dossier vide, recopié plus bas avec son propriétaire.
RUN npm ci --omit=dev --ignore-scripts && npm cache clean --force \
    && mkdir /data

# --- 3. Serveur ---
FROM node:24.18.0-alpine
WORKDIR /app
# Le code et l'application appartiennent à root : le compte du serveur les lit sans pouvoir les modifier.
COPY backend/package.json backend/package-lock.json ./
COPY --from=deps /app/node_modules ./node_modules
COPY backend/src ./src
COPY --from=web /app/build/web ./web
# L'extension du navigateur, que les paramètres proposent en téléchargement : ce que le
# navigateur charge, rien de plus.
COPY extension/manifest.json ./extension/manifest.json
COPY extension/icons ./extension/icons
COPY extension/popup ./extension/popup
COPY extension/scripts ./extension/scripts
# Seul /data appartient au compte du serveur.
COPY --from=deps --chown=node:node /data /data
USER node
# La base SQLite et les photos vivent dans /data : y monter un volume pour les conserver.
ENV NODE_ENV=production PORT=8080 DATA_DIR=/data WEB_DIR=/app/web EXTENSION_DIR=/app/extension
VOLUME /data
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD wget -q --spider "http://127.0.0.1:${PORT:-8080}/healthz" || exit 1
CMD ["node", "src/server.js"]
