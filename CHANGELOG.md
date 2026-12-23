# Journal des changements

## 2.7.3

- **API Gemini — Correction de l'erreur 521 sur les modèles à réflexion (Gemini 4)** : relèvement du délai d'inactivité socket du serveur (`85 s` au lieu de `20 s`) sur les routes Gemini (`/v1/items/:asin/ai-review/generate` et `/v1/ai-config/test`) afin que le serveur ne coupe plus la connexion pendant la réflexion des modèles lents (ce qui renvoyait une erreur `521` derrière un proxy), et retrait du paramètre `temperature: 0.7` dans la génération d'avis pour laisser chaque modèle utiliser son réglage natif.

## 2.7.2

- **API Gemini — Compatibilité des modèles à réflexion (Gemini 3.x / Gemini 4)** : suppression du plafond `maxOutputTokens: 8` lors du test de connexion (qui provoquait *« L'API Gemini n'a renvoyé aucun texte »* sur les modèles à réflexion comme `gemini-4-helium`, `gemini-4-hydrogen`, `gemini-4-neon` ou `gemini-3.8-flash`), filtrage des blocs internes `thought: true` dans les réponses et exclusion des modèles de transcription audio (`*-transcribe`) de la liste proposée.

## 2.7.1

- **API Gemini — Liste dynamique des modèles disponibles** : la fenêtre *Paramètres → Extension et agents IA → API Gemini* charge automatiquement (et propose un bouton *Lister les modèles* / *Actualiser*) les modèles Gemini compatibles (`generateContent`) disponibles pour votre clé via le serveur (`POST /v1/ai-config/models`), triés des générations les plus récentes aux plus anciennes.

## 2.7.0

- **Génération d'avis IA directe via l'API Gemini (facultative, en complément de MCP)** : l'administrateur peut saisir une clé API Google AI Studio et choisir le modèle (`gemini-2.5-flash`, `gemini-2.5-pro`, `gemini-2.5-flash-lite` ou personnalisé) dans *Paramètres → Extension et agents IA → API Gemini*, avec bouton *Tester la connexion*. La clé reste uniquement sur le serveur (jamais renvoyée aux clients, jamais journalisée, exclue de l'export ZIP). Une fois activée, le bloc *Avis rédigé par l'IA* propose la génération directe en un clic (avec notes, note `/5`, points forts/faibles, photos JPEG et consignes globales/ponctuelles) tout en gardant le serveur MCP disponible en parallèle.
- **Confidentialité des liens externes (`Fiche Amazon`)** : passage de l'en-tête HTTP à `Referrer-Policy: no-referrer` et ajout de `<meta name="referrer" content="no-referrer">` dans l'application web afin qu'Amazon ne reçoive jamais l'adresse de votre instance VineNote lorsque vous ouvrez une fiche produit.

## 2.6.0

- **Extension — Mode automatique à double cadence** : programmation indépendante d'un *Scan rapide* (toutes les 2 à 12 h) et d'un *Scan complet* (toutes les 24 h à 1 semaine) via `chrome.alarms`, avec aléa de ±20 % sur l'intervalle, étapes cochables à la carte, priorité automatique au scan complet et option de pause nocturne (23h–08h).
- **Extension — Cohabitation et disjoncteur Amazon** : aucune injection sur `/vine/vine-items` afin de ne gêner aucune autre extension Vine ; ouverture systématique dans un 2e onglet séparé ou une fenêtre séparée dédiée (refermés en fin de tournée) ; suspension automatique des minuteries et badge `!` si Amazon demande une reconnexion ou une vérification.
- **Extension — Statistiques du compte et approbations récentes** : bouton dédié pour synchroniser `/vine/account` (avec attente du chargement des jauges JavaScript, objectifs et valeur fiscale) et nouveau scan *Approbations récentes* qui s'arrête dès qu'une page d'avis envoyés n'a plus de changement ni d'avis en attente.
- **Fiche article** : bouton *Fiche Amazon* dans l'en-tête pour ouvrir directement la page produit (`https://www.amazon.fr/dp/<ASIN>`).

## 2.5.1

- **Bouton retour du navigateur (Web / PWA)** : corrige la sortie involontaire de l'application au retour arrière (en particulier sur mobile et après un premier retour). L'historique n'est désormais modifié que sur une vraie activation utilisateur (`pointerup` / `click` / `keydown`) et reste synchronisé avec chaque fiche mobile, écran Paramètres ou fenêtre ouverte.

## 2.5.0

- **Interface allégée** : barre supérieure unique sans doublon (statut Vine et valeur ETV regroupés dans l'en-tête), remplacement des 11 puces par **3 onglets métier** (*À faire*, *IA prêts*, *Tous*) et un menu **Filtres** groupé (*Étape précise* et *Devenir du produit*) avec pilules amovibles.
- **Liste plus lisible** : cartes compactes avec pastille de statut discrète, au plus un badge contextuel prioritaire et note affichée uniquement lorsqu'elle est renseignée ; sélecteur de pagination déplacé en pied de liste.
- **Fiche article en 3 onglets** : en-tête fixe avec sélecteur d'étape en menu déroulant et onglets *Avis & IA* (avis IA prêt mis en haut, consigne ponctuelle repliable), *Photos* et *Devenir & Infos*.

## 2.4.0

- **Onglet « Avis IA prêts »** : nouveau filtre dédié dans la barre d'onglets (et le menu mobile) avec son compteur en direct, listant tous les articles dont l'avis IA est prêt et pas encore posté sur Amazon.
- **Bouton « Marquer comme posté »** : disponible directement dans le bloc *Avis rédigé par l'IA* ; il passe l'article en statut *Avis rédigé* et le retire automatiquement de l'onglet *Avis IA prêts* (un badge *Avis posté* ou *Avis validé* confirme ensuite l'état sur la fiche).

## 2.3.1

- **Photos sur le navigateur (PWA)** : autorise `blob:` dans la directive `connect-src` de la politique de sécurité du serveur afin que l'ajout d'une photo depuis le navigateur ne soit plus bloqué (*Could not load Blob from its URL*).

## 2.3.0

- **File d'avis IA et champ séparé** : nouveau bloc « Avis rédigé par l'IA » sur chaque fiche article, séparé de vos notes personnelles (`reviewDraft`), avec bouton *Demander l'avis à l'IA*, consigne ponctuelle facultative pour l'article, suivi d'état en direct (*En attente de l'IA* / *Avis IA prêt* avec date) et bouton *Copier l'avis IA*. Des badges correspondants apparaissent aussi dans la liste des articles.
- **Consignes globales de rédaction IA** : réglables dans *Paramètres → Extension et agents IA → Consignes de rédaction IA* (administrateur) et transmises à l'agent via MCP (`get_item` renvoie `householdAiPrompt` et `aiReviewPrompt`).
- **Serveur MCP** : `search_items` accepte `aiReviewRequestedOnly: true` pour lister la file d'attente, et `save_review` accepte `aiReview` (enregistre l'avis dans le champ séparé et clôt automatiquement la demande sans écraser les notes de l'utilisateur).

## 2.2.0

- **Serveur MCP, photos des articles** : nouvel outil `get_item_photos` (en lecture seule, portée `read` ou `write`) qui transmet à l'agent IA les photos JPEG enregistrées pour un article, dans leur ordre d'ajout, au format image natif MCP (4 par appel par défaut, jusqu'à 10, avec pagination `offset` / `nextOffset` dans la limite de taille par réponse). L'agent peut ainsi observer les photos du test en plus de vos notes et points forts/faibles pour rédiger l'avis.

## 2.1.2

- Aucun changement : version publiée pour vérifier, sur une vraie mise à jour, que l'extension garde ses réglages.

## 2.1.1

- **Extension, réglages conservés** : l'extension porte désormais une identité fixe. Ses réglages ne sont plus perdus quand elle est chargée depuis un autre dossier, ce qui arrivait à chaque mise à jour décompressée ailleurs. En passant à cette version, l'adresse du serveur et le jeton sont à saisir une dernière fois.

## 2.1.0

- **Extension fournie par l'instance** : Paramètres → Extension et agents IA → Installer l'extension du navigateur. L'instance propose l'extension dans sa propre version, avec les étapes d'installation ; il n'est plus nécessaire de récupérer le code du projet.
- **Photos** : deux photos ajoutées au même instant restent dans l'ordre de leur ajout, dans la liste comme dans l'export.
- **Extension, connexion** : l'adresse du serveur et le jeton sont enregistrés même quand la demande d'autorisation du navigateur referme la fenêtre de l'extension, ce qui les faisait perdre. À sa réouverture, l'extension vérifie la connexion et nomme le foyer ; sans l'accord du navigateur, elle le dit au lieu d'annoncer un serveur injoignable.
- **Extension, titres** : le titre d'un article n'est plus importé en double, et les codes qu'Amazon y laisse (`&amp;`, `&#39;`) sont convertis. Relancer « Réimporter tout l'historique » corrige les articles déjà importés.

## 2.0.0 — première version publique

Première version publique de VineNote, application à héberger soi-même, sous licence AGPL-3.0.

- **Serveur** : Node 24 et SQLite, sans service cloud. Comptes locaux (une instance = un foyer, le premier compte est administrateur), sessions par cookie ou par jeton, jetons d'accès révocables pour l'extension et les agents.
- **Application** (PWA et Android) : suivi des articles et de leur statut, brouillons d'avis enregistrés automatiquement, photos, devenir des produits, réglages du foyer. Elle ne parle qu'à votre instance ; l'application Android demande son adresse.
- **Photos** : conservées sur le disque de l'instance, avec un nettoyage à la demande des photos des articles validés depuis longtemps.
- **Extension 2.0** : adresse du serveur et jeton d'accès saisis par l'utilisateur ; l'accès au serveur est demandé au navigateur pour cette adresse seulement.
- **Agents IA** : serveur MCP (`/mcp`) pour lire les articles et les statistiques et enregistrer un brouillon d'avis, sans suppression ni accès aux comptes.
- **Docker** : une seule image (serveur + application web), un volume de données, conteneur en lecture seule sous un compte sans privilège. L'image est publiée toute prête pour les processeurs Intel et AMD 64 bits et ARM 64 bits (`ghcr.io/surprises-veo/vinenote`).
- **Export** : archive ZIP du foyer (articles, avis, photos), lisible sans VineNote.
