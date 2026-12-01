# Sécurité

## Signaler une faille

N'ouvrez pas de ticket public pour une faille de sécurité. Utilisez le signalement privé du dépôt : onglet **Security**, puis **Report a vulnerability**. Indiquez la version concernée, les étapes pour reproduire le problème et l'effet constaté. Ne joignez ni base de données, ni jeton d'accès, ni mot de passe réels.

Sont concernés le serveur (`backend/`), l'application (`App-mobile/`), l'extension (`extension/`) et l'image Docker. Seule la dernière version publiée reçoit des corrections.

## Si vous hébergez une instance

- **Créez le compte administrateur avant d'exposer l'instance.** Tant qu'aucun compte n'existe, la première personne qui l'ouvre en devient l'administrateur. Le `docker-compose.yml` ne publie donc le port, par défaut, que sur la machine hôte.
- **Mettez l'instance derrière HTTPS** dès qu'elle est joignable depuis un autre appareil : sans lui, mots de passe, sessions et jetons d'accès circulent en clair. L'application Android refuse d'ailleurs une adresse en HTTP.
- **`TRUST_PROXY=true` seulement derrière un proxy** qui écrase les en-têtes `X-Forwarded-For` et `X-Forwarded-Proto`. Sinon, n'importe qui peut choisir l'adresse sous laquelle le serveur le compte.
- **Gardez les jetons d'accès hors de tout dépôt.** Un jeton d'extension permet d'importer des articles ; un jeton d'agent donne accès aux données du foyer. Un jeton perdu se révoque dans les paramètres.
- **Sauvegardez le volume de données** (`/data` : base SQLite et photos) et tenez l'instance à jour.

## Ce que le serveur fait déjà

Les mots de passe sont conservés sous forme d'empreintes scrypt, les sessions et les jetons d'accès sous forme d'empreintes SHA-256 : aucun n'est stocké en clair. La session du navigateur est un cookie `HttpOnly` et `SameSite=Strict`, que le code de la page ne peut pas lire. Les essais de connexion et les requêtes sont limités en débit. La page de l'application est servie avec une politique de sécurité du contenu qui n'autorise que les scripts de l'instance. Le détail est dans [backend/README.md](backend/README.md).
