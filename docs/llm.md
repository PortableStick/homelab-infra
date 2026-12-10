# LLM local (llama.cpp + Open WebUI)

Chat LLM auto-hébergé sur l'hôte `vindiesel` (serveur Komodo `docker-vindiesel`), avec recherche
web, exposé publiquement sur **`llm.vindiesel.vip`** derrière un login **OIDC Authelia (2FA)**.

Source : `hosts/vindiesel/stacks/llm/`, `komodo/stacks.toml` (stack `llm`),
`secrets/vindiesel/llm.env`, client OIDC `open-webui` dans `hosts/vps-prod/stacks/authelia/configuration.yaml`,
routeur `llm` dans `hosts/vps-prod/stacks/traefik/dynamic/home-vindiesel.yaml`.

## Vue d'ensemble

| Service | Image | Rôle | Réseaux | Exposition |
| --- | --- | --- | --- | --- |
| `llama` | `ghcr.io/ggml-org/llama.cpp:server-vulkan` (digest épinglé) | `llama-server`, API OpenAI-compatible, GPU Arc A380 en Vulkan | `llm_internal`, `proxy` | `llm-api.int.vindiesel.vip` (**VPN-only** + clé `LLAMA_API_KEY`) |
| `webui` | `ghcr.io/open-webui/open-webui:main` (digest épinglé, v0.14.0) | Interface de chat, recherche web | `proxy`, `llm_internal` | `llm.vindiesel.vip` (public, OIDC) |
| `searxng` | `searxng/searxng` (digest épinglé) | Métamoteur appelé par Open WebUI (format JSON) | `llm_internal`, `llm_egress` | aucune |

`llm_internal` est un réseau Docker `internal: true` : `llama` n'a aucune sortie Internet.
`searxng` sort par `llm_egress` pour interroger les moteurs ; `webui` sort par `proxy`
(découverte OIDC, lecture des pages trouvées).

Chemin du trafic : client → Traefik VPS (`websecure`, wildcard `*.vindiesel.vip`) → tailnet →
Traefik `vindiesel` (`web`, `100.65.11.58:80`) → `llm_webui:8080`. Même schéma que mangetout.

## Modèle

| Élément | Valeur |
| --- | --- |
| Repo HF | `SC117/Qwen4-35B-A3B-abliterated-UD-GGUF` (public), variante **UD-Q4_K_M**, révision `8e83888d9935112e126c806a859fa32c17a6cba7` |
| Fichiers | `Qwen4-35B-A3B-abliterated-UD-Q4_K_M-00001-of-00002.gguf` (23 664 328 800 octets, modèle) et `…-00002-of-00002.gguf` (11 520 258 240 octets, table Engram) |
| SHA-256 | vérifiés contre les oid LFS HF au téléchargement (voir commande) |
| Emplacement hôte | `/data/llm/models/q4/` (hors Git) ; le shard 2 est chargé automatiquement d'après le nom du shard 1 |
| Architecture | `qwen4exp`, 41 couches, MoE 256 experts / 8 actifs, tête MTP (`nextn`) |

Téléchargement (une fois, sur l'hôte) :

```bash
mkdir -p /data/llm/models/q4 && cd /data/llm/models/q4
B=https://huggingface.co/SC117/Qwen4-35B-A3B-abliterated-UD-GGUF/resolve/8e83888d9935112e126c806a859fa32c17a6cba7/UD-Q4_K_M
for f in Qwen4-35B-A3B-abliterated-UD-Q4_K_M-0000{1,2}-of-00002.gguf; do curl -fL -C - --retry 20 -o $f $B/$f; done
sha256sum Qwen4-35B-A3B-abliterated-UD-Q4_K_M-*.gguf   # comparer aux oid LFS de la page HF
```

!!! note "Historique du choix (2026-12-10)"
    Premier modèle : `orcarouter/…-abliterated-GGUF` Mix-31G (gated, experts IQ3_S/IQ4_XS). Testés puis
    écartés : GSQ-RCO abliterated IQ2_S / IQ3_XXS (i-quants, lents à décoder sur CPU), Q4_0
    `Quat3rnion`. Ternaires (TernaryNet, Bonsai) : noyaux CUDA/Metal seulement. Détail dans le bench.

## Réglages llama-server et bench

Bench du 2026-12-10, build 13151, génération (tok/s), `-fa on -lzm on -ot per_layer_token_embd=CPU`,
12 threads. L'hôte partage son Xeon avec d'autres VM : bruit de ±0,5 tok/s.

| Configuration | tok/s |
| --- | --- |
| CPU seul (`-ngl 0`) | 6,5 |
| GPU + tous les experts en RAM (`-ncmoe 41`) | 5,8 |
| `-ncmoe 33` (max statique avant OOM VRAM) | 8,2-9,1 |
| `--moe-cache-mib 2500`, `--moe-cache-cpu-share` 0 / 0,5 / 1 | 6,2 / 6,0 / 8,0 |
| MTP, `-ncmoe 36`, `-ub 256` (Mix-31G) | ~12 (prompt court) |
| MTP avec `--spec-draft-n-max` 2 / 4 | 11,2 / 10,1 |


Comparaison des quants abliterated (MTP, `-ub 512`, prompt 920 tokens à froid, génération 160 tokens) :

| Quant | `-ncmoe` | Prompt (tok/s) | Génération (tok/s) | VRAM |
| --- | --- | --- | --- | --- |
| Mix-31G orcarouter (IQ3_S/IQ4_XS/Q4_K) | 36 | ~54-81 | 10-11 | ~5,7 Gio |
| GSQ-RCO IQ3_XXS | 36 | ~85 (2e passe) | 7,7 | 5,0 Gio |
| GSQ-RCO IQ2_S | 34 | ~87 (2e passe) | 9,0 | 5,3 Gio |
| Q4_0 (Quat3rnion) | 36 | 64 | 10,0 | 5,1 Gio |
| **UD-Q4_K_M (SC117), retenu** | **38** | 55 | **11,4** | 5,76 Gio |

Les i-quants (IQ1/IQ2/IQ3) passent par des grilles de 256 à 2048 motifs : peu d'octets, mais coûteux
à décoder en AVX2. Comme ~90 % des experts tournent sur le CPU, un fichier plus petit en i-quants est
**plus lent** qu'un Q4_K plus gros. `-ub 512` au lieu de 256 : prompt ~+50 %.

Enseignements :

- Le goulot est le **calcul des experts sur le CPU** (Xeon E5-2680 v4, AVX2 sans AVX-512, quants IQ
  coûteux), pas la bande passante RAM ni le PCIe. Le débit ne monte qu'avec le nombre de couches
  d'experts portées par la A380.
- **MTP** (tête de prédiction intégrée au modèle) : +40-50 %. Il consomme de la VRAM, d'où
  `-ncmoe 36` au lieu de 33.
- **`--lazy-mode on`** + `-ot per_layer_token_embd=CPU` : la table Engram est lue à la demande depuis
  le disque, elle n'occupe pas la RAM en permanence.
- Le cache d'experts (`--moe-cache-mib`) ne bat pas le placement statique ici : son chemin rapide
  (lookup dans le graphe) n'existe qu'en CUDA, le chemin générique synchronise l'hôte à chaque couche.
- VRAM : la A380 a 6 Go ; Immich ML (OpenVINO) en occupe ~1 Go. Avec UD-Q4_K_M + MTP + `-ub 512`,
  `-ncmoe 36` = `ErrorOutOfDeviceMemory`.

## API pour agents (`llm-api.int.vindiesel.vip`)

API OpenAI-compatible de `llama-server`, joignable **uniquement depuis le tailnet** (DNS wildcard
`*.int` vers l'IP Tailscale du VPS + middleware `int-vpn`) et protégée par la clé `LLAMA_API_KEY`
(`secrets/vindiesel/llm.env`).

| Paramètre client | Valeur |
| --- | --- |
| Base URL | `https://llm-api.int.vindiesel.vip/v1` |
| Clé | `LLAMA_API_KEY` (en-tête `Authorization: Bearer …`) |
| Modèle | `qwen4-35b-a3b` |
| Contexte | 65 536 tokens (cache KV q8_0) |
| Outils | format OpenAI `tools` / `tool_calls` (`--jinja`) |
| Thinking | coupé par défaut (`--reasoning off`) ; à réactiver par requête : `"chat_template_kwargs": {"enable_thinking": true}` |

Mesure du 2026-12-10 (26 outils, prompt système ~10k tokens, thinking off) : 1er tour à froid
**198 s** (prompt à ~51 tok/s), appel d'outil correct ; 2e tour grâce au cache de préfixe **7,4 s**.
`--cache-ram` (8 Gio par défaut) garde les préfixes en RAM, même si un chat s'intercale.

Adapté aux agents légers à prompt système stable (automatisations, bots, recherche). Inadapté aux
agents de code sur un vrai dépôt : chaque tranche de 5 000 tokens nouveaux (fichier lu, sortie de
commande) coûte ~1 min 30. Un seul slot (`-np 1`) : une requête à la fois, chat compris.

## Authentification

- Open WebUI : `ENABLE_LOGIN_FORM=false`, `ENABLE_SIGNUP=false`, `ENABLE_OAUTH_SIGNUP=true`.
  Seul le bouton **Authelia** existe. La politique du client OIDC est `two_factor`.
- **Le premier compte créé devient admin.** Se connecter soi-même en premier, juste après le premier
  déploiement. Les comptes suivants arrivent en `pending` (`DEFAULT_USER_ROLE`) et doivent être
  validés dans *Admin Panel → Users*.
- `ENABLE_OAUTH_PERSISTENT_CONFIG=false` : la config OAuth est relue de l'environnement à chaque
  démarrage, pas de dérive via l'UI.
- Pas de forward-auth `authelia@docker` devant le routeur (double login sinon, cf. Komodo).
- L'API `llama-server` n'est exposée qu'en VPN (voir ci-dessus) ; Open WebUI l'appelle en interne avec `OPENAI_API_KEY` (= `LLAMA_API_KEY`).

## Budget de prompt (pourquoi certaines options d'Open WebUI sont coupées)

Le prompt est traité à ~35 tok/s (experts MoE sur CPU) et llama-server n'a qu'un slot. Symptôme vécu
le 2026-12-10 : un « COUCOU » restait sans réponse plusieurs minutes. Cause : Open WebUI 0.14 est en
appel d'outils **natif** par défaut et injecte les schémas de tous ses outils intégrés à chaque
message (~7 500 tokens), après une génération de titre qui occupait déjà le slot.

Correctifs dans `compose.yaml` :

- `DEFAULT_MODEL_PARAMS={"function_calling": "legacy"}` : pas d'outils intégrés ; la recherche web
  passe par le bouton du chat (RAG classique) ;
- génération de titre, tags, suggestions et autocomplétion désactivée ;
- `BYPASS_WEB_SEARCH_WEB_LOADER=true` : seuls les extraits SearXNG sont injectés, pas les pages ;
- `ENABLE_PERSISTENT_CONFIG=false` : l'environnement fait foi à chaque démarrage (sinon ces valeurs
  sont figées en base au premier lancement). Contrepartie : un réglage fait dans *Admin Panel* et
  couvert par une variable d'environnement est perdu au redémarrage.

## Secrets

`secrets/vindiesel/llm.env` (SOPS/age), rendu en `.env` par le `pre_deploy` :
`LLAMA_API_KEY`, `OPENAI_API_KEY`, `WEBUI_SECRET_KEY`, `OAUTH_CLIENT_SECRET`, `SEARXNG_SECRET`.
Le hash pbkdf2 de `OAUTH_CLIENT_SECRET` est dans la config Authelia (client `open-webui`).

## Prérequis hôte (`docker-vindiesel`)

!!! danger "Firmware GPU Intel"
    Sans le paquet **`firmware-intel-graphics`** (Debian trixie, dépôt `non-free-firmware`), le driver
    `i915` ne trouve pas `dg2_guc_70.bin` / `dg2_dmc_ver2_08.bin` et déclare la A380 **wedged** au
    boot : `/dev/dri` existe mais aucun calcul GPU ne marche (llama.cpp **et** Immich ML). Corrigé
    le 2026-12-10 : `apt install firmware-intel-graphics`, puis reboot de la VM. Vérification :
    `dmesg | grep -i guc` doit afficher `GUC: submission enabled`.

- Pas de Resizable BAR (`Using a reduced BAR size of 256MiB`) : à activer dans le BIOS de l'hôte
  physique et le passthrough Proxmox si possible.
- `/data/llm/models` (modèle) et `/data/llm/open-webui` (base Open WebUI) sur le disque système.

## Déploiement

1. Modèle téléchargé et vérifié dans `/data/llm/models` (voir plus haut).
2. Déployer **`authelia`** (nouveau client OIDC), puis **recréer** le conteneur : le fichier
   `configuration.yaml` est un bind mount de fichier (cf. [Komodo](komodo.md), piège de l'inode) :

    ```bash
    cd /etc/komodo/stacks/authelia/hosts/vps-prod/stacks/authelia
    docker compose up -d --force-recreate
    ```

3. Déployer **`traefik`** (VPS) : le répertoire `dynamic/` est relu tout seul, le redéploiement suffit.
4. Déployer **`llm`** (resource sync puis *Deploy*). Le premier démarrage de `llama` prend une à deux
   minutes (chargement du modèle) ; le healthcheck laisse 5 min.
5. Ouvrir `https://llm.vindiesel.vip`, se connecter via Authelia → compte admin.

## Vérifications

```bash
# GPU et modèle chargés
docker logs llm_llama 2>&1 | grep -E "Vulkan0|MTP|server is listening"
# API protégée : 401 sans clé
docker exec llm_webui curl -s -o /dev/null -w "%{http_code}\n" http://llama:8080/v1/models
# SearXNG répond en JSON
docker exec llm_webui curl -s "http://searxng:8080/search?q=test&format=json" | head -c 200
```
