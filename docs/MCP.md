# Serveur MCP de VineNote

Chaque instance VineNote expose un serveur [MCP](https://modelcontextprotocol.io) à l'adresse `/mcp`. Un agent comme Claude Code, Codex ou Antigravity peut s'y connecter pour lire les articles du foyer et rédiger des avis.

C'est l'agent qui rédige, avec son propre modèle. Le serveur lui donne les articles et les notes, puis enregistre son texte : le mode MCP n'appelle aucun modèle d'IA et n'a besoin d'aucune clé d'API d'IA.

En complément (facultatif), l'administrateur peut aussi saisir une clé API Gemini dans **Paramètres → Extension et agents IA → API Gemini (génération directe)** pour générer un avis en un clic depuis chaque fiche, sans passer par la file MCP. Les deux modes cohabitent : la clé reste stockée uniquement sur le serveur local, n'est jamais renvoyée aux clients ni incluse dans l'export ZIP, et le serveur MCP reste toujours disponible en parallèle.

**État au 2 décembre 2026.** Le serveur est testé avec le client officiel du SDK MCP (dans les deux générations du protocole) et essayé en conditions réelles avec Antigravity et Codex. Il n'a pas encore été essayé avec Claude Code lui-même : la configuration ci-dessous vient de sa documentation officielle.

## Ce que l'agent peut faire

Exemples de demandes :

- « Rédige l'avis de la lampe de bureau à partir de mes notes, points forts/faibles et photos, puis enregistre-le. »
- « Quels avis me reste-t-il à faire ? »
- « Fais-moi le résumé de mes commandes Vine d'octobre : nombre, valeur totale, avis validés. »

| Outil | Portée du jeton | Rôle |
| --- | --- | --- |
| `search_items` | `read` ou `write` | Liste les articles, du plus récent au plus ancien, avec filtres (texte du titre ou ASIN, statut, avis à faire, file d'avis IA `aiReviewRequestedOnly`, devenir). Une ligne courte par article, 20 par page, 50 au plus |
| `get_item` | `read` ou `write` | Fiche complète d'un article : données Amazon, statut, note, points forts et faibles, notes/brouillon, avis IA, consigne ponctuelle et consignes globales du foyer (`householdAiPrompt`), devenir et nombre de photos |
| `get_item_photos` | `read` ou `write` | Photos JPEG enregistrées pour un article, dans l'ordre d'ajout, au format image MCP (4 par appel par défaut, 10 au plus, paginées par `offset` / `nextOffset` dans la limite de taille par réponse) |
| `get_summary` | `read` ou `write` | Chiffres calculés par le serveur, sur tout le foyer ou entre deux dates de commande : articles par statut et par devenir, avis à faire, somme des prix affichés par Amazon, total des reventes, statistiques du compte Vine |
| `save_review` | `write` seulement | Enregistre l'avis rédigé par l'IA (`aiReview`, champ séparé qui laisse les notes `reviewDraft` intactes et clôt la demande en attente), ou le brouillon, la note, les points forts et faibles. Seuls les champs fournis changent ; l'ancienne valeur est renvoyée à l'agent |

Ce qu'un agent ne peut pas faire, quel que soit son jeton : supprimer ou créer un article, changer un statut ou un devenir, envoyer ou supprimer une photo, toucher aux comptes et aux jetons. Avec un jeton `read`, `save_review` n'existe pas : il n'est ni listé ni appelable.

La somme des prix additionne les montants tels qu'Amazon les affiche, sans conversion : elle n'a de sens que si tous les articles sont dans la même devise.

## Créer un jeton

Un jeton d'accès a la forme `vnt_` suivi de 64 caractères. Il n'est affiché qu'une fois. Choisir la portée `read` pour un agent qui ne fait que consulter, `write` pour un agent qui enregistre des avis.

Dans l'application : **Paramètres → Extension et agents IA → Créer un jeton d'accès**, portée « Agent IA : lecture seule » ou « Agent IA : lecture et rédaction ». Le jeton s'y révoque à tout moment : l'agent perd l'accès à sa requête suivante.

En ligne de commande, dans le dossier `backend` ou dans le conteneur en la préfixant par `docker compose exec vinenote` :

```
node src/cli.js token create --name "Claude Code" --scope write
```

Puis `token list` et `token revoke <numéro>` pour le révoquer.

Un jeton donne accès aux données du foyer : le garder hors de tout fichier suivi par Git, et préférer une variable d'environnement quand l'agent le permet.

## Configurer un agent

Remplacer `https://vinenote.example.com` par l'adresse de l'instance (`http://localhost:8080` pour un essai sur le même poste). Hors du poste local, l'instance doit être servie en HTTPS : le jeton voyage dans un en-tête.

### Claude Code

```
claude mcp add --transport http vinenote https://vinenote.example.com/mcp --header "Authorization: Bearer vnt_…"
```

Ou, pour un projet, dans `.mcp.json`, avec le jeton dans une variable d'environnement :

```json
{
  "mcpServers": {
    "vinenote": {
      "type": "http",
      "url": "https://vinenote.example.com/mcp",
      "headers": { "Authorization": "Bearer ${VINENOTE_MCP_TOKEN}" }
    }
  }
}
```

Vérifier avec `claude mcp list`, ou `/mcp` dans une session. Un jeton refusé apparaît comme « Failed to connect », avec le code HTTP 401 ou 403.

### Codex

Dans `~/.codex/config.toml`, ou `.codex/config.toml` dans un projet de confiance :

```toml
[mcp_servers.vinenote]
url = "https://vinenote.example.com/mcp"
bearer_token_env_var = "VINENOTE_MCP_TOKEN"
```

`bearer_token_env_var` attend le nom d'une variable d'environnement, pas le jeton : définir `VINENOTE_MCP_TOKEN` avant de lancer Codex. Vérifier avec `codex mcp list`, ou `/mcp` dans l'interface.

### Antigravity

Dans `~/.gemini/config/mcp_config.json` (toutes les fenêtres) :

```json
{
  "mcpServers": {
    "vinenote": {
      "serverUrl": "https://vinenote.example.com/mcp",
      "headers": { "Authorization": "Bearer vnt_…" }
    }
  }
}
```

Dans l'application Antigravity : **Customizations → Installed → MCP Servers** ; dans l'IDE : `…` en haut du panneau de l'agent, **MCP Servers**, **Manage MCP Servers**, **View raw config**. La documentation d'Antigravity ne montre que des valeurs écrites en clair dans `headers`. Antigravity lit aussi un fichier par projet, `.agents/mcp_config.json` : ne pas y mettre de jeton si le dossier `.agents/` est suivi par Git.

## En cas de problème

| Réponse | Cause |
| --- | --- |
| 401 | Jeton absent, mal recopié ou révoqué. Un jeton de session de l'application (`vns_…`) n'est pas accepté ici |
| 403 « Ce jeton n'autorise pas cette action » | Jeton de l'extension (portée `import`) : en créer un de portée `read` ou `write` |
| 403 « Origine non autorisée » | Requête partie d'une page web. Le serveur MCP ne répond qu'aux agents, pas aux navigateurs |
| 405 | Requête `GET` ou `DELETE` : seul `POST` est servi, le serveur ne garde aucune session |
| 429 | Plus de 120 requêtes par minute avec le même jeton |
| L'outil répond « Input validation error » | L'agent a envoyé un argument hors bornes (par exemple une note de 9) : rien n'a été enregistré |

## Sécurité

- Les titres des articles viennent d'Amazon, et une photo peut contenir du texte visible (emballage, étiquette). Un titre ou une image pourrait contenir un texte rédigé comme une consigne pour l'agent : c'est pourquoi les outils se limitent à la lecture et à la rédaction d'avis, et que le serveur le rappelle à l'agent à la connexion.
- `save_review` remplace le texte existant, et le serveur le déclare aux agents comme un outil qui modifie des données. Si l'agent propose de confirmer chaque appel d'outil, garder cette confirmation pour celui-ci.
- Le serveur ne transmet ni le jeton ni les cookies au code du protocole, et ne renvoie jamais de détail interne à un agent.

## Protocole

Transport Streamable HTTP, sans session (réponses `text/event-stream`). Le serveur utilise le SDK officiel `@modelcontextprotocol/server` (version 2.4.0), seule dépendance npm du serveur à l'exécution, qui sert les deux générations du protocole : la poignée de main `initialize` des révisions 2025, et les requêtes autonomes de la révision 2026-07-28. Le code est dans `backend/src/mcp.js`.
