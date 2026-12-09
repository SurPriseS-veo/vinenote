# Design system et catalogue de l'interface — VineNote

> Couleurs, composants réutilisables et règles d'ergonomie de l'application VineNote.

---

## 1. Palette de Couleurs & Tokens

| Rôle | Nom / Code HEX | Utilisation |
|---|---|---|
| **Primaire** | `#10B981` (Emerald) | Boutons d'action, icônes principales, sélections actives, contours validés |
| **Accent Clair** | `#34D399` | Hover states, gradients secondaires |
| **Arrière-plan Sombre** | `#0B1120` (Dark Slate) | Fond principal de l'application |
| **Surface / Conteneurs** | `#0F172A` | Cartes secondaires, barres d'outils, modales |
| **Surélévation / Cartes** | `#1E293B` | Cartes d'articles, blocs d'édition, popups |
| **Bordures & Séparateurs** | `#334155` | Lignes de délimitation discrètes |
| **Texte Principal** | `#FFFFFF` | Titres, texte de saisie |
| **Texte Secondaire** | `#94A3B8` | Métadonnées, descriptions, horodatages |
| **Statut : Commandé** | `#3B82F6` (Bleu) | Badge article commandé |
| **Statut : Reçu** | `#06B6D4` (Cyan) | Badge article reçu |
| **Statut : En test** | `#F97316` (Orange) | Badge test en cours |
| **Statut : Avis rédigé** | `#10B981` (Emerald) | Badge avis prêt à copier |
| **Statut : Validé** | `#8B5CF6` (Violet) | Badge avis validé par Amazon |
| **Statut : Vendu** | `#8B5CF6` (Améthyste) | Badge article revendu, boutons et puces revente |
| **Statut : Donné** | `#EC4899` (Fuchsia/Rose) | Badge article donné/offert, boutons et puces dons |
| **Points faibles / Alerte**| `#F43F5E` (Rose) | Chips et icônes points faibles |

---

## 2. Typographie & Rayons de Courbure

* **Typographie :** `-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif`
* **Arrondis standard (`BorderRadius`) :**
  - Boutons d'action et champs : `8px`
  - Cartes et blocs d'édition : `10px` à `12px`
  - Modales et boîtes de dialogue : `16px`
  - Badges et puces (Chips) : `4px` à `6px`

---

## 3. Catalogue des Composants Réutilisables

### `AuthScreen` (`lib/ui/screens/auth_screen.dart`)
* **Usage :** écran d'entrée, selon l'état de la session (`AuthStage`) : adresse du serveur (application installée seulement), création du premier compte, connexion, serveur injoignable.
* **Mise en page :** colonne de 460 px au plus, centrée par les marges du défilement lui-même (`SliverPadding` autour de `SliverFillRemaining`) ; l'écran défile au lieu de déborder quand la fenêtre est large mais peu haute. Marque discrète en haut, tuile d'icône 72 px, titre 32 px, sous-titre `#94A3B8`, puis le formulaire.
* **Éléments :** champs `vineInputDecoration`, bouton principal blanc de 56 px (rayon 14), lien secondaire gris « Changer de serveur » (application installée), encart d'erreur `ErrorBanner` au-dessus du formulaire. Le pied indique le serveur joint, jamais un détail technique.

### Formulaires (`lib/ui/widgets/app_forms.dart`)
* `vineInputDecoration(label, {hint, helper, suffixIcon})` : champ rempli `#0F172A`, rayon 12, bordure `#1E293B`, émeraude au focus, rose `#F43F5E` en erreur ; aide en 11 px `#64748B`.
* `PasswordField` : mot de passe masqué avec bouton œil, saisie semi-automatique (`newPassword` ou `password`).
* `ErrorBanner` : encart rose (`#F43F5E` à 12 %, texte `#FDA4AF`, rayon 12) pour le refus d'un formulaire.
* `confirmDialog` : confirmation avant une action irréversible ; bouton rouge si `destructive`.
* `describeError` : le message du serveur quand il y en a un, sinon « Opération impossible. Réessayez. ».

### `SettingsScreen` (`lib/ui/screens/settings_screen.dart`)
* **Usage :** écran Paramètres plein format depuis l’icône engrenage, largeur de contenu limitée à 640 px et défilement vertical sur téléphone.
* **Sections :** carte du compte (initiale, nom, `@identifiant · rôle`), **Mon compte** (nom, mot de passe), **Foyer** (nom ; membres et ajout pour l'administrateur), **Extension et agents IA** (adresse du serveur à copier, jetons d'accès, création), **Photos** (place occupée ; nettoyage pour l'administrateur), **Mes données** (export ZIP, déconnexion). Chaque section est une `Card` de `ListTile` séparées par un filet.
* **Règles :** ce que seul l'administrateur peut faire n'est pas affiché aux autres membres. Une action directe (export, suppression, révocation) désactive les autres et affiche un indicateur ; son échec passe par un bandeau. Une panne au chargement affiche `ErrorBanner` et « Réessayer », sans masquer les réglages qui n'en dépendent pas.

### Boîtes de dialogue des réglages (`lib/ui/widgets/settings_dialogs.dart`)
* `FormDialogState` : base commune. Un envoi à la fois ; le refus du serveur s'affiche dans la boîte (`ErrorBanner`), la saisie reste, et la boîte se ferme en rendant le résultat. Largeur de contenu 420 px, défilement si l'écran est petit.
* `TextPromptDialog` (nom affiché, nom du foyer), `PasswordDialog` (actuel, nouveau, confirmation), `MemberDialog` (création ou modification d'un membre, interrupteur Administrateur).
* `TokenDialog` : nom du jeton et portée, une ligne par portée avec son explication. `TokenRevealDialog` : le jeton en police à chasse fixe dans un cadre `#0B1120`, bouton « Copier le jeton », rappel qu'il ne sera plus affiché, et où le saisir (extension ou adresse `/mcp`). Elle ne se ferme pas d'un clic à côté.
* `PhotoCleanupDialog` : durée en jours, puis **aperçu obligatoire** (nombre de photos, d'articles, place) avant que le bouton rouge de suppression apparaisse ; modifier la durée efface l'aperçu.

### `IconText` (`lib/ui/widgets/icon_text.dart`)
* **Usage :** un texte précédé d'une petite icône à sa couleur (conseil, délai, badge, raccourci).
* **Règle :** aucun emoji dans l'interface. La PWA n'embarque pas de police d'emoji : en afficher un lui ferait télécharger cette police chez un tiers. Un test (`test/no_emoji_in_ui_test.dart`) le vérifie. Statut du compte Vine : icône `workspace_premium_rounded`, dorée `#FBBF24` ou argentée `#CBD5E1`.

### `ItemCard` (`lib/ui/widgets/item_card.dart`)
* **Usage :** Affichage allégé d'un article dans la liste filtrable (mobile et desktop).
* **Propriétés :** `item` (VineItem), `isSelected` (bool), `onTap` (VoidCallback).
* **Éléments visuels :** Miniature Amazon 48x48, titre 2 lignes max, pastille de statut colorée (point 7 px + libellé), au plus 1 badge contextuel prioritaire (`IA en attente`, `Avis IA prêt`, `Vendu …` ou `Donné`), date courte `dd/MM`, compteur photos (si > 0) et note compacte (`★ X`, affichée uniquement si noté). L'ASIN et la qualité Vine ne surchargent plus la carte (toujours cherchables et présents dans la fiche).

### `ItemDetailPanel` (`lib/ui/widgets/item_detail_panel.dart`)
* **Usage :** Colonne de droite sur desktop ou écran plein sur mobile.
* **Mise en page :** En-tête compact fixe (miniature 60x60, titre, ligne de métadonnées `ASIN · prix · date · Amazon`, sélecteur d'étape en menu déroulant compact, raccourci devenir et bouton `Fiche Amazon` ouvrant `https://www.amazon.fr/dp/<ASIN>`) suivi de **3 onglets** :
  - **Avis & IA** : affiche `AiReviewSection` (avec consigne ponctuelle repliable) en premier dès qu'un avis IA est prêt ou demandé, puis `ReviewEditor` (sans doublon du bouton de téléchargement des photos).
  - **Photos (N)** : `PhotoGallery` (bandeau d'information affiché uniquement après nettoyage).
  - **Devenir & Infos** : `ProductDispositionEditor` et carte de synthèse des informations Amazon.

### `ProductDispositionEditor` (`lib/ui/widgets/product_disposition_editor.dart`)
* **Usage :** Suivi du devenir des articles reçus (conservé, vendu, donné).
* **Fonctionnalités :**
  - Sélecteur à 3 états, chacun avec son icône : Conservé (`home_rounded`), Vendu (`sell_rounded`), Donné (`card_giftcard_rounded`). Le badge de l'en-tête reprend la même icône.
  - **Mode Vendu :** Saisie du prix de revente en € (clavier numérique), sélection de la date de vente via calendrier, sélecteur rapide parmi les grandes marketplaces françaises (`Vinted`, `Leboncoin`, `eBay`, `Facebook Marketplace`, `Rakuten`, `Amazon`, `En main propre / Direct`, `Autre`), champ texte personnalisé si « Autre ».
  - **Mode Donné :** Saisie du bénéficiaire avec raccourcis rapides en 1 clic (Famille, Amis / Voisins, Association, Recyclage / Don libre), chacun précédé d'une icône ; le raccourci remplit le champ avec son libellé seul. Sélection de la date du don.
  - **Mode Conservé :** Information d'usage personnel et bouton de réinitialisation si l'article avait été vendu/donné auparavant.
  - Enregistrement sur le serveur (`ItemsService.updateItemDisposition`) avec notifications SnackBar contextualisées.

### `ReviewEditor` (`lib/ui/widgets/review_editor.dart`)
* **Usage :** Rédaction de l'avis testeur.
* **Fonctionnalités :**
  - Sélecteur de note de 1 à 5 étoiles.
  - Bouton « Copier l'avis » : compile le texte, les points forts et les points faibles dans le presse-papier (`Clipboard.setData`).
  - Bouton « Copier les infos » : copie uniquement le titre de l'objet et les listes de points forts/faibles, y compris les modifications en cours. Les boutons se replient sur plusieurs lignes si l'écran est étroit.
  - Zone de saisie multi-lignes avec compteur de caractères en temps réel.
  - Ajout et suppression dynamique de puces pour points forts et faibles.

### `PhotoGallery` (`lib/ui/widgets/photo_gallery.dart`)
* **Usage :** Photos du test d'un article, enregistrées sur le serveur de l'instance (dix au plus, JPEG de 1200 px).
* **Chargement :** Chaque vignette est demandée au serveur par son identifiant, avec la session de l'appareil ; le navigateur les garde en cache. L’ajout est verrouillé dès l’ouverture du sélecteur puis libéré quand le serveur a répondu.
* **Paramètres :** `item`. `imagePicker`, `upload`, `remove`, `photoUrl` et `photoHeaders` sont facultatifs, pour vérifier ces parcours sans serveur.
* **Fonctionnalités :**
  - Bouton d'ajout de photo avec menu déroulant Galerie / Caméra.
  - Encart explicatif : photos conservées sur le serveur ; après un nettoyage par l'administrateur, l'encart passe en ambre (« Photos retirées lors d'un nettoyage — fiche et avis conservés »).
  - Téléchargement en rafale direct dans le navigateur sans archive ZIP (`PlatformDownloader.downloadBatch` à 150 ms).
  - Au survol (toujours visible sur écran tactile) : suppression, copie d'un lien valable deux minutes, téléchargement individuel.

## Corrections d’interface — 24 septembre 2026

- Nom visible harmonisé : **VineNote**, sans changement des identifiants techniques.
- `ReviewEditor` conserve les couleurs et composants existants. Son retour de sauvegarde distingue enregistrement en cours et échec avec action **Réessayer**. Les actions et compteurs passent à la ligne sur petit écran ; un test couvre une largeur de 280 px.
- `PhotoGallery` rend les actions accessibles sur écran tactile, limite l’ajout à dix photos et affiche les erreurs. Les téléchargements indiquent une demande d’ouverture au système/navigateur ; ils ne prétendent plus que le fichier a été enregistré. La copie concerne explicitement le lien temporaire.
- `LiveItemDetailPanel` tient la fiche à jour sur mobile et desktop ; le flux est conservé dans l’état du widget et fermé par `StreamBuilder` à la sortie.
- Les montants et la recherche précisent leur portée : pages chargées et filtre actuel. Les compteurs Vendu/Donné mentionnent également cette limite. Les autres compteurs proviennent des agrégations globales.
- La barre supérieure compacte les actions sur petit écran. Les groupes d’actions de l’éditeur, de la galerie et de la pagination peuvent se répartir sur plusieurs lignes.

### Extension Chromium

`extension/popup/popup.html` conserve le thème sombre (`#0B1120` / `#0F172A`) et l’accent émeraude `#10B981` sur 356 px de large :
- **Bloc Mode automatique (`auto-box`)** : double programmation repliable (*Scan rapide* émeraude `#34D399` toutes les 2–12 h, *Scan complet* bleu `#7DD3FC` toutes les 24 h à 1 semaine) avec interrupteurs accessibles (`.switch-wrap`), cases à cocher des étapes, choix d'ouverture (*2e onglet séparé* ou *Fenêtre séparée dédiée* + fermeture automatique en fin de tournée + pause nocturne facultative) et bouton rapide `Tournée rapide ▶`.
- **Alerte reconnexion Amazon (`auth-alert-box`)** : encart ambre (`#F59E0B` / `#FBBF24`) affiché lorsque le disjoncteur suspend les minuteries automatiques après une demande de mot de passe ou CAPTCHA Amazon, accompagné d'un badge `!` orange (`#D97706`) sur l'icône du navigateur.
- **Actions manuelles** : bouton ambre `Actualiser les statistiques du compte` (`/vine/account`), actions rapides du quotidien (*Nouvelles commandes*, *Avis à rédiger*, *Approbations récentes*) et tiroir repliable `Scans complets d'historique` (*Tous les avis*, *Historique complet des commandes*).
- **Connexion au serveur** : adresse de l'instance et jeton d'accès de portée `import` ; « Enregistrer et vérifier » affiche le nom du foyer joint ou la raison du refus. La prévisualisation locale simule les API Chrome avec uniquement des données fictives (`preview:popup`, paramètres `?state=setup|configured|running|paused|auth`).

### Android natif

`AuthScreen` utilise toute la hauteur disponible : marque discrète en haut, message principal lisible au centre, formulaire et bouton de 56 px dans la zone basse. Les erreurs apparaissent dans un encart rose au-dessus du formulaire. Aucun logo distant n’est affiché. Voir sa fiche dans le catalogue pour ses quatre états.

`ResponsiveMainScreen` conserve la liste et les filtres existants sur Web et grand écran. Sur téléphone Android, une `NavigationBar` Material 3 donne accès à Articles, À faire, Validés et Filtres. Les filtres secondaires sont regroupés dans une feuille modale ; le geste de rafraîchissement recharge la liste. Le thème sombre et l’accent émeraude restent communs à tous les supports.

La fenêtre « Valeur des commandes Vine » s'ouvre en plein écran sur téléphone : synthèses empilées, historique défilant et bouton de fermeture toujours visible. Sur grand écran, elle conserve sa présentation en trois colonnes. L'icône Android adaptative utilise une marge interne plus grande afin que le dessin reste lisible dans le lanceur et sur l'écran de démarrage.

### Badge « Amazon : statut de l'avis » — 4 novembre 2026

Dans la fiche article (`item_detail_panel.dart`, fonction `_amazonStatusColors`), le badge reprend le statut renvoyé par l'extension : vert `#10B981` / texte `#34D399` pour « Approuvé », orange `#F59E0B` / `#FBBF24` pour « En attente d'approbation », rouge `#EF4444` / `#F87171` pour « Non approuvé ». Fond à 15 % et bordure à 40 % de la couleur de base, rayon 6 px. « Non approuvé » est testé avant « approuvé », puisqu'il contient ce mot.

### Bloc « Avis rédigé par l'IA » (`ai_review_section.dart`) et badges liste (`item_card.dart`)
- **Bloc fiche** : carte sombre `#1E293B` (rayon 10 px), bordure `#334155` (ou ambre `#F59E0B` à 55 % si demande en attente, violet `#8B5CF6` à 55 % si avis prêt). Lorsque l'avis est prêt, le texte sélectionnable et les boutons `Copier l'avis IA` / `Marquer comme posté` apparaissent en tête ; le champ facultatif de consigne ponctuelle est repliable (`collapsiblePrompt: true` dans `ItemDetailPanel`).
- **Badges liste** : `IA en attente` (ambre `#F59E0B` / `#FBBF24`, icône `Icons.schedule_rounded`) ou `Avis IA prêt` (violet `#8B5CF6` / `#A78BFA`, icône `Icons.auto_awesome_rounded`), rayon 5 px, sans aucun emoji.

### Refonte ergonomique allégée — 3 décembre 2026 (`responsive_layout.dart`)
- **Barre supérieure unique** : le statut Vine (`OR · Xj`) et la synthèse de valeur (icône + montant ETV) figurent une seule fois dans l'`AppBar` (plus de doublon dans la colonne de gauche).
- **Navigation et filtres** : remplacement des 11 puces mélangées par **3 onglets métier** (`À faire`, `IA prêts`, `Tous`) + une ligne `[ Recherche ] [ Filtres ]`. Le bouton `Filtres` ouvre un panneau groupé (*Étape précise* et *Devenir du produit*) ; les filtres secondaires actifs s'affichent sous forme de pilules amovibles uniquement lorsqu'ils sont posés. Sur téléphone Android natif, la `NavigationBar` reprend ces 3 onglets + `Filtres`.
- **Pagination** : le sélecteur `50/page` quitte la zone de filtres pour un pied de liste discret.
