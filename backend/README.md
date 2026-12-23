# API VineNote

Serveur Node de l'instance auto-hébergée. Les données sont dans une base SQLite locale (`DATA_DIR/vinenote.db`), ouverte par le module `node:sqlite` intégré à Node. Seule dépendance npm à l'exécution : le SDK officiel du protocole MCP (`@modelcontextprotocol/server`, avec `@modelcontextprotocol/core` et `zod`).

Le serveur sert lui-même l'application web. L'image Docker du dépôt (`Dockerfile` à la racine) réunit les deux ; son installation est décrite dans le [README](../README.md).

## Configuration et lancement

Node 24 est requis. `npm ci --omit=dev` installe le SDK MCP, puis `node src/server.js` lance le serveur. `npm ci` complet ajoute le client MCP utilisé par les tests. Le programme lit les variables de son environnement, il ne charge pas `.env`.

| Variable | Défaut | Rôle |
| --- | --- | --- |
| `PORT` | `8080` | Port d'écoute |
| `DATA_DIR` | `./data` (`/data` dans l'image Docker) | Dossier de la base (`vinenote.db`) et des photos (`photos/`) ; créé au démarrage. Disque local uniquement, pas de partage réseau (NFS, SMB) |
| `TRUST_PROXY` | `false` | `true` uniquement si l'API n'est joignable que par un proxy qui écrase `X-Forwarded-For` et `X-Forwarded-Proto`. Donne l'adresse réelle du client aux limites de débit et marque le cookie de session `Secure` en HTTPS |
| `ALLOWED_ORIGINS` | vide | Vide : toute extension est acceptée sur l'import. Sinon, origines exactes `chrome-extension://<identifiant>` séparées par des virgules |
| `RATE_LIMIT_PER_MINUTE` | `120` | Requêtes par minute, par adresse puis par jeton d'import (en mémoire : une seule réplique) |
| `IMPORT_DAILY_ITEM_LIMIT` | `10000` | Articles acceptés par jour, tous imports confondus |
| `WEB_DIR` | vide (`/app/web` dans l'image Docker) | Dossier de l'application web (`App-mobile/build/web`). Vide : seule l'API répond |
| `EXTENSION_DIR` | vide (`/app/extension` dans l'image Docker) | Dossier de l'extension du navigateur (`extension`), que les paramètres proposent en téléchargement dans la version de l'instance. Vide : elle n'est pas proposée |

`/healthz` fournit uniquement l'état du processus ; l'image Docker s'en sert pour déclarer l'instance en bonne santé. Le serveur n'écrit que dans `DATA_DIR` : le conteneur peut tourner en lecture seule, sous un compte sans privilège. Le proxy placé devant l'API doit fournir HTTPS et ne pas journaliser les en-têtes `Authorization` et `Cookie`, ni les adresses `/v1/downloads/…` (le lien est à lui seul l'autorisation).

## Application web

Avec `WEB_DIR`, le serveur sert l'application à la même adresse que l'API : c'est ce qui permet la session par cookie, sans jeton lisible par la page. Une adresse sans extension qui n'est ni une route ni un fichier rend `index.html`. Les points d'entrée à nom fixe (`index.html`, `flutter_bootstrap.js`, `manifest.json`…) sont toujours redemandés, les autres fichiers revalidés par `ETag`. La page est servie avec une politique de sécurité stricte (`Content-Security-Policy`) et `Referrer-Policy: no-referrer` (afin qu'aucun lien externe, comme la fiche produit Amazon, ne reçoive l'adresse de votre instance) : seuls les scripts de l'instance s'exécutent, sans script dans la page, et les seules images tierces admises sont les vignettes des serveurs d'images d'Amazon. Compiler l'application avec `flutter build web --release --no-web-resources-cdn` pour qu'elle ne télécharge rien d'un serveur tiers au démarrage. Les fichiers statiques ne comptent pas dans la limite de débit de l'API.

## Premier lancement

Tant qu'aucun compte n'existe, `GET /v1/status` répond `{setupRequired:true}` et `POST /v1/setup` crée le compte administrateur : **la première personne qui ouvre l'application prend l'instance**. Le serveur le rappelle dans son journal au démarrage. Créer ce compte avant d'exposer l'instance sur Internet. Une fois un compte créé, `/v1/setup` répond 409.

## Base de données

Le schéma est versionné dans `src/db.js` (`PRAGMA user_version`) : chaque migration est appliquée une seule fois au démarrage, dans une transaction. Ne jamais modifier une migration publiée, en ajouter une. Une base créée par une version plus récente est refusée au démarrage.

| Table | Contenu |
| --- | --- |
| `items` | Un article par ASIN : données Amazon, statut, note, points forts/faibles (JSON), brouillon d'avis, devenir |
| `photos` | Une ligne par photo : article, auteur de l'envoi, taille, date. Le fichier est dans `DATA_DIR/photos` |
| `users` | Membres du foyer : nom d'utilisateur, nom affiché, empreinte scrypt du mot de passe, rôle `admin` ou `member` |
| `sessions` | Sessions de l'application : empreinte du jeton, membre, échéance |
| `api_tokens` | Jetons d'accès : nom, portée, empreinte SHA-256, propriétaire, dernière utilisation |
| `import_usage` | Nombre d'articles importés par jour |
| `settings` | Données uniques de l'instance en JSON (`householdName`, `aiReviewPrompt`, `accountStats`, configuration facultative `geminiApiKey` / `geminiModel`) |

Les dates sont des chaînes ISO 8601 UTC (`2026-11-30T14:05:09.123Z`), lisibles dans n'importe quel outil SQLite. Les contraintes des tables refusent un ASIN, une date, un statut ou une note mal formés, y compris écrits par un autre outil. Aucun mot de passe ni jeton n'est stocké en clair. Sauvegarde : arrêter le conteneur puis copier tout `DATA_DIR` (base et dossier `photos/`). À chaud : `sqlite3 vinenote.db ".backup copie.db"` pour la base, puis copier `photos/`.

## Comptes et sessions

Une instance est un foyer. L'administrateur crée les comptes des membres et leur donne un mot de passe initial, que chacun change ensuite. Il reste toujours au moins un administrateur.

- **Identifiant** : 3 à 32 caractères parmi lettres minuscules, chiffres, `.`, `-`, `_` (la casse saisie est ignorée). **Mot de passe** : 10 à 200 caractères, sans règle de composition.
- **Empreinte** : scrypt (N=32768, r=8, p=3, sel par compte), paramètres enregistrés avec l'empreinte ; relevés dans `src/accounts.js`, ils s'appliquent à la connexion suivante.
- **Essais** : dix mots de passe refusés par quart d'heure, par adresse et par compte visé, puis 429. Un identifiant inconnu reçoit la même réponse qu'un mot de passe faux, après le même calcul.
- **Session du navigateur** (PWA) : cookie `vinenote_session`, `HttpOnly`, `SameSite=Strict`, 30 jours glissants. Le jeton n'est jamais remis au JavaScript de la page. Toute requête autre que `GET` faite avec ce cookie doit porter l'en-tête `Origin` de l'instance, ce que le navigateur fait de lui-même ; sinon 403.
- **Session d'une application installée** (APK) : `POST /v1/auth/login` avec `mode:"token"` renvoie un jeton `vns_…` à envoyer en `Authorization: Bearer`, sans cookie.
- Changer son mot de passe déconnecte ses autres appareils ; un mot de passe remis par l'administrateur, ou une suppression de compte, déconnecte partout et révoque les jetons d'accès du membre.

Mot de passe perdu, sans autre administrateur :

```
node src/cli.js user list
node src/cli.js user reset-password alice
```

## Jetons d'accès

Un jeton a la forme `vnt_` suivi de 64 caractères hexadécimaux. Il n'est affiché qu'à sa création ; la base n'en garde que l'empreinte. Un jeton perdu se révoque et se remplace. Chaque membre gère les siens (20 au plus) depuis l'application ; l'administrateur les voit et les révoque tous.

| Portée | Usage |
| --- | --- |
| `import` | Extension du navigateur : routes `/v1/import/*` |
| `read` | Agent MCP en lecture |
| `write` | Agent MCP en lecture et rédaction |

```
node src/cli.js token create --name "Extension" --scope import
node src/cli.js token list
node src/cli.js token revoke 3
```

En Docker, préfixer par `docker compose exec vinenote`. Un jeton créé en ligne de commande n'appartient à aucun membre.

## Photos et export

Une photo est un fichier JPEG de 5 Mio au plus, dix par article, enregistré sous `DATA_DIR/photos/<2 premiers caractères>/<identifiant>.jpg`. L'identifiant est tiré par le serveur ; aucun nom de fichier ne vient d'un client. La base fait foi : une photo existe si sa ligne existe. Un fichier resté sans ligne après un arrêt brutal est retiré au démarrage puis une fois par jour, s'il a plus d'une heure.

Les photos ne sont servies qu'aux membres connectés, avec `X-Content-Type-Options: nosniff`, et peuvent rester en cache dans le navigateur : un identifiant ne désigne jamais un autre contenu.

**Nettoyage.** Il n'y a pas de purge automatique. L'administrateur demande d'abord un aperçu (`GET /v1/photos/cleanup?days=180`), puis supprime (`POST`) les photos des articles dont l'avis est validé depuis plus de `days` jours, 30 au moins. Les fiches, notes et brouillons restent ; `photosPurgedAt` garde la date du nettoyage sur l'article, et s'efface si une photo y est renvoyée.

**Export.** `GET /v1/export` écrit au fil de l'eau, sans fichier temporaire, une archive ZIP lisible sans VineNote : `export.json` (date, auteur, compteurs), `foyer.json`, `articles.json` et `photos/<ASIN>/<rang>-<identifiant>.jpg`. Elle ne contient ni compte, ni mot de passe, ni jeton. Un fichier photo absent du disque est listé dans `photos-manquantes.json`. Limites du format : 65 535 fichiers et 4 Gio. Un seul export à la fois.

## Routes de l'application

Corps et réponses en JSON. Session requise sauf mention contraire ; « admin » : réservé à l'administrateur.

| Route | Rôle |
| --- | --- |
| GET `/v1/status` | Public. `{setupRequired}` |
| POST `/v1/setup` | Public, une seule fois. `{username, password, displayName?, householdName?}` → crée l'administrateur et ouvre sa session |
| POST `/v1/auth/login` | Public. `{username, password, mode?, label?}` → `{user}` et cookie, ou `{user, token, expiresAt}` avec `mode:"token"` |
| POST `/v1/auth/logout` | Ferme la session courante |
| GET `/v1/me` | `{user, household}` |
| PATCH `/v1/me` | `{displayName}` |
| POST `/v1/me/password` | `{currentPassword, newPassword}` |
| GET, POST `/v1/users` | Admin. Liste ; création `{username, password, displayName?, role?}` |
| PATCH, DELETE `/v1/users/{id}` | Admin. `{displayName?, role?, password?}` ; suppression (pas de soi-même) |
| GET, POST `/v1/tokens` | Ses jetons (tous pour l'administrateur) ; création `{name, scope}` → jeton affiché une fois |
| DELETE `/v1/tokens/{id}` | Révocation |
| GET `/v1/household` | `{name, aiReviewPrompt, geminiConfigured, geminiModel, geminiKeyHint, accountStats}` (la clé API Gemini n'est jamais renvoyée) |
| PATCH `/v1/household` | Admin. `{name?, aiReviewPrompt?}` |
| PATCH `/v1/ai-config` | Admin. `{apiKey?, model?}` : enregistre, met à jour ou efface (`apiKey:""`) la clé API Gemini et le modèle utilisé pour la génération directe |
| POST `/v1/ai-config/test` | Admin. `{apiKey?, model?}` : vérifie la connexion à l'API Gemini (avec la clé saisie ou celle enregistrée) |
| POST `/v1/ai-config/models` | Admin. `{apiKey?}` : liste en direct les modèles Gemini compatibles (`generateContent`) accessibles avec la clé saisie ou enregistrée |
| GET `/v1/items` | `?status=&pendingOnly=true&aiReviewRequestedOnly=true&aiReviewReadyOnly=true&disposition=&search=&limit=&cursor=&updatedSince=` → `{items, nextCursor}`, du plus récent au plus ancien ; 50 par page, 200 au plus |
| GET `/v1/items/counts` | `{total, ordered, received, testing, reviewed, validated, aiReviewRequested, aiReviewReady, updatedAt}` ; `updatedAt` est la date de la dernière écriture d'un article |
| GET `/v1/items/{asin}` | Un article |
| PATCH `/v1/items/{asin}/review` | `{reviewDraft?, aiReview?, rating?, pros?, cons?}` : seuls les champs fournis changent |
| PATCH `/v1/items/{asin}/ai-review` | `{requested?, prompt?, aiReview?}` : demande d'avis IA (file d'attente), consigne ponctuelle ou retouche du texte généré |
| POST `/v1/items/{asin}/ai-review/generate` | `{prompt?}` : génère directement l'avis via l'API Gemini configurée (notes, note `/5`, points forts/faibles, photos JPEG et consignes), enregistre le texte dans `aiReview` sans toucher à `reviewDraft` et clôt une éventuelle demande en file |
| PATCH `/v1/items/{asin}/status` | `{status}` ; la première validation fixe `validatedAt` |
| PATCH `/v1/items/{asin}/disposition` | `{disposition, resalePrice?, resalePlatform?, dispositionDate?, dispositionRecipient?}` : remplace l'ensemble |
| POST `/v1/items/{asin}/photos` | Corps : le fichier, avec `Content-Type: image/jpeg` → l'article et ses photos |
| GET `/v1/photos/{id}` | Le fichier JPEG ; `?download=1` force le téléchargement |
| DELETE `/v1/photos/{id}` | Supprime la photo → l'article |
| GET `/v1/photos/usage` | `{photos, bytes}` pour toute l'instance |
| GET `/v1/photos/cleanup?days=` | Admin. Aperçu : `{days, photos, bytes, items}` |
| POST `/v1/photos/cleanup` | Admin. `{days}` → mêmes compteurs après suppression, et `leftover` (fichiers que le disque a refusé de supprimer) |
| GET `/v1/export` | Archive ZIP du foyer |
| GET `/v1/extension` | `{version}` de l'extension du navigateur que l'instance fournit ; 404 si elle n'en fournit pas |
| GET `/v1/extension/archive` | Archive ZIP de cette extension : son manifeste et les fichiers que le navigateur charge, à la racine |
| POST `/v1/photos/{id}/download`, POST `/v1/export/download`, POST `/v1/extension/download` | `{path, expiresInSeconds}` : lien de téléchargement temporaire (voir ci-dessous) |
| GET `/v1/downloads/{ticket}` | Public. Le fichier désigné par le lien ; 410 une fois expiré |

**Suivre les changements.** L'application relit `/v1/items/counts` toutes les vingt secondes tant qu'elle est affichée. Quand `updatedAt` a changé (import de l'extension, autre appareil, agent), elle demande `/v1/items?updatedSince=<ancien updatedAt>` : les articles écrits à cette date ou après, sans autre filtre. La borne est incluse, pour qu'une écriture tombée dans la même milliseconde que le repère ne soit jamais perdue. Format exact attendu : `2026-11-30T14:05:09.123Z`.

**Liens temporaires.** L'application installée confie ses téléchargements au système, qui ne porte pas la session. Elle demande donc un lien valable deux minutes, tiré au hasard (256 bits) et gardé en mémoire : il disparaît au redémarrage du serveur. Un lien d'export ne sert qu'une fois ; un lien de photo reste lisible pendant ses deux minutes. Trente liens en cours par membre au plus, puis 429. Le navigateur, lui, télécharge directement avec sa session.

Chaque article porte `photos` (`[{id, sizeBytes, createdAt}]`, de la plus ancienne à la plus récente) et `photosPurgedAt`. `search` cherche dans les titres de tout le foyer (casse ignorée pour les lettres sans accent) ou un ASIN exact. Bornes : 20 points forts et 20 points faibles de 500 caractères, brouillon de 20 000 caractères, note de 0 à 5. Une modification identique à l'existant n'écrit rien ; toute écriture met `updatedAt` à jour.

## Serveur MCP (agents IA)

`POST /mcp`, avec `Authorization: Bearer <jeton read ou write>`, sert le protocole MCP en Streamable HTTP sans session. `GET` et `DELETE` répondent 405. Le guide d'utilisation et la configuration de Claude Code, Codex et Antigravity sont dans [docs/MCP.md](../docs/MCP.md).

| Outil | Portée | Rôle |
| --- | --- | --- |
| `search_items` | `read` | Liste filtrée et paginée, une ligne courte par article |
| `get_item` | `read` | Fiche complète d'un article (et nombre de photos) |
| `get_item_photos` | `read` | Photos JPEG d'un article au format image MCP, paginées |
| `get_summary` | `read` | Chiffres du foyer, sur toute la période ou entre deux dates de commande |
| `save_review` | `write` | Brouillon d'avis, note, points forts et faibles ; renvoie l'ancienne valeur |

Le SDK (`src/mcp.js`) sert les deux générations du protocole avec les mêmes outils. Un outil d'écriture n'est enregistré que pour un jeton `write`. Les arguments sont validés deux fois : par le schéma JSON de l'outil, puis par les mêmes fonctions que les routes de l'application. Le routeur vérifie le jeton avant d'appeler le SDK et ne lui transmet ni l'en-tête `Authorization` ni les cookies. Une erreur attendue (article introuvable, valeur hors bornes) revient à l'agent comme échec de l'outil ; une panne imprévue ne lui renvoie aucun détail, seul le journal du serveur en garde le code.

## Import de l'extension

Routes relatives à `/v1/import`, avec `Authorization: Bearer <jeton import>`. ASIN : 10 caractères A–Z/0–9. Corps JSON de 256 Kio au plus ; lots de 1 à 100 articles uniques.

| Route | Entrée | Réponse |
| --- | --- | --- |
| GET `/status` | — | `{household}` : nom du foyer, pour vérifier l'adresse et le jeton saisis dans l'extension |
| GET `/asins?after=ASIN` | Curseur facultatif | `{asins, nextCursor}` ; 500 identifiants au plus |
| POST `/orders` | `{items:[{asin,title,imageUrl?,orderDate,price?}]}` | `{acceptedCount,insertedCount,updatedCount,unchangedCount}` |
| POST `/reviews` | `{items:[{asin,isApproved,title?,imageUrl?,orderDate?,qualityRating?,reviewStatusText?,reviewUrl?}]}` | Mêmes compteurs |
| POST `/pending` | `{asins:[…]}` : liste Amazon complète des avis à rédiger (5 000 au plus) | `{pendingCount,receivedCount,reviewedCount}` |
| POST `/stats` | `{stats:{tier?,sinceDate?,evaluationPeriod?,periodStartDate?,periodEndDate?,reviewRatio?,reviewRatioTarget?,insightScore?,mediaPercentage?,taxYear?,taxAmount?,daysRemaining?,totalReviews?,reviewsTarget?}}` | `{updated}` |

Les dates doivent être ISO 8601. Une nouvelle commande exige un titre et sa date réelle. Un avis portant sur un article inconnu exige sa date, sinon 409 : scanner les commandes d'abord. Les URL d'images sont limitées aux domaines d'images Amazon, les liens d'avis aux domaines Amazon reconnus. Tout champ inconnu est refusé : un import ne peut écrire ni brouillon, ni note, ni statut arbitraire.

Un lot est atomique : une erreur sur un article n'en écrit aucun. Un second import identique ne réécrit aucun article ni sa date de mise à jour. Seule une preuve explicite `isApproved:true` valide un avis, et la première date de validation est conservée lors des rescans. `/pending` passe en « Reçu » les articles présents dans la liste, et en « Avis rédigé » ceux qui y avaient été vus puis en ont disparu ; un article jamais listé n'est pas touché.

## Erreurs

`{error:"message"}` avec 400 (validation), 401 (session ou jeton absent, inconnu, expiré ou révoqué), 403 (rôle ou portée insuffisants, origine refusée), 404, 405, 409 (conflit), 413/415 (corps), 429 (limite ; `Retry-After`), 500 (échec interne, sans détail).

Une requête portant un en-tête `Origin` n'est acceptée que si elle vient de l'instance elle-même, ou d'une extension pour les routes d'import. Un corps JSON doit être en UTF-8, sinon 400.

## Tests

`npm test` lance les tests sur une vraie base SQLite en mémoire et sur un serveur HTTP local, sans réseau : schéma et migrations, comptes et sessions, jetons, routes de l'application, import, rapprochement des avis à rédiger, liste paginée, modifications des membres, photos sur un dossier temporaire, nettoyage, export, serveur MCP interrogé par le client officiel du SDK dans les deux générations du protocole, service de l'application web (chemins, cache, politique de sécurité), et vrai service worker de l'extension (`extension/scripts`) exécuté face au serveur.

`node tools/smoke-test.mjs install` puis `verify` (depuis la racine du dépôt) jouent une installation de zéro contre une instance qui tourne : premier compte, jeton, import, avis, photo, export, serveur MCP, puis vérification après redémarrage. La CI les joue dans l'image Docker (`tools/docker-smoke-test.sh`). À réserver à une instance jetable : le scénario crée un compte.
