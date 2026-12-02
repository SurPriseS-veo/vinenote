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

## Synchronisation et reprise

- Les requêtes vont à `<adresse>/v1/import/…`, authentifiées par `Authorization: Bearer <jeton>`. Une redirection HTTP est refusée.
- Le scan rapide synchronise la page courante, puis s'arrête si le serveur y signale un article qu'il connaissait déjà ; les articles envoyés par le scan lui-même ne comptent pas. Une page renvoyée après une réponse perdue ne décide jamais de l'arrêt : le scan lit la page suivante.
- Chaque scan possède son onglet, son identifiant et sa page de reprise. En cas d'erreur, le bouton **Reprendre** ouvre la page encore à traiter ; le serveur rend les réimportations idempotentes.
- Le message de succès indique le nombre exact d'articles acceptés et de modifications. Une erreur réseau, un refus d'accès ou un lot incomplet ne devient jamais un succès.
- Les avis sont validés uniquement sur une approbation explicite ou un lien d'avis publié, sans signal contradictoire. La liste « avis à rédiger » n'est envoyée qu'une fois toutes ses pages lues : un scan interrompu ne modifie aucun article.
- Une date non reconnue, une ligne perdue ou une pagination incertaine interrompt le scan. Une page visitée manuellement peut être synchronisée sans preuve de dernière page, puisque sa pagination n'est pas parcourue.
- Les extractions textuelles ciblent principalement Amazon France. Les présentations ou langues non reconnues sont arrêtées plutôt que devinées ; leurs fixtures doivent être ajoutées avant d'élargir la prise en charge.

## Vérification locale

`npm test` lance les tests Node sans dépendance ni réseau : adresse du serveur et jeton, messages des contextes refusés, protection du jeton, enregistrement quand la demande d'autorisation referme le popup, vérification de la connexion, pagination, reprise, erreurs serveur, extraction et signaux d'approbation.

Les fixtures DOM sont synthétiques. Elles vérifient les décisions du parseur, mais ne remplacent pas un essai de l'extension sur une session Amazon réelle, face à un serveur VineNote réel : cet essai reste à faire pour la version 2.

`npm run preview:popup` sert le popup sur `http://127.0.0.1:4178/popup/popup.html`, avec des API Chrome simulées : aucun jeton réel ni appel distant. Paramètres d'URL : `?state=setup` (première configuration), `?state=running` ou `?state=paused` (scan en cours), `&permission=refusee` (autorisation du navigateur refusée), `&connexion=echec` (jeton refusé par le serveur).
