# Architecture de VineNote

VineNote est une application à héberger soi-même : un serveur, une base SQLite et un dossier de photos, sans service cloud. Une instance sert un foyer.

| Sujet | Choix |
| --- | --- |
| Données | SQLite (`node:sqlite`) dans le volume `DATA_DIR` |
| Comptes | Comptes locaux ; une instance = un foyer, le premier compte est administrateur |
| Photos | Fichiers sur le volume local, servis par l'API ; nettoyage à la demande |
| Extension | Adresse du serveur + jeton d'accès `import` |
| Agents IA | Serveur MCP `/mcp` (Streamable HTTP, jetons `read` ou `write`) + génération directe facultative via l'API Gemini |
| Livraison | Une image Docker publiée pour amd64 et arm64 (l'API sert la PWA), un `docker-compose.yml` |
| Clients | PWA servie par l'instance ; APK où l'on saisit l'adresse du serveur ; sans publicité |

```mermaid
flowchart LR
    Amazon[Pages Amazon Vine] --> Extension[Extension Chromium]
    Extension -->|jeton import| API[API Node]
    App[PWA / APK Flutter] -->|session locale| API
    Agents[Claude Code, Codex, Antigravity] -->|MCP, jeton read ou write| API
    API --> DB[(SQLite)]
    API --> Photos[(Photos, volume local)]
```

Serveur MCP et génération IA directe : par MCP (`/mcp`), c'est l'agent qui rédige (résumé, avis) avec son propre modèle, sans clé d'API d'IA sur le serveur (lecture et rédaction d'avis uniquement, ni suppression ni gestion des comptes : les titres des articles viennent d'Amazon et pourraient contenir des instructions destinées à l'agent). En complément facultatif, l'administrateur peut configurer une clé API Gemini dans les paramètres (stockée uniquement dans `settings`, jamais renvoyée aux clients ni incluse dans l'export ZIP) pour générer un avis en un clic depuis chaque fiche via `backend/src/gemini.js` (`fetch` natif Node 24, sans dépendance npm ajoutée). Outils, jetons et configuration des trois agents : [MCP.md](MCP.md).

## Serveur

Le serveur tient en quelques modules de `backend/src/` : `db.js` (schéma et migrations), `accounts.js` (qui appelle : comptes, sessions, jetons d'accès), `store.js` (ce sur quoi on agit : articles, imports, réglages), `photos.js` (fichiers JPEG de `DATA_DIR/photos` et leur nettoyage), `export.js` et `zip.js` (archive du foyer), `mcp.js` (outils offerts aux agents, sur le SDK officiel), `gemini.js` (client facultatif de génération directe via l'API Gemini en `fetch` natif), `static.js` (application web servie à la même adresse avec `Referrer-Policy: no-referrer`), `routes.js` (table des routes et qui peut les appeler), `http.js` (origines, limites de débit, authentification, erreurs) et `cli.js` (dépannage en ligne de commande). Le contrat, les tables et les règles de session sont décrits dans [backend/README.md](../backend/README.md).

Les photos sont des fichiers JPEG dans `DATA_DIR/photos`, une ligne par photo dans la base. Le nettoyage, lancé par l'administrateur après un aperçu, supprime les photos des articles dont l'avis est validé depuis plus de X jours (30 au moins) ; les fiches et leurs textes restent. Il n'y a pas de purge automatique.

L'instance fournit elle-même l'extension, dans sa propre version : les paramètres la proposent en téléchargement, prête à être chargée dans le navigateur. L'extension n'a pas de serveur imposé : l'utilisateur saisit l'adresse de son instance et un jeton de portée `import`, et le navigateur ne lui accorde l'accès qu'à cette adresse. Un test du serveur exécute le vrai service worker de l'extension face à l'API, pour que les deux côtés du contrat d'import ne puissent pas diverger.

Le premier compte se crée par un écran libre tant qu'aucun compte n'existe : la première personne qui ouvre l'instance en devient l'administrateur.

## Application (PWA et APK)

Une seule application Flutter (`App-mobile/`) pour le navigateur et pour Android. Elle ne parle qu'au serveur de l'instance : ni compte tiers, ni publicité, ni stockage externe.

| Dossier de `lib/` | Rôle |
| --- | --- |
| `core/api/api_client.dart` | Seul accès HTTP au serveur : adresse, session, erreurs (`ApiException`) |
| `core/services/auth_service.dart` | Session et état de l'instance (`AuthStage`) |
| `core/services/items_service.dart`, `items_feed.dart` | Articles : pages, compteurs, modifications, suivi des changements |
| `core/services/photo_service.dart`, `account_service.dart` | Photos ; membres, jetons, nettoyage, export |
| `ui/screens/` | Entrée (`auth_screen`), liste et fiche (`responsive_layout`), réglages (`settings_screen`) |
| `ui/widgets/` | Fiche, éditeurs, galerie, formulaires et boîtes de dialogue |

**Session.** `main.dart` ouvre l'écran qui correspond à l'état de la session : attente, adresse du serveur, premier compte, connexion, serveur injoignable, ou l'application.

- *Navigateur.* La PWA est servie par l'API, à la même adresse : la session est un cookie `HttpOnly` que le code de l'application ne lit jamais et qu'il ne stocke nulle part.
- *Application installée.* L'utilisateur saisit l'adresse de son serveur (HTTPS exigé ; HTTP seulement en version de développement). L'adresse est gardée dans les préférences, le jeton de session dans le coffre du système (`flutter_secure_storage`), et l'application est exclue des sauvegardes Android (`allowBackup="false"`).
- Quand le serveur ne reconnaît plus la session, l'appareil l'oublie, les écrans ouverts (réglages, fiche) se referment et la connexion est redemandée.

**Listes.** Une liste est chargée page par page, du plus récent au plus ancien, par le curseur du serveur. Tant que l'application est affichée, elle relit toutes les vingt secondes les compteurs du foyer, qui portent la date de la dernière écriture d'un article. Quand cette date change (import de l'extension, autre appareil, agent), la liste affichée demande les seuls articles écrits depuis, sans filtre, et les fait entrer, changer ou sortir selon son propre filtre ; au-delà de mille articles changés, elle se recharge. Une modification faite sur l'appareil s'applique tout de suite, sans attendre le serveur. Les trois derniers filtres consultés gardent leurs pages en mémoire : seul celui qui est affiché suit le serveur, les autres rattrapent leur retard quand on y revient. Quand l'application passe en arrière-plan, ce suivi s'arrête ; il reprend à son retour par une relecture immédiate.

La recherche et les synthèses portent sur les articles chargés et le signalent ; « Tout charger » lit les pages restantes. Les brouillons d'avis sont enregistrés après une courte pause, un envoi à la fois, avec un dernier envoi à la fermeture et une reprise visible en cas d'échec.

**Photos.** L'application réduit la photo (1200 px, JPEG 75 %) puis l'envoie au serveur, qui renvoie l'article à jour. Les vignettes sont demandées par leur identifiant, avec la session. Pour télécharger, le navigateur utilise sa session ; l'application installée, qui confie le téléchargement au système, demande au serveur un lien valable deux minutes.

**Appels à des tiers.** Compilée avec `--no-web-resources-cdn`, la PWA charge son moteur depuis l'instance, et son interface n'utilise que les polices et les icônes qu'elle embarque : aucun emoji. Avec des textes en caractères courants, elle ne contacte que l'instance. Deux sources tierces restent permises par la politique de sécurité de la page : les vignettes des serveurs d'images d'Amazon, et `fonts.gstatic.com`, où le moteur Flutter télécharge une police de secours quand un texte affiché contient un caractère absent des polices embarquées (crochets 【】 d'un titre venu d'Amazon, étoiles ★, idéogrammes, emoji saisi dans un avis). Retirer cette origine de la politique (`backend/src/static.js`) supprime ces appels ; ces caractères s'affichent alors comme des cases vides. L'application Android utilise les polices du téléphone et n'est pas concernée.

## Livraison

**Une image, un volume.** Le `Dockerfile` à la racine construit tout depuis les sources : une première étape compile l'application web avec le SDK Flutter pris à une révision vérifiée, une deuxième installe les dépendances du serveur, la dernière réunit le tout sur Node (Alpine), avec les fichiers de l'extension du navigateur. Les deux premières tournent sur la machine de construction et la dernière ne lance aucune commande : l'image se construit pour amd64 comme pour arm64, sans émulation. Le serveur tourne sous un compte sans privilège ; le code et l'application appartiennent à root, il ne peut pas les modifier. Il n'écrit que dans `/data` (base SQLite et photos), qui est le seul volume.

`docker-compose.yml` télécharge l'image publiée (`docker-compose.build.yml` la construit depuis les sources) et lance ce conteneur en lecture seule, sans aucune capacité Linux, avec `no-new-privileges`. Par défaut, le port n'est publié que sur `127.0.0.1` : tant qu'aucun compte n'existe, la première personne qui ouvre l'instance en devient l'administrateur, et l'exposer au réseau doit donc être un choix (`VINENOTE_BIND` dans `.env`). HTTPS est apporté par un proxy placé devant l'instance, avec `TRUST_PROXY=true`.

**Essai d'installation de zéro.** `tools/smoke-test.mjs` joue contre une instance qui vient de démarrer : application web servie avec sa politique de sécurité, premier compte, connexion, jeton d'accès, import par l'extension, avis, photo, export, serveur MCP. `tools/docker-smoke-test.sh` le lance dans l'image, avec les protections du `docker-compose.yml`, puis supprime le conteneur, le recrée sur le même volume et vérifie que tout est encore là. La CI le joue à chaque poussée ; `node tools/smoke-test-local.mjs` le joue sans Docker, contre un serveur lancé pour l'occasion.

La CI lance les tests du serveur et de l'extension, l'analyse, les tests et la compilation web de l'application, puis construit l'image, joue l'essai d'installation et, si le runner dispose de Compose, démarre l'instance avec `docker-compose.yml`. Elle ne publie rien et ne déclenche aucun déploiement. Un second flux, pour une étiquette de version, construit l'image pour amd64 et arm64 (`tools/release-image.sh`), joue l'essai d'installation sur une machine de chaque architecture, puis pousse ces mêmes images sur le registre de conteneurs de GitHub ; sur la branche, il fait le même essai à blanc quand la fabrication de l'image change. Sans Docker, la PWA se sert en donnant `WEB_DIR` au serveur.

La signature Android de distribution exige une vraie clé privée configurée hors Git (`App-mobile/android/key.properties`) ; la clé de développement n'est jamais utilisée pour distribuer l'application.
