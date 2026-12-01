# VineNote

Carnet de suivi Amazon Vine à héberger soi-même : commandes, avis, photos et devenir des produits d'un foyer, sans service cloud. Les données sont dans une base SQLite et un dossier de photos sur votre serveur.

- **Import depuis Amazon Vine** : une extension de navigateur lit vos pages Vine (commandes, avis à rédiger, avis approuvés, statut du compte) et les envoie à votre instance.
- **Suivi** : statut de chaque article (commandé, reçu, en test, avis rédigé, validé), valeur des commandes, devenir des produits (conservé, vendu, donné).
- **Avis** : brouillon, note, points forts et points faibles enregistrés automatiquement, photos du test.
- **Foyer** : plusieurs membres sur une même instance, depuis le navigateur ou l'application Android.
- **Agents IA** : un serveur MCP permet à Claude Code, Codex ou Antigravity de lire vos articles et de préparer des brouillons d'avis.
- **Vos données chez vous** : export ZIP, nettoyage des anciennes photos, aucune publicité, aucun compte tiers.

| Dossier | Rôle |
| --- | --- |
| `backend/` | Serveur de l'instance : comptes, articles, photos, import de l'extension, serveur MCP ; sert aussi l'application web |
| `App-mobile/` | Application Flutter : PWA servie par le serveur, et APK Android où l'on saisit l'adresse du serveur |
| `extension/` | Extension Chromium : lit les pages Amazon Vine et envoie les articles au serveur |
| `Dockerfile`, `docker-compose.yml` | Image unique (serveur + application web) et son lancement |
| `tools/` | Essai d'installation de l'image, compilation Android |
| `docs/` | Architecture, design system, guide MCP |

## Installer avec Docker

Il faut Docker et son extension Compose. Depuis une copie du dépôt :

```
docker compose up -d --build
```

La première construction compile l'application et télécharge le SDK Flutter : compter plusieurs minutes, et quelques gigaoctets de cache de construction. L'instance répond ensuite sur `http://localhost:8080`.

1. Ouvrir cette adresse et créer le compte administrateur. **Tant qu'aucun compte n'existe, la première personne qui ouvre l'instance en devient l'administrateur** : c'est pourquoi elle n'est joignable, par défaut, que depuis la machine qui l'héberge.
2. Dans **Paramètres → Extension et agents IA**, créer un jeton d'accès, puis le saisir dans l'extension avec l'adresse de l'instance.

| Besoin | Comment |
| --- | --- |
| Régler l'instance | Copier `.env.example` vers `.env` : adresse et port d'écoute, proxy, limites |
| Y accéder depuis d'autres appareils | La placer derrière un proxy HTTPS, avec `TRUST_PROXY=true` : l'application Android exige HTTPS. Sur un réseau local de confiance, `VINENOTE_BIND=0.0.0.0` l'ouvre en HTTP, pour la PWA seulement |
| Mettre à jour | `git pull`, puis `docker compose up -d --build` : les données restent dans le volume |
| Lire le journal | `docker compose logs -f vinenote` |
| Mot de passe perdu | `docker compose exec vinenote node src/cli.js user reset-password <identifiant>` |

Les données (base SQLite et photos) sont dans le volume `vinenote-data`, monté sur `/data` ; le reste du conteneur est en lecture seule. Pour les sauvegarder, arrêter l'instance le temps de la copie :

```
docker compose stop
docker run --rm --volumes-from "$(docker compose ps -aq vinenote)" -v "$PWD":/sauvegarde alpine tar czf /sauvegarde/vinenote-data.tgz -C /data .
docker compose start
```

## Développer sans Docker

Outils de référence : Node **24**, Flutter **3.47.4** / Dart **3.13.3**. Les dépendances sont verrouillées.

1. `cd backend` puis `npm ci --omit=dev`.
2. `cd App-mobile` puis `flutter build web --release --no-web-resources-cdn`.
3. Dans `backend/`, copier `.env.example` vers `.env` (sa variable `WEB_DIR` désigne l'application compilée), puis `node --env-file=.env src/server.js`.
4. Ouvrir `http://localhost:8080` : la première personne qui ouvre l'instance crée le compte administrateur.
5. Dans les paramètres, créer un jeton d'accès pour l'extension, puis le saisir dans l'extension avec l'adresse du serveur.

Les données de cet essai sont dans `backend/data/`.

Hors du poste local, placer le serveur derrière un proxy HTTPS : l'application installée l'exige, et ni le mot de passe ni la session ne doivent circuler en clair.

## Tests

| Composant | Commande | Portée |
| --- | --- | --- |
| Serveur | `cd backend && npm ci && npm test` | Vraie base SQLite en mémoire et serveur HTTP local, sans réseau |
| Extension | `cd extension && npm ci && npm test` | Lecture des pages et scans, sans Amazon |
| Application | `cd App-mobile && flutter test` | Faux serveur en mémoire, sans réseau |
| Installation de zéro, sans Docker | `node tools/smoke-test-local.mjs` | Vrai serveur lancé pour l'occasion sur des données jetables, PWA compilée, redémarrage compris |
| Image Docker | `docker build -t vinenote:local . && sh tools/docker-smoke-test.sh vinenote:local` | Installation de zéro dans un conteneur jetable, puis conteneur recréé sur le même volume |

## Documentation

- [Architecture](docs/ARCHITECTURE.md) : composants, fonctionnement de l'application, image Docker.
- [Serveur et contrat de l'API](backend/README.md) : configuration, comptes, jetons, routes.
- [Agents IA (MCP)](docs/MCP.md) : outils et configuration de Claude Code, Codex et Antigravity.
- [Extension](extension/README.md) : installation dans Chrome ou Edge, connexion à l'instance.
- [Application](App-mobile/README.md) : PWA, application Android, tests.
- [Design system](docs/DESIGN_SYSTEM.md) et [journal des changements](CHANGELOG.md).

## Avertissement

VineNote est un projet indépendant, sans lien avec Amazon. « Amazon » et « Amazon Vine » sont des marques de leurs propriétaires. L'extension lit les pages Vine de votre propre compte, dans votre navigateur, à un rythme que vous réglez : vérifiez que cet usage reste compatible avec les conditions du programme, et utilisez-la sous votre responsabilité.

## Sécurité

Une instance contient vos comptes et vos données : gardez-la derrière HTTPS et créez le compte administrateur avant de l'exposer. Pour signaler une faille, utilisez le signalement privé de l'onglet « Security » du dépôt plutôt qu'un ticket public ; voir [SECURITY.md](SECURITY.md).

Aucun secret ne doit entrer dans le dépôt : ni base, ni jeton d'accès, ni clé de signature Android.

## Licence

VineNote est un logiciel libre, distribué sous la licence [GNU Affero General Public License, version 3](LICENSE) (AGPL-3.0). Vous pouvez l'utiliser, l'étudier, le modifier et le redistribuer ; si vous proposez à d'autres une version modifiée, y compris comme service en ligne, vous devez leur en fournir le code source sous la même licence. Il est fourni sans aucune garantie.
