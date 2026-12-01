#!/bin/sh
# Image VineNote à publier : construite pour deux architectures, puis poussée une fois essayée.
#
#   sh tools/release-image.sh version
#   sh tools/release-image.sh build <dossier>
#   sh tools/release-image.sh publish <dossier> <image>
#
# version : affiche la version de backend/package.json. Quand la CI traite une étiquette
#   Git, celle-ci doit valoir « v » suivi de cette version.
# build : construit l'image pour amd64 (chargée sous le nom vinenote:amd64, à essayer sur
#   place) et pour arm64, puis écrit vinenote-amd64.tar et vinenote-arm64.tar dans le
#   dossier. L'application web et les dépendances du serveur ne sont construites qu'une
#   fois : l'étape finale du Dockerfile ne lance aucune commande, donc l'image arm64 se
#   construit sans émulation.
# publish : pousse exactement ces deux archives, puis assemble les étiquettes communes aux
#   deux architectures : <version>, <majeure.mineure>, <majeure> et latest.
#
# « build » ne publie rien. « publish » suppose une session ouverte sur le registre.
set -eu

USAGE="Usage : sh tools/release-image.sh version | build <dossier> | publish <dossier> <image>"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$ROOT/backend/package.json" | head -n 1)"
if ! printf '%s\n' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
  echo "Version illisible dans backend/package.json : « $VERSION »." >&2
  exit 1
fi
if [ "${GITHUB_REF_TYPE:-}" = "tag" ] && [ "${GITHUB_REF_NAME:-}" != "v$VERSION" ]; then
  echo "L'étiquette ${GITHUB_REF_NAME:-} ne correspond pas à la version $VERSION de backend/package.json." >&2
  exit 1
fi

build() {
  out="${1:?$USAGE}"
  mkdir -p "$out"
  set -- \
    --label "org.opencontainers.image.title=VineNote" \
    --label "org.opencontainers.image.description=Carnet de suivi Amazon Vine à héberger soi-même" \
    --label "org.opencontainers.image.licenses=AGPL-3.0-only" \
    --label "org.opencontainers.image.version=$VERSION"
  # Le dépôt d'où vient l'image : c'est là que se trouve son code source.
  if [ -n "${GITHUB_REPOSITORY:-}" ]; then
    set -- "$@" --label "org.opencontainers.image.source=${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY"
  fi
  if [ -n "${GITHUB_SHA:-}" ]; then
    set -- "$@" --label "org.opencontainers.image.revision=$GITHUB_SHA"
  fi
  # Un constructeur à part, capable de viser une autre architecture que celle de la machine.
  docker buildx inspect vinenote-release >/dev/null 2>&1 \
    || docker buildx create --name vinenote-release --driver docker-container >/dev/null
  docker buildx build --builder vinenote-release --platform linux/amd64 \
    --load -t vinenote:amd64 "$@" "$ROOT"
  docker buildx build --builder vinenote-release --platform linux/arm64 \
    -t vinenote:arm64 --output "type=docker,dest=$out/vinenote-arm64.tar" "$@" "$ROOT"
  docker save -o "$out/vinenote-amd64.tar" vinenote:amd64
  echo "Version $VERSION : images écrites dans $out (vinenote-amd64.tar, vinenote-arm64.tar)."
}

publish() {
  dir="${1:?$USAGE}"
  image="${2:?$USAGE}"
  case "$image" in
    *[!a-z0-9./_-]*)
      echo "Nom d'image refusé (minuscules, chiffres et . / _ - seulement) : $image" >&2
      exit 1 ;;
  esac
  for arch in amd64 arm64; do
    if [ ! -f "$dir/vinenote-$arch.tar" ]; then
      echo "Archive absente : $dir/vinenote-$arch.tar" >&2
      exit 1
    fi
  done
  # Les deux archives sont contrôlées avant le premier envoi : rien ne part si l'une est fausse.
  for arch in amd64 arm64; do
    docker load -i "$dir/vinenote-$arch.tar" >/dev/null
    found="$(docker image inspect -f '{{.Architecture}}' "vinenote:$arch")"
    if [ "$found" != "$arch" ]; then
      echo "L'archive vinenote-$arch.tar contient une image pour « $found »." >&2
      exit 1
    fi
  done
  for arch in amd64 arm64; do
    docker tag "vinenote:$arch" "$image:$VERSION-$arch"
    docker push "$image:$VERSION-$arch"
  done
  for tag in "$VERSION" "${VERSION%.*}" "${VERSION%%.*}" latest; do
    docker buildx imagetools create -t "$image:$tag" "$image:$VERSION-amd64" "$image:$VERSION-arm64"
  done
  docker buildx imagetools inspect "$image:$VERSION"
  echo "Image $image publiée : $VERSION, ${VERSION%.*}, ${VERSION%%.*}, latest (amd64 et arm64)."
}

case "${1:-}" in
  version) echo "$VERSION" ;;
  build) shift; build "$@" ;;
  publish) shift; publish "$@" ;;
  *) echo "$USAGE" >&2; exit 2 ;;
esac
