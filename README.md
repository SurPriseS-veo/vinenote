# VineNote

Carnet de suivi Amazon Vine à héberger soi-même : commandes, avis, photos et devenir des produits d'un foyer, sans service cloud. Les données sont dans une base SQLite et un dossier de photos sur votre serveur.

- **Import depuis Amazon Vine** : une extension de navigateur lit vos pages Vine (commandes, avis à rédiger, avis approuvés, statut du compte) et les envoie à votre instance.
- **Suivi** : statut de chaque article (commandé, reçu, en test, avis rédigé, validé), valeur des commandes, devenir des produits (conservé, vendu, donné).
- **Avis** : brouillon, note, points forts et points faibles enregistrés automatiquement, photos du test.
- **Foyer** : plusieurs membres sur une même instance, depuis le navigateur ou l'application Android.
- **Agents IA** : un serveur MCP permet à Claude Code, Codex ou Antigravity de lire vos articles et de préparer des brouillons d'avis.
- **Vos données chez vous** : export ZIP, nettoyage des anciennes photos, aucune publicité, aucun compte tiers.

## Installation

Trois étapes : lancer le serveur, créer votre compte, installer l'extension dans votre navigateur. Comptez une dizaine de minutes.

### 1. Lancer le serveur

Il vous faut :

- une machine allumée quand vous utilisez VineNote : votre ordinateur suffit pour essayer, un NAS ou un petit serveur convient à l'usage quotidien. Son processeur doit être un Intel ou AMD 64 bits, ou un ARM 64 bits ;
- [Docker](https://docs.docker.com/get-started/get-docker/) : Docker Desktop sous Windows et macOS ; sous Linux, Docker Engine et son extension Compose.

Dans un terminal :

```
mkdir vinenote
cd vinenote
curl -fsSLO https://raw.githubusercontent.com/SurPriseS-veo/vinenote/main/docker-compose.yml
docker compose up -d
```

Sous Windows, dans PowerShell, écrivez `curl.exe` à la place de `curl`.

La troisième commande télécharge le fichier de lancement, la dernière télécharge VineNote et le démarre : une minute ou deux selon votre connexion. Pour vérifier que l'instance tourne :

```
docker compose ps
```

Son état passe à `healthy` en moins d'une minute.

#### Avec Portainer

Si vous gérez vos conteneurs avec Portainer, aucune ligne de commande n'est nécessaire :

1. Ouvrez **Stacks → Add stack** et nommez la pile `vinenote`.
2. Choisissez **Web editor** et collez-y le contenu de `docker-compose.yml`, reproduit ci-dessous.
3. Pour ouvrir l'instance à votre réseau local, ajoutez dans **Environment variables** la variable `VINENOTE_BIND` avec la valeur `0.0.0.0`. Si le port 8080 est déjà pris sur la machine, ajoutez aussi `VINENOTE_PORT` avec un port libre.
4. Cliquez sur **Deploy the stack**, puis vérifiez dans **Containers** que le conteneur passe à l'état `healthy`.

<details>
<summary>Contenu de <code>docker-compose.yml</code>, à coller dans Portainer</summary>

```yaml
# Instance VineNote : un conteneur (serveur + application web) et un volume pour la
# base SQLite et les photos. L'image est téléchargée toute prête, pour les processeurs
# Intel et AMD 64 bits comme pour les ARM 64 bits.
#
#   docker compose up -d
#
# Ce fichier se suffit à lui-même : il se colle tel quel dans une pile Portainer.
# Réglages, tous facultatifs, dans un fichier .env placé à côté de lui (modèle : .env.example)
# ou dans les variables d'environnement de la pile :
#   VINENOTE_BIND  adresse d'écoute sur la machine hôte (127.0.0.1 ; 0.0.0.0 pour le réseau)
#   VINENOTE_PORT  port sur la machine hôte (8080)
#   TRUST_PROXY    true derrière un proxy HTTPS
# Guide : README.md, « Installation ». Pour construire l'image depuis les sources au lieu
# de la télécharger : docker-compose.build.yml.
name: vinenote
services:
  vinenote:
    image: ${VINENOTE_IMAGE:-ghcr.io/surprises-veo/vinenote:2}
    restart: unless-stopped
    init: true
    ports:
      # Par défaut, l'instance n'est joignable que depuis cette machine : tant qu'aucun
      # compte n'existe, la première personne qui l'ouvre en devient l'administrateur.
      - "${VINENOTE_BIND:-127.0.0.1}:${VINENOTE_PORT:-8080}:8080"
    environment:
      TRUST_PROXY: "${TRUST_PROXY:-false}"
      ALLOWED_ORIGINS: "${ALLOWED_ORIGINS:-}"
      RATE_LIMIT_PER_MINUTE: "${RATE_LIMIT_PER_MINUTE:-120}"
      IMPORT_DAILY_ITEM_LIMIT: "${IMPORT_DAILY_ITEM_LIMIT:-10000}"
    volumes:
      - vinenote-data:/data
    # Le serveur n'écrit que dans /data : le reste du conteneur est en lecture seule.
    read_only: true
    tmpfs:
      - /tmp:size=16m
    cap_drop:
      - ALL
    security_opt:
      - no-new-privileges:true
    logging:
      options:
        max-size: "10m"
        max-file: "3"

volumes:
  vinenote-data:
```

</details>

### 2. Créer votre compte

Sur cette même machine, ouvrez `http://localhost:8080` et créez le compte administrateur. Faites-le sans attendre : **tant qu'aucun compte n'existe, la première personne qui ouvre l'instance en devient l'administrateur**. C'est pourquoi elle n'est joignable, par défaut, que depuis la machine qui l'héberge.

Si l'instance tourne sur un serveur sans écran, ouvrez-la d'abord à votre réseau local (`VINENOTE_BIND=0.0.0.0`, voir plus bas), puis créez le compte depuis votre ordinateur, à l'adresse `http://<adresse du serveur>:8080`.

Les autres membres du foyer se créent ensuite dans **Paramètres → Foyer → Ajouter un membre**.

### 3. Installer l'extension

L'extension lit vos pages Amazon Vine et envoie commandes et avis à votre instance. Elle s'installe dans Chrome ou Edge, sur l'ordinateur où vous consultez Amazon.

1. Dans VineNote, ouvrez **Paramètres → Extension et agents IA → Installer l'extension du navigateur**, téléchargez l'archive et décompressez-la. Votre instance fournit l'extension dans sa propre version.
2. Au même endroit, cliquez sur **Créer un jeton d'accès** et choisissez la portée « Extension du navigateur ». Copiez le jeton : il n'est affiché qu'une fois.
3. Dans le navigateur, ouvrez `chrome://extensions` (ou `edge://extensions`), activez le **mode développeur**, puis cliquez sur **Charger l'extension non empaquetée** (« Load unpacked ») et choisissez le dossier décompressé.
4. Cliquez sur l'icône de l'extension, ouvrez **Connexion au serveur**, saisissez l'adresse de l'instance (`http://localhost:8080` si elle tourne sur cet ordinateur) et collez le jeton.
5. Cliquez sur **Enregistrer et vérifier** et acceptez l'accès que demande le navigateur. Cette demande referme la fenêtre de l'extension : rouvrez-la, elle affiche le nom de votre foyer.
6. Connecté à Amazon dans ce navigateur, lancez depuis l'extension l'import des commandes, puis celui des avis. Vos articles apparaissent dans VineNote.

Le détail (reprise d'un import interrompu, limites connues) est dans [extension/README.md](extension/README.md).

### Depuis un autre appareil ou un téléphone

Par défaut, seule la machine qui héberge l'instance peut l'ouvrir. Créez d'abord votre compte, puis choisissez :

- **Sur votre réseau local, en HTTP** : à côté de `docker-compose.yml`, créez un fichier nommé `.env` qui contient la ligne `VINENOTE_BIND=0.0.0.0`, puis relancez `docker compose up -d`. L'instance s'ouvre alors dans un navigateur à l'adresse `http://<adresse de la machine>:8080`. À réserver à un réseau de confiance : en HTTP, mots de passe et jetons circulent en clair.
- **Depuis l'extérieur, en HTTPS** : placez l'instance derrière un proxy HTTPS (celui de votre NAS, Caddy, Traefik, nginx…) qui transmet vers `http://127.0.0.1:8080`, et ajoutez `TRUST_PROXY=true` dans `.env`. Les précautions sont dans [SECURITY.md](SECURITY.md).

Sur un téléphone, ouvrez l'adresse de l'instance dans le navigateur : c'est la même application que sur l'ordinateur. L'application Android, elle, exige HTTPS, et il n'y a pas d'APK à télécharger : elle se compile depuis les sources, voir [App-mobile/README.md](App-mobile/README.md).

## Au quotidien

Les commandes se lancent depuis le dossier `vinenote`.

| Besoin | Comment |
| --- | --- |
| Mettre à jour | `docker compose pull`, puis `docker compose up -d` : les données restent dans le volume. Téléchargez ensuite l'extension de nouveau depuis les paramètres et chargez-la de la même façon : elle remplace l'ancienne et garde ses réglages |
| Arrêter, relancer | `docker compose stop`, puis `docker compose start` |
| Lire le journal | `docker compose logs -f vinenote` |
| Changer un réglage | Créer ou modifier le fichier `.env` à côté de `docker-compose.yml` (adresse et port d'écoute, proxy, limites : voir [.env.example](.env.example)), puis `docker compose up -d` |
| Mot de passe perdu | `docker compose exec vinenote node src/cli.js user reset-password <identifiant>` |

Les données (base SQLite et photos) sont dans le volume `vinenote-data`, monté sur `/data` ; le reste du conteneur est en lecture seule. Pour les sauvegarder, arrêter l'instance le temps de la copie :

```
docker compose stop
docker run --rm --volumes-from "$(docker compose ps -aq vinenote)" -v "$PWD":/sauvegarde alpine tar czf /sauvegarde/vinenote-data.tgz -C /data .
docker compose start
```

## Documentation

- [Extension](extension/README.md) : installation dans Chrome ou Edge, connexion à l'instance, reprise d'un import.
- [Agents IA (MCP)](docs/MCP.md) : outils et configuration de Claude Code, Codex et Antigravity.
- [Application](App-mobile/README.md) : PWA, application Android, tests.
- [Serveur et contrat de l'API](backend/README.md) : configuration, comptes, jetons, routes.
- [Architecture](docs/ARCHITECTURE.md) : composants, fonctionnement de l'application, image Docker.
- [Design system](docs/DESIGN_SYSTEM.md) et [journal des changements](CHANGELOG.md).

## Pour développer

| Dossier | Rôle |
| --- | --- |
| `backend/` | Serveur de l'instance : comptes, articles, photos, import de l'extension, serveur MCP ; sert aussi l'application web |
| `App-mobile/` | Application Flutter : PWA servie par le serveur, et APK Android où l'on saisit l'adresse du serveur |
| `extension/` | Extension Chromium : lit les pages Amazon Vine et envoie les articles au serveur |
| `Dockerfile`, `docker-compose.yml`, `docker-compose.build.yml` | Image unique (serveur + application web), son lancement, sa construction depuis les sources |
| `tools/` | Essai d'installation de l'image, publication de l'image, compilation Android |
| `docs/` | Architecture, design system, guide MCP |

### Construire l'image depuis les sources

Depuis une copie du dépôt, avec Docker :

```
git clone https://github.com/SurPriseS-veo/vinenote.git
cd vinenote
docker compose -f docker-compose.yml -f docker-compose.build.yml up -d --build
```

La première construction compile l'application et télécharge le SDK Flutter : de deux à dix minutes selon la machine et la connexion, et quelques gigaoctets de cache de construction. L'image publiée est fabriquée de la même façon, pour deux architectures, par `tools/release-image.sh`.

### Sans Docker

Outils de référence : Node **24**, Flutter **3.47.4** / Dart **3.13.3**. Les dépendances sont verrouillées.

1. `cd backend` puis `npm ci --omit=dev`.
2. `cd App-mobile` puis `flutter build web --release --no-web-resources-cdn`.
3. Dans `backend/`, copier `.env.example` vers `.env` (sa variable `WEB_DIR` désigne l'application compilée), puis `node --env-file=.env src/server.js`.
4. Ouvrir `http://localhost:8080` : la première personne qui ouvre l'instance crée le compte administrateur.
5. Dans les paramètres, créer un jeton d'accès pour l'extension, puis le saisir dans l'extension avec l'adresse du serveur.

Les données de cet essai sont dans `backend/data/`.

Hors du poste local, placer le serveur derrière un proxy HTTPS : l'application installée l'exige, et ni le mot de passe ni la session ne doivent circuler en clair.

### Tests

| Composant | Commande | Portée |
| --- | --- | --- |
| Serveur | `cd backend && npm ci && npm test` | Vraie base SQLite en mémoire et serveur HTTP local, sans réseau |
| Extension | `cd extension && npm ci && npm test` | Lecture des pages et scans, sans Amazon |
| Application | `cd App-mobile && flutter test` | Faux serveur en mémoire, sans réseau |
| Installation de zéro, sans Docker | `node tools/smoke-test-local.mjs` | Vrai serveur lancé pour l'occasion sur des données jetables, PWA compilée, redémarrage compris |
| Image Docker | `docker build -t vinenote:local . && sh tools/docker-smoke-test.sh vinenote:local` | Installation de zéro dans un conteneur jetable, puis conteneur recréé sur le même volume |
| Guide | `node tools/check-docs.mjs` | Le fichier de lancement reproduit dans ce guide est identique à `docker-compose.yml` |

## Avertissement

VineNote est un projet indépendant, sans lien avec Amazon. « Amazon » et « Amazon Vine » sont des marques de leurs propriétaires. L'extension lit les pages Vine de votre propre compte, dans votre navigateur, à un rythme que vous réglez : vérifiez que cet usage reste compatible avec les conditions du programme, et utilisez-la sous votre responsabilité.

## Sécurité

Une instance contient vos comptes et vos données : gardez-la derrière HTTPS et créez le compte administrateur avant de l'exposer. Pour signaler une faille, utilisez le signalement privé de l'onglet « Security » du dépôt plutôt qu'un ticket public ; voir [SECURITY.md](SECURITY.md).

Aucun secret ne doit entrer dans le dépôt : ni base, ni jeton d'accès, ni clé de signature Android.

## Licence

VineNote est un logiciel libre, distribué sous la licence [GNU Affero General Public License, version 3](LICENSE) (AGPL-3.0). Vous pouvez l'utiliser, l'étudier, le modifier et le redistribuer ; si vous proposez à d'autres une version modifiée, y compris comme service en ligne, vous devez leur en fournir le code source sous la même licence. Il est fourni sans aucune garantie.
