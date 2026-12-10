#!/bin/sh
# Ajoute (ou remplace) un compte Radicale dans secrets/vps/radicale.env, chiffré SOPS.
# Le mot de passe est demandé par htpasswd dans le terminal : il ne passe ni par un argument
# ni par un fichier en clair. Seul le hash bcrypt est chiffré puis écrit dans le dépôt.
#
# Usage : scripts/radicale-user.sh <utilisateur>
# Création du fichier : seule la clé publique (.sops.yaml) est nécessaire.
# Ajout à un fichier existant : il faut aussi la clé privée age (lecture de l'existant).
set -eu
cd "$(dirname "$0")/.."
USER_NAME=${1:?usage : scripts/radicale-user.sh <utilisateur>}
FILE=secrets/vps/radicale.env
KEY="RADICALE_USER_$(printf '%s' "$USER_NAME" | tr '[:lower:].-' '[:upper:]__')"

TMP=$(mktemp)
trap 'shred -u "$TMP" "$TMP.new" 2>/dev/null || rm -f "$TMP" "$TMP.new"' EXIT INT TERM
if [ -s "$FILE" ]; then
  sops decrypt "$FILE" > "$TMP"
fi

LINE=$(htpasswd -nB "$USER_NAME" | head -n 1)
# Remplace la ligne du compte s'il existe déjà
grep -v "^$KEY=" "$TMP" > "$TMP.new" || true
printf "%s='%s'\n" "$KEY" "$LINE" >> "$TMP.new"

sops encrypt --input-type dotenv --output-type dotenv --filename-override "$FILE" "$TMP.new" > "$FILE.chiffre"
mv "$FILE.chiffre" "$FILE"
echo "Compte $USER_NAME écrit (chiffré) dans $FILE"
