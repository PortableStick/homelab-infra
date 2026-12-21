# Authelia (SSO / 2FA)

Portail d'authentification centralisé, exposé **publiquement** sur **`auth.vindiesel.vip`**. Il protège
les services `*.int` sensibles via **forward-auth Traefik** et sert de **fournisseur OIDC** — Komodo s'y
connecte déjà (voir [OIDC — Komodo se logue via Authelia](#oidc-komodo-se-logue-via-authelia)).
Backend d'utilisateurs : **lldap**. Envoi de mail : stack **smtp-relay** (→ Brevo).

Sources : `hosts/vps-prod/stacks/{authelia,lldap,smtp-relay}/`, `komodo/stacks.toml`,
`secrets/vps/{authelia,lldap,smtp-relay}.env`.

!!! info "Pourquoi le portail est **public** (et pas en `*.int` VPN-only)"
    La zone `*.int.vindiesel.vip` est réservée aux services VPN-only. Le portail Authelia, lui, reste
    **public** : les flux **OIDC** qui s'y connectent (Komodo aujourd'hui, **Forgejo** demain — service
    public sur `git.lucasmasse.net`) impliquent une redirection navigateur cross-domaine vers le portail
    — s'il était VPN-only, ces redirections publiques seraient cassées. Le cookie de session posé sur
    `vindiesel.vip` couvre malgré tout les sous-domaines comme `ldap.int.vindiesel.vip` (correspondance
    par suffixe RFC 6265), donc le forward-auth des services VPN-only fonctionne aussi.

## Vue d'ensemble

| Élément | Choix | Source |
| --- | --- | --- |
| Portail | `auth.vindiesel.vip` (**public**, wildcard `*.vindiesel.vip`) | `authelia/compose.yaml` |
| Rôles | forward-auth Traefik (services `*.int`) **+** fournisseur OIDC (Komodo) | `authelia/compose.yaml` |
| Backend | **lldap** (`ldap://lldap:3890`), base DN `dc=vindiesel,dc=vip` | `configuration.yaml` |
| Politique par défaut | `two_factor` (default_policy `deny`) | `configuration.yaml` |
| 2FA | TOTP + WebAuthn/Passkeys | `configuration.yaml` |
| Sessions | cookie sur `vindiesel.vip`, stockage mémoire | `configuration.yaml` |
| Stockage | SQLite local (`/data/db.sqlite3`) | `configuration.yaml` |
| Mail | relais interne `smtp-relay:587` → Brevo | `configuration.yaml`, `smtp-relay/compose.yaml` |

## Composants (3 stacks)

| Stack | Image | Rôle | Exposition |
| --- | --- | --- | --- |
| `authelia` | `authelia/authelia:4.39.20` | Portail + moteur d'autorisation | `auth.vindiesel.vip` (**public**) |
| `lldap` | `lldap/lldap:v0.6.3-alpine` | Annuaire LDAP + UI d'admin | `ldap.int.vindiesel.vip` (**VPN-only**) |
| `smtp-relay` | `boky/postfix:v5.1.0` | Relais Postfix → smarthost Brevo | interne uniquement (aucun port publié) |

Toutes partagent le réseau Docker externe **`frontend`** : Authelia joint lldap en `ldap://lldap:3890`
et le relais en `submission://smtp-relay:587`, sans publier ces ports sur l'hôte. Les certificats
(`*.vindiesel.vip`, `*.int.vindiesel.vip`) sont déjà émis par le routeur générateur
(voir [Reverse proxy & TLS](reverse-proxy-tls.md)) : **aucun `certresolver`** sur nos routeurs.

## Le middleware forward-auth

La stack `authelia` définit un middleware Traefik réutilisable **`authelia@docker`** :

```yaml
- "traefik.http.middlewares.authelia.forwardauth.address=http://authelia:9091/api/authz/forward-auth"
- "traefik.http.middlewares.authelia.forwardauth.trustForwardHeader=true"
- "traefik.http.middlewares.authelia.forwardauth.authResponseHeaders=Remote-User,Remote-Groups,Remote-Name,Remote-Email"
```

**Protéger un service** = ajouter `authelia@docker` à la liste `middlewares` de son routeur, et une
règle dans `access_control` de `configuration.yaml`. Exemple générique pour un futur service `*.int`
(déjà couvert par la règle `access_control` `*.int.vindiesel.vip` → `two_factor`) :

```yaml
- "traefik.http.routers.monservice.middlewares=monservice-vpn,authelia@docker"
```

!!! note "Komodo n'utilise plus ce middleware"
    Komodo (`komodo.int.vindiesel.vip`) gardait initialement ce double verrou VPN + forward-auth, mais
    est passé à l'authentification **OIDC** native (voir
    [OIDC — Komodo se logue via Authelia](#oidc-komodo-se-logue-via-authelia)) : sa route ne porte plus
    que `int-vpn@file`, sinon l'utilisateur devrait se logger deux fois (forward-auth puis OIDC). Le
    middleware `authelia@docker` reste disponible pour protéger d'autres services `*.int` qui n'ont pas
    (ou pas encore) d'intégration OIDC propre. Rappel : la zone `int` exige `userland-proxy: false` pour
    que l'`ipAllowList` voie la vraie IP source — cf.
    [Exposer un service en VPN-only](exposer-service-vpn-only.md).

## Chemins de données sur l'hôte (à créer avant déploiement)

| Chemin hôte | Monté dans | Service |
| --- | --- | --- |
| `/data/authelia` | `/data` | Authelia (base SQLite `db.sqlite3`) |
| `/data/lldap` | `/data` | lldap (base + config) |

```bash
sudo mkdir -p /data/authelia /data/lldap
```

## Secrets (déchiffrement automatique par Komodo)

Trois fichiers chiffrés SOPS/age (mêmes règles que le reste, cf. [Secrets](secrets-sops.md)) :

| Fichier | Variables |
| --- | --- |
| `secrets/vps/authelia.env` | `AUTHELIA_SESSION_SECRET`, `AUTHELIA_STORAGE_ENCRYPTION_KEY`, `AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET`, `AUTHELIA_AUTHENTICATION_BACKEND_LDAP_PASSWORD`, `AUTHELIA_IDENTITY_PROVIDERS_OIDC_HMAC_SECRET` |
| `secrets/vps/lldap.env` | `LLDAP_JWT_SECRET`, `LLDAP_KEY_SEED`, `LLDAP_LDAP_USER_PASS` |
| `secrets/vps/smtp-relay.env` | `RELAYHOST_USERNAME`, `RELAYHOST_PASSWORD` |

Contrairement au bootstrap manuel de Komodo, ces stacks utilisent le **`pre_deploy`** de
`komodo/stacks.toml` : à chaque déploiement, Komodo rend le `.env` de la stack avant `docker compose up`
(même mécanisme que les stacks Immich) :

```toml
[[stack]]
name = "authelia"
# ...
pre_deploy.path = "hosts/vps-prod/stacks/authelia"
pre_deploy.command = "sops -d ../../../../secrets/vps/authelia.env > .env"
```

Le compose consomme ce fichier via `env_file: .env` (ignoré par `.gitignore`). Pour Authelia, les
variables `AUTHELIA_*` **surchargent** la configuration YAML (les secrets ne sont donc jamais en clair
dans `configuration.yaml`).

!!! danger "Mot de passe admin = mot de passe de bind"
    `LLDAP_LDAP_USER_PASS` (mot de passe de l'admin lldap **Cassetout**) et
    `AUTHELIA_AUTHENTICATION_BACKEND_LDAP_PASSWORD` (mot de passe de bind d'Authelia) doivent être
    **identiques** : Authelia se connecte à lldap avec le compte admin pour rechercher les
    utilisateurs.

## DNS à créer chez Cloudflare (DNS-only)

Le wildcard `*.vindiesel.vip` et `*.int.vindiesel.vip` couvrent déjà les certificats — **aucun CNAME
`_acme-challenge` supplémentaire**. Il faut seulement les enregistrements d'adresse :

| Type | Nom | Valeur | Proxy |
| --- | --- | --- | --- |
| `A` | `auth.vindiesel.vip` | `116.202.22.50` (IP publique — le portail doit être joignable) | DNS-only |
| `A` | `ldap.int.vindiesel.vip` | `<IP Tailscale 100.x du VPS>` (UI d'admin VPN-only) | DNS-only |

## Déploiement (ordre)

1. Créer les dossiers de données (ci-dessus) et les enregistrements DNS.
2. Déployer via Komodo dans l'ordre **smtp-relay → lldap → authelia** (le `after` de `stacks.toml`
   gère l'ordre : `authelia` after `["traefik","lldap","smtp-relay"]`). Le `pre_deploy` rend les `.env`
   automatiquement.
3. **Brevo** : vérifier que l'expéditeur `lucasmasseh@outlook.com` est **validé** comme sender dans
   l'interface Brevo, sinon les mails sont rejetés.
4. Premier login : ouvrir `https://auth.vindiesel.vip`, se connecter avec **Cassetout** + le mot de
   passe admin, puis **enrôler un TOTP et/ou une passkey**.

**Vérifications :**

```bash
dig +short auth.vindiesel.vip            # -> 116.202.22.50
curl -I https://auth.vindiesel.vip       # 200, cert *.vindiesel.vip valide
docker logs authelia 2>&1 | grep -i ldap # bind lldap OK au démarrage
```

Accès à Komodo (`komodo.int.vindiesel.vip`, sur le VPN) : la page Komodo propose un bouton de login
OIDC qui redirige vers le portail Authelia (2FA), puis renvoie l'utilisateur connecté sur Komodo — pas
de forward-auth Traefik sur cette route (voir [OIDC —
Komodo se logue via Authelia](#oidc-komodo-se-logue-via-authelia)).

## Gestion des utilisateurs

Les utilisateurs et groupes se gèrent dans l'**UI lldap** (`https://ldap.int.vindiesel.vip`,
VPN-only), pas dans Authelia. Un groupe `admins` peut ensuite servir de `subject: 'group:admins'` dans
des règles `access_control` plus fines.

!!! note "Casse du nom d'utilisateur"
    lldap traite les identifiants sans tenir compte de la casse ; le bind DN
    `uid=Cassetout,ou=people,dc=vindiesel,dc=vip` matche donc quelle que soit la casse stockée. Si un
    bind échoue au démarrage, essayer l'identifiant en minuscules.

## OIDC — Komodo se logue via Authelia

Komodo n'utilise **pas** son login intégré : il est client OIDC d'Authelia
([guide officiel](https://www.authelia.com/integration/openid-connect/clients/komodo/)).

- Client `komodo` déclaré dans `identity_providers.oidc` de `configuration.yaml` (secret client sous forme
  de **hash pbkdf2** ; le secret en clair est `KOMODO_OIDC_CLIENT_SECRET` dans `komodo.env`).
- Komodo : `KOMODO_OIDC_ENABLED=true`, `KOMODO_OIDC_PROVIDER=https://auth.vindiesel.vip`,
  `KOMODO_OIDC_CLIENT_ID/SECRET` (dans `komodo.env`). Callback `…/auth/oidc/callback`.
- `hmac_secret` OIDC → `AUTHELIA_IDENTITY_PROVIDERS_OIDC_HMAC_SECRET` (`authelia.env`).
- La route Komodo n'a **plus** `authelia@docker` (l'OIDC fait l'auth) — seulement `int-vpn@file`.

!!! danger "Clé de signature OIDC = fichier sur l'hôte (hors git), à sauvegarder"
    Authelia signe les jetons OIDC avec une clé RSA privée, montée depuis `/data/authelia/oidc-issuer.pem`.
    Elle **ne se fournit pas par variable d'environnement** (`AUTHELIA_IDENTITY_PROVIDERS_OIDC_JWKS_0_KEY_FILE`
    n'existe pas) : elle est déclarée en `jwks` dans `configuration.yaml`, lue via le filtre de template
    Sprig `{{ secret "/data/oidc-issuer.pem" | mindent 10 "|" | msquote }}`, ce qui exige
    `X_AUTHELIA_CONFIG_FILTERS=template` dans l'environnement du conteneur (`compose.yaml`). Comme la clé
    age, elle **vit sur l'hôte**, pas dans le dépôt. `scripts/bootstrap.sh` la génère automatiquement
    (idempotent) en même temps que les dossiers de données ; à sauvegarder (Bitwarden). Génération
    manuelle si besoin :

    ```bash
    openssl genrsa -out /data/authelia/oidc-issuer.pem 4096
    chmod 600 /data/authelia/oidc-issuer.pem
    ```

    Sa perte n'est pas dramatique (regénérer invalide juste les sessions OIDC en cours).

!!! note "Premier login OIDC : promouvoir l'utilisateur admin"
    Le compte créé au 1ᵉʳ login OIDC n'est pas forcément admin. `KOMODO_LOCAL_AUTH` reste `true` comme
    filet : se connecter en `admin` local pour activer/promouvoir l'utilisateur OIDC, puis (optionnel)
    passer `KOMODO_LOCAL_AUTH=false` pour ne garder qu'Authelia.

### mangetout (PocketBase) — client OIDC actif

Second client OIDC **déjà en production** (`configuration.yaml`, `identity_providers.oidc.clients`),
consommé par PocketBase de la stack [mangetout](mangetout.md) :

- `client_id: 'mangetout'`, `public: false`, `require_pkce: true` (S256), `authorization_policy: 'two_factor'`.
- `client_secret` : **hash pbkdf2** dans `configuration.yaml` ; le secret en clair est
  `OIDC_CLIENT_SECRET` dans `secrets/vindiesel/mangetout.env` (saisi dans l'UI OAuth2 de PocketBase).
- `redirect_uris: ['https://pb.vindiesel.vip/api/oauth2-redirect']`, scopes `openid profile email`.
- Particularité : `pb.vindiesel.vip` est **public** (pas de forward-auth Authelia devant) — c'est
  **PocketBase qui pilote lui-même le flux OIDC** vers Authelia. Le cookie de session posé sur
  `vindiesel.vip` couvre le sous-domaine, donc la redirection cross-domaine fonctionne.

**Forgejo (à venir)** : même principe, déclarer un client `forgejo` et brancher l'auth source OIDC côté
`git.lucasmasse.net` (portail public → redirection cross-domaine OK).

## Dépannage (pièges rencontrés)

| Symptôme | Cause | Correctif |
| --- | --- | --- |
| Une nouvelle règle `access_control` reste sans effet : `403` au lieu d'une redirection vers le portail | Le conteneur tourne encore sur l'ancien `configuration.yaml` — le bind mount de fichier a capturé l'inode que `git` a remplacé | `docker compose up -d --force-recreate` ; vérifier avec `docker exec authelia grep -c '<domaine>' /config/configuration.yml` (voir [Komodo](komodo.md)) |
| lldap crée l'admin sous `admin` au lieu du nom voulu ; bind Authelia en échec (`LDAP Result Code 49 "Invalid Credentials"`) | `LLDAP_LDAP_USER_NAME` n'existe pas côté lldap (variable ignorée) | utiliser `LLDAP_LDAP_USER_DN` pour fixer le nom de l'admin |
| Notification mail Authelia/Brevo en échec : `535 5.7.8 Authentication failed` | `RELAYHOST_PASSWORD` = mot de passe du compte Brevo au lieu de la **clé SMTP** | `RELAYHOST_USERNAME` = login SMTP (`xxxxx@smtp-brevo.com`), `RELAYHOST_PASSWORD` = clé SMTP Brevo (`xsmtpsib-…`) |
| `535` persiste après correction de la clé SMTP | `boky/postfix` écrit `/etc/postfix/sasl_passwd` sur un **volume anonyme persistant** : les lignes s'accumulent à chaque démarrage et l'ancienne valeur gagne au lookup `postmap` | `docker compose down -v` puis redéployer, pour repartir d'un `sasl_passwd` vierge |
| Authelia refuse de démarrer : `identity_providers: oidc: option 'jwks' is required` (ou l'env `..._JWKS_0_KEY_FILE` signalé « not expected ») | la clé de signature OIDC ne se fournit pas par variable d'environnement | déclarer `jwks` dans `configuration.yaml` via `{{ secret "/data/oidc-issuer.pem" }}` + `X_AUTHELIA_CONFIG_FILTERS=template` (voir plus haut) |

---

**Sources :** `hosts/vps-prod/stacks/{authelia,lldap,smtp-relay}/`, `komodo/stacks.toml`,
`secrets/vps/*.env` du dépôt · [Authelia](https://www.authelia.com/) ·
[lldap](https://github.com/lldap/lldap) · [boky/postfix](https://github.com/bokysan/docker-postfix) ·
[Brevo SMTP](https://www.brevo.com/).
