#!/bin/sh
# Essai d'installation de zéro de l'image VineNote.
#
#   sh tools/docker-smoke-test.sh vinenote:ci
#
# Le conteneur est lancé avec les mêmes protections que docker-compose.yml, sans
# publier de port : le scénario (tools/smoke-test.mjs) est joué depuis l'intérieur.
# Le conteneur est ensuite supprimé et recréé sur le même volume, pour vérifier
# que les données survivent à une mise à jour. Tout est supprimé à la fin.
set -eu

IMAGE="${1:?Usage : sh tools/docker-smoke-test.sh <image>}"
NAME="vinenote-essai-$$"
VOLUME="$NAME-data"
SCENARIO="$(dirname "$0")/smoke-test.mjs"
# Mot de passe du compte d'essai : tiré au hasard, jamais écrit ailleurs.
PASSWORD="$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')"

cleanup() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker volume rm "$VOLUME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

start() {
  docker run -d --name "$NAME" --init --read-only --tmpfs /tmp:size=16m \
    --cap-drop ALL --security-opt no-new-privileges:true \
    -v "$VOLUME:/data" "$IMAGE" >/dev/null
  tries=0
  # Même commande que le HEALTHCHECK de l'image.
  until docker exec "$NAME" wget -q --spider http://127.0.0.1:8080/healthz 2>/dev/null; do
    tries=$((tries + 1))
    running="$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null || echo false)"
    if [ "$running" != "true" ] || [ "$tries" -ge 30 ]; then
      if [ "$running" != "true" ]; then
        echo "Le conteneur s'est arrêté au démarrage. Son journal :" >&2
      else
        echo "Le serveur ne répond pas après $tries essais. Journal du conteneur :" >&2
      fi
      docker logs "$NAME" >&2 || true
      exit 1
    fi
    sleep 1
  done
}

play() {
  docker exec -i -e "SMOKE_PASSWORD=$PASSWORD" "$NAME" node --input-type=module - "$1" < "$SCENARIO"
}

start
if [ "$(docker exec "$NAME" id -u)" = "0" ]; then
  echo "Le serveur tourne sous le compte root." >&2
  exit 1
fi
play install

# Mise à jour ou recréation du conteneur : les données sont dans le volume.
docker rm -f "$NAME" >/dev/null
start
play verify

echo "Image $IMAGE : installation de zéro et conservation des données vérifiées."
