# Application VineNote

Application Flutter de l'instance : la même base de code donne la PWA, servie par le serveur, et l'APK Android. Elle ne parle qu'au serveur VineNote de l'utilisateur. Son fonctionnement (session, listes, photos) est décrit dans [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md).

## PWA

```
flutter build web --release --no-web-resources-cdn
```

Le dossier `build/web` est servi par le serveur quand sa variable `WEB_DIR` le désigne : l'application et l'API partagent alors la même adresse, ce qui permet la session par cookie. `flutter run -d chrome` ne convient pas : l'application appelle l'API à l'adresse d'où elle est servie.

La page ne contient aucun script (`web/loading.js` est un fichier à part) : le serveur n'autorise que ses propres fichiers.

## Android

`flutter run -d android` pour un essai ; l'application demande l'adresse du serveur. Elle exige HTTPS, sauf en version de développement où `http://10.0.2.2:8080` (émulateur) ou l'adresse du poste sur le réseau local sont acceptés.

Une version à distribuer se signe avec une vraie clé : copier `android/key.properties.example` vers `android/key.properties` (ignoré par Git) et le remplir. Sans cette clé, la compilation de distribution est refusée ; la clé de développement n'est jamais utilisée.

## Tests

```
flutter analyze
flutter test
```

Les tests n'ont besoin ni de serveur ni de réseau : `test/support/fake_api.dart` remplace le client HTTP par un faux serveur en mémoire. Dans un test de widget, ne pas attendre (`await`) un futur né hors du temps simulé, par exemple l'annulation d'un abonnement : le test se figerait.
