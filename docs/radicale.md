# Radicale (CalDAV de quanban)

Serveur [CalDAV](https://radicale.org/v3.html) de l'application **quanban** (calendrier, tâches et kanban).
Les clients (quanban sur Fedora et Android, DAVx⁵, Thunderbird) s'y synchronisent en **Basic auth**.
Exposé en **public durci** sur `cal.lucasmasse.net` : la synchro mobile doit marcher hors du domicile,
sans VPN. Déployé par Komodo sur l'hôte **`vps-prod`** (serveur `Local`) en GitOps.

Sources : `hosts/vps-prod/stacks/radicale/`, `secrets/vps/radicale.env`, `komodo/stacks.toml`.

## Composants

| Élément | Valeur |
| --- | --- |
| Image | `radicale-cheroot:3.9.3`, construite par Komodo depuis le `Dockerfile` : image officielle `ghcr.io/kozea/radicale:3.9.3@sha256:93f3677e…` (épinglée au digest de la manifest list) + serveur HTTP **cheroot** |
| Exposition | `cal.lucasmasse.net` (public), port interne `5232`, réseau `frontend` |
| Données | volume Docker nommé `radicale-data` → `/var/lib/radicale` |
| Comptes | fichier `users` (htpasswd bcrypt) rendu par `pre_deploy` depuis `secrets/vps/radicale.env` |

!!! info "Pourquoi une image construite"
    Le serveur HTTP intégré de Radicale est prévu pour les tests (avertissement au démarrage). L'image
    officielle ne contient ni `cheroot` ni `hypercorn`. Le `Dockerfile` ajoute `cheroot` avec des
    versions et des **empreintes SHA-256 épinglées** (`requirements.txt`, `pip --require-hashes`) :
    un paquet modifié sur PyPI fait échouer le build au lieu d'entrer dans l'image.

!!! info "Pourquoi un volume nommé et pas `/data/radicale`"
    Periphery tourne en conteneur et ne voit pas `/data` : un `pre_deploy` ne peut pas créer ni
    `chown` ce dossier. Le volume nommé est initialisé par Docker avec le propriétaire de
    `/var/lib/radicale` dans l'image (uid `1000`), sans étape manuelle sur l'hôte.
    Chemin sur l'hôte : `/var/lib/docker/volumes/radicale-data/_data`.

## Sécurité

Public sans Authelia, comme Obsidian LiveSync : les clients CalDAV parlent Basic auth directement,
un forward-auth **casserait la synchro**. La protection repose sur les couches suivantes.

| Couche | Mesure |
| --- | --- |
| TLS | wildcard `*.lucasmasse.net` de Traefik, HSTS et en-têtes `secure-headers@file` de l'entrypoint `websecure` |
| Authentification | htpasswd **bcrypt**, aucun accès anonyme, `owner_only` (chaque compte ne voit que ses calendriers) |
| Force brute | délai de Radicale après chaque échec (`[auth] delay = 2`, mesuré ~2,5 s), `ratelimit` Traefik par IP (10 req/s, rafale 60), `inflightreq` (20 requêtes simultanées par IP) |
| Taille | corps de requête plafonné à 10 Mo (Traefik `buffering` et `max_content_length` de Radicale) |
| Surface | interface web désactivée (`[web] type = none`), en-tête `Server` retiré par Traefik |
| Conteneur | utilisateur `1000:1000`, `read_only`, `cap_drop: ALL`, `no-new-privileges`, `/tmp` en tmpfs, limites `pids`/mémoire/CPU, healthcheck (PROPFIND sans identifiants = 401) |
| Secrets | comptes chiffrés SOPS/age (dépôt **public**), fichier `users` rendu au déploiement en `600` pour l'uid 1000, `.env` effacé aussitôt |
| Historique | chaque modification est commitée dans un dépôt Git interne au stockage (`[storage] hook`) : retour arrière possible sur n'importe quel changement |

!!! warning "Mot de passe fort obligatoire"
    C'est la barrière principale sur Internet. Utiliser un mot de passe long et aléatoire, propre à ce
    service (gestionnaire de mots de passe).

## Créer ou modifier un compte

Le hash se calcule **sur le poste**, le mot de passe n'apparaît jamais dans le dépôt. Le script
demande le mot de passe (`htpasswd -nB`), puis chiffre la ligne obtenue avec SOPS :

```bash
scripts/radicale-user.sh lucas
```

Il écrit une ligne `RADICALE_USER_<NOM>='nom:$2y$05$...'` par compte dans
`secrets/vps/radicale.env` (chiffré). Créer le fichier ne demande que la clé publique de
`.sops.yaml` ; ajouter un compte à un fichier existant demande aussi la clé privée age (lecture).
Au rendu, les guillemets sont retirés et la valeur est copiée telle quelle dans `users`.

Puis commit, push, et **Deploy** de la stack `radicale` dans Komodo (le `pre_deploy` régénère `users`).

## Premier déploiement

1. Le DNS est déjà couvert : `*.lucasmasse.net` pointe vers le VPS.
2. Créer `secrets/vps/radicale.env` avec `scripts/radicale-user.sh` (section précédente), commit et push.
3. Fusionner la branche, laisser le resource sync créer la stack, puis **Deploy**.
4. Dans quanban : Fichier > Compte CalDAV, adresse `https://cal.lucasmasse.net/`, utilisateur et mot
   de passe. Les calendriers des contextes (ESEO, HUTC, Perso) sont créés à la première synchro.

## Vérifications

```bash
curl -s -o /dev/null -w '%{http_code}\n' -X PROPFIND https://cal.lucasmasse.net/          # 401
# curl demande le mot de passe : en taper un faux
curl -s -o /dev/null -w '%{http_code} %{time_total}s\n' -u lucas -X PROPFIND \
  https://cal.lucasmasse.net/                                                              # 401 après ~2 s
curl -s -I https://cal.lucasmasse.net/.well-known/caldav | head -3                         # 301 vers /
curl -s -I https://cal.lucasmasse.net/ | grep -i '^server'                                 # rien
```

## Sauvegarde et retour arrière

- **Historique** : `docker exec -it radicale sh -c 'cd /var/lib/radicale/collections && git log --oneline'`,
  puis `git revert` ou `git checkout <commit> -- <fichier>` pour revenir sur un changement.
- **Copie** : les données tiennent dans le volume `radicale-data`.

!!! danger "Pas de sauvegarde hors du VPS"
    Comme le reste du VPS (voir [Restauration complète](restauration.md)), le volume n'est pas encore
    copié hors site. Les appareils gardent une copie complète locale (quanban, DAVx⁵), mais une perte
    du VPS perdrait l'historique Git. À ajouter avec la future sauvegarde Storage Box.
