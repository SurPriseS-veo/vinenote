# Extension VineNote

Extension Chromium Manifest V3, Chrome ou Edge 120 et plus récents. Elle lit les pages Amazon Vine et envoie commandes et avis au serveur VineNote que vous hébergez.

## Installation et connexion

1. Télécharger l'extension depuis VineNote, qui la fournit dans sa propre version : **Paramètres → Extension et agents IA → Installer l'extension du navigateur**, puis décompresser l'archive. Depuis une copie du dépôt, ce dossier convient tel quel. Ouvrir `chrome://extensions`, activer le mode développeur, puis **Charger l'extension non empaquetée** et choisir le dossier.
2. Créer un jeton d'accès dans VineNote : **Paramètres → Extension et agents IA → Créer un jeton d'accès**, portée « Extension du navigateur ». Le jeton n'est affiché qu'une fois. (En ligne de commande : `node src/cli.js token create --name "Extension" --scope import` dans le dossier `backend`.)
3. Dans le popup, ouvrir **Connexion au serveur**, saisir l'adresse de l'instance (`https://vinenote.exemple.fr`, ou `http://localhost:8080` pour un essai local) et coller le jeton.
4. **Enregistrer et vérifier** : le navigateur demande l'autorisation d'accéder à cette adresse. Cette demande referme le popup : acceptez-la, puis rouvrez l'extension, qui interroge le serveur et affiche le nom du foyer joint.
5. Lancer d'abord l'import des commandes, puis les avis. Un avis inconnu sans date de commande exige un import préalable des commandes.

L'extension ne déclare aucun serveur à l'avance : l'accès à l'adresse saisie est demandé au moment de l'enregistrement, pour cette adresse seulement. Une adresse en HTTP hors du poste est acceptée pour un réseau local, avec un avertissement : le jeton y circule en clair.

Côté serveur, toute extension est acceptée par défaut, puisque c'est le jeton qui authentifie. Pour n'accepter que l'extension VineNote, renseigner son identifiant dans `ALLOWED_ORIGINS=chrome-extension://llingakjpdalhlgnedpeameecpkdnoce`.

L'extension porte une identité fixe : la clé publique de son manifeste (`key`) donne au navigateur le même identifiant, `llingakjpdalhlgnedpeameecpkdnoce`, quel que soit le dossier d'où elle est chargée. Ses réglages sont donc conservés d'une version à l'autre, même décompressée ailleurs. Cette clé ne doit jamais changer : tous les utilisateurs perdraient leurs réglages.

## Où est le jeton

Le jeton reste dans `chrome.storage.local`, réservé aux contextes de l'extension par `TRUSTED_CONTEXTS`. Les scripts injectés sur Amazon n'y ont pas accès ; ils envoient seulement les données extraites au service worker, seul à parler au serveur. Le jeton ne figure ni dans les articles ni dans l'état d'un scan. Un jeton compromis se révoque dans VineNote, sans toucher aux autres.

## Synchronisation, mode automatique et reprise

- Les requêtes vont à `<adresse>/v1/import/…`, authentifiées par `Authorization: Bearer <jeton>`. Une redirection HTTP est refusée.
- Les scripts de contenu ne sont injectés que sur `/vine/orders*`, `/vine/vine-orders*`, `/vine/vine-reviews*` et `/vine/account*` : l'extension n'exécute aucun code sur `/vine/vine-items` afin de cohabiter sans interférence avec une autre extension Vine dans le même navigateur.
- **Statistiques du compte (`/vine/account`)** : synchronisables en un clic depuis le popup ou lors d'une tournée automatique, avec attente du chargement des jauges JavaScript (statut Or/Argent, période d'évaluation, jours restants, commentaires et objectif, ratio et objectif, perspicacité, % médias, valeur fiscale estimée).
- **Mode automatique à double cadence (`chrome.alarms`)** :
  - **Scan rapide** (toutes les 2 à 12 h, avec aléa de ±20 % pour ne jamais interroger Amazon à heure fixe) : étapes au choix parmi statistiques du compte, nouvelles commandes, avis à rédiger et approbations récentes.
  - **Scan complet** (toutes les 24 h à 1 semaine, ±20 % d'aléa) : étapes au choix parmi statistiques du compte, avis à rédiger, approbation de tous les avis envoyés et réimport de l'historique des commandes. Quand le scan complet est imminent, le scan rapide s'efface pour éviter tout doublon.
  - **Cohabitation & discrétion** : chaque scan ouvre toujours un **2e onglet séparé** (ou une **fenêtre séparée dédiée**) sans jamais détourner un onglet Amazon existant, puis le referme automatiquement à la fin si l'option est cochée. Une option de pause nocturne (23h–08h) est disponible.
  - **Disjoncteur de reconnexion** : si Amazon redirige hors de `/vine/*` (demande de mot de passe ou CAPTCHA) ou affiche un formulaire de connexion, les deux minuteries automatiques sont immédiatement coupées et un badge `!` orange s'affiche jusqu'à réactivation manuelle après reconnexion.
- Le scan rapide des commandes s'arrête dès que le serveur signale un article qu'il connaissait déjà (hors ceux envoyés par le scan lui-même). Le scan d'approbations récentes s'arrête dès qu'une page ne comporte aucun changement ni avis encore en attente de modération (plafond 5 pages).
- Chaque scan possède son onglet, son identifiant et sa page de reprise. En cas d'erreur, le bouton **Reprendre** rouvre l'étape et la page encore à traiter ; le serveur rend les réimportations idempotentes.
- Le message de succès indique le nombre exact d'articles acceptés et de modifications. Une erreur réseau, un refus d'accès ou un lot incomplet ne devient jamais un succès.
- Les avis sont validés uniquement sur une approbation explicite ou un lien d'avis publié, sans signal contradictoire. La liste « avis à rédiger » n'est envoyée qu'une fois toutes ses pages lues : un scan interrompu ne modifie aucun article.
- Une date non reconnue, une ligne perdue ou une pagination incertaine interrompt le scan. Une page visitée manuellement peut être synchronisée sans preuve de dernière page, puisque sa pagination n'est pas parcourue.
- Les extractions textuelles ciblent principalement Amazon France. Les présentations ou langues non reconnues sont arrêtées plutôt que devinées ; leurs fixtures doivent être ajoutées avant d'élargir la prise en charge.

## Vérification locale

`npm test` lance les tests Node sans dépendance ni réseau : adresse du serveur et jeton, messages des contextes refusés, protection du jeton, enregistrement quand la demande d'autorisation referme le popup, vérification de la connexion, pagination, reprise, erreurs serveur, extraction et signaux d'approbation.

Les fixtures DOM sont synthétiques. Elles vérifient les décisions du parseur, mais ne remplacent pas un essai de l'extension sur une session Amazon réelle, face à un serveur VineNote réel : cet essai reste à faire pour la version 2.

`npm run preview:popup` sert le popup sur `http://127.0.0.1:4178/popup/popup.html`, avec des API Chrome simulées : aucun jeton réel ni appel distant. Paramètres d'URL : `?state=setup` (première configuration), `?state=running` ou `?state=paused` (scan en cours), `&permission=refusee` (autorisation du navigateur refusée), `&connexion=echec` (jeton refusé par le serveur).
