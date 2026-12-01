# Journal des changements

## À venir

- **Photos** : deux photos ajoutées au même instant restent dans l'ordre de leur ajout, dans la liste comme dans l'export.

## 2.0.0 — première version publique

Première version publique de VineNote, application à héberger soi-même, sous licence AGPL-3.0.

- **Serveur** : Node 24 et SQLite, sans service cloud. Comptes locaux (une instance = un foyer, le premier compte est administrateur), sessions par cookie ou par jeton, jetons d'accès révocables pour l'extension et les agents.
- **Application** (PWA et Android) : suivi des articles et de leur statut, brouillons d'avis enregistrés automatiquement, photos, devenir des produits, réglages du foyer. Elle ne parle qu'à votre instance ; l'application Android demande son adresse.
- **Photos** : conservées sur le disque de l'instance, avec un nettoyage à la demande des photos des articles validés depuis longtemps.
- **Extension 2.0** : adresse du serveur et jeton d'accès saisis par l'utilisateur ; l'accès au serveur est demandé au navigateur pour cette adresse seulement.
- **Agents IA** : serveur MCP (`/mcp`) pour lire les articles et les statistiques et enregistrer un brouillon d'avis, sans suppression ni accès aux comptes.
- **Docker** : une seule image (serveur + application web), un volume de données, conteneur en lecture seule sous un compte sans privilège. L'image est publiée toute prête pour les processeurs Intel et AMD 64 bits et ARM 64 bits (`ghcr.io/surprises-veo/vinenote`).
- **Export** : archive ZIP du foyer (articles, avis, photos), lisible sans VineNote.
