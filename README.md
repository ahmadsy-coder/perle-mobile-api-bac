# Dahira Platform API

## Démarrage local avec Docker

1. Installer Docker Desktop avec Docker Compose.
2. Lancer l'API et PostgreSQL :

   ```sh
   docker compose up --build
   ```

3. Vérifier l'API sur `http://localhost:3000/health` et ouvrir Swagger sur `http://localhost:3000/api/docs`.

Compose crée une base PostgreSQL locale persistée dans le volume `postgres_data`. Au démarrage, le conteneur API applique les migrations avec `prisma migrate deploy`.

Les valeurs par défaut de Compose servent au développement local. Pour les remplacer, créez un fichier `.env` à la racine avec `POSTGRES_PASSWORD`, `JWT_SECRET` et `JWT_REFRESH_SECRET`. Ne publiez pas ce fichier.

## Essai depuis un téléphone

Le téléphone et l'ordinateur doivent être sur le même réseau Wi-Fi. Trouvez l'adresse IP locale de l'ordinateur (`ipconfig` sous Windows, `ip addr` sous Linux), puis utilisez dans l'application mobile :

```text
http://ADRESSE_IP_DE_L_ORDINATEUR:3000
```

Autorisez le port 3000 dans le pare-feu de l'ordinateur si nécessaire. Android Emulator utilise généralement `http://10.0.2.2:3000` pour joindre le port publié sur l'ordinateur hôte. Les clients mobiles natifs n'envoient normalement pas d'en-tête `Origin`; le CORS actuel les accepte.

## CI et publication sur Docker Hub

Le workflow `.github/workflows/ci-cd.yml` s'exécute sur les pull requests et les push vers `main`/`master`. Il installe les dépendances, démarre PostgreSQL, applique les migrations et lance les tests. Après succès, un push de branche ou un tag `vX.Y.Z` construit et publie l'image.

Pour publier également l'image sur Docker Hub, ajoutez ces secrets du dépôt GitHub dans **Settings → Secrets and variables → Actions** :

- `DOCKERHUB_USERNAME`: identifiant Docker Hub.
- `DOCKERHUB_TOKEN`: token d'accès Docker Hub avec droit de push.

Quand ces deux secrets existent, l'image est publiée sous `DOCKERHUB_USERNAME/dahira-platform`, avec des tags de branche, commit et version. Sans eux, le workflow construit et vérifie l'image sans publication, afin que le build de Render ne soit pas bloqué.

## Déploiement sur Render

Le fichier `render.yaml` décrit un Blueprint Render qui construit le Dockerfile du dépôt, crée une base PostgreSQL et relie les deux services. Il choisit la région Frankfurt pour les deux services, applique les migrations au démarrage et utilise `/health` comme contrôle de disponibilité. Pour le créer, pousse d'abord ces changements sur GitHub, puis dans Render choisis **New → Blueprint**, connecte le dépôt et vérifie les plans affichés avant de confirmer la création. Le Blueprint demande les plans gratuits.

Render donnera une URL publique du type `https://perle-mobile-api.onrender.com`. C'est cette URL HTTPS, sans `localhost`, que l'application mobile doit utiliser quel que soit son réseau. L'API écoute sur le port `PORT` fourni par Render et accepte les requêtes des clients natifs sans en-tête `Origin`.

Les offres gratuites Render conviennent aux essais, mais Render arrête une API gratuite après 15 minutes sans trafic; le premier appel suivant peut attendre environ une minute. La base PostgreSQL gratuite est limitée à 1 Go, expire au bout de 30 jours, n'a pas de sauvegardes et peut être supprimée après une période de grâce de 14 jours. Exporte les données avant cette échéance ou passe la base à un plan payant si tu veux la conserver. Render limite aussi l'espace de travail à une base gratuite active et à 750 heures d'instances gratuites par mois. [Détails des limites Render](https://render.com/docs/free).

Cloudinary n'est plus obligatoire pour démarrer l'API. Tant que ses identifiants ne sont pas configurés, les routes d'upload d'images ne pourront pas téléverser de fichiers. Les paiements Wave et les notifications externes restent également non configurés.

## Déploiement sur un serveur

Configurez au minimum `NODE_ENV=production`, `DATABASE_URL`, `DIRECT_URL`, `JWT_SECRET` et `JWT_REFRESH_SECRET`. Ajoutez les trois variables Cloudinary si les uploads d'images doivent fonctionner. Définissez `TRUST_PROXY=1` si l'API est derrière exactement un proxy de confiance; utilisez `0` pour un accès direct. Configurez le proxy ou l'hébergeur pour terminer TLS et exposer l'API en HTTPS.

L'image exécute les migrations avant de démarrer le serveur. Pour le service PostgreSQL, utilisez une base persistante et mettez en place ses sauvegardes séparément.
