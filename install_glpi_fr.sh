#!/bin/bash
#
# ScriptGLPI - Installation automatisée de GLPI sur Debian / Ubuntu
# Apache + MariaDB + PHP
#

# Vérifier que le script est exécuté avec bash (doit être fait en premier)
if [ -z "$BASH_VERSION" ]; then
    echo "❌ Ce script doit être exécuté avec bash, pas avec sh."
    exit 1
fi

# Vérifier que le script est exécuté avec des privilèges root
if [ "$EUID" -ne 0 ]; then
    echo "❌ Vous devez exécuter ce script avec sudo."
    exit 1
fi

set -Eeuo pipefail

# === Paramètres par défaut ===
DEFAULT_GLPI_VERSION="11.0.13"
GLPI_DIR="/var/www/glpi"
GLPI_CONFIG_DIR="/etc/glpi"
GLPI_VAR_DIR="/var/lib/glpi"
GLPI_LOG_DIR="/var/log/glpi"
LOG_FILE="/var/log/glpi_install.log"
TOTAL_STEPS=11
STEP=0

export DEBIAN_FRONTEND=noninteractive

# Toute la sortie est aussi enregistrée dans le fichier de log
touch "$LOG_FILE" && chmod 600 "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1
echo "===== Installation GLPI - $(date) ====="

trap 'echo "❌ Erreur à la ligne $LINENO (commande : $BASH_COMMAND). Consultez $LOG_FILE"' ERR

# === Fonctions utilitaires ===
step() {
    STEP=$((STEP + 1))
    echo
    echo "[$STEP/$TOTAL_STEPS] $*"
}

# version_ge A B : vrai si A >= B
version_ge() {
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$2" ]
}

# ask_yes_no "question" : vrai si l'utilisateur répond o/oui
ask_yes_no() {
    local answer
    read -r -p "$1 (o/N) : " answer
    [[ "${answer,,}" =~ ^(o|oui|y|yes)$ ]]
}

# set_php_ini clé valeur fichier : définit (ou ajoute) une directive php.ini
set_php_ini() {
    local key="$1" value="$2" file="$3"
    if grep -Eq "^[[:space:]]*;?[[:space:]]*${key}[[:space:]]*=" "$file"; then
        sed -i -E "s|^[[:space:]]*;?[[:space:]]*${key}[[:space:]]*=.*|${key} = ${value}|" "$file"
    else
        echo "${key} = ${value}" >> "$file"
    fi
}

# Échappe une chaîne pour l'utiliser entre apostrophes dans une requête SQL
sql_escape() {
    local s="${1//\\/\\\\}"
    printf '%s' "${s//\'/\\\'}"
}

# Le paquet phpX.Y est-il disponible dans les dépôts configurés ?
php_available() {
    apt-cache show "php$1" > /dev/null 2>&1
}

# === Détection de la distribution ===
step "Détection de la distribution Linux..."
if [ ! -f /etc/os-release ]; then
    echo "❌ Impossible de détecter la distribution (fichier /etc/os-release introuvable)."
    exit 1
fi
# shellcheck disable=SC1091
source /etc/os-release
DISTRO="${ID:-inconnu}"
DISTRO_VERSION="${VERSION_ID:-}"
CODENAME="${VERSION_CODENAME:-}"

case "$DISTRO" in
    ubuntu|debian)
        ;;
    *)
        if [[ "${ID_LIKE:-}" == *ubuntu* ]]; then
            DISTRO="ubuntu"
            CODENAME="${UBUNTU_CODENAME:-$CODENAME}"
            echo "⚠️  Distribution dérivée d'Ubuntu détectée ($ID), non testée."
        elif [[ "${ID_LIKE:-}" == *debian* ]]; then
            DISTRO="debian"
            echo "⚠️  Distribution dérivée de Debian détectée ($ID), non testée."
        else
            echo "❌ Distribution $DISTRO non supportée par ce script."
            exit 1
        fi
        ;;
esac
echo "✅ Distribution détectée : $DISTRO $DISTRO_VERSION ($CODENAME)"

# === Choix de la version de GLPI ===
GLPI_VERSION="$DEFAULT_GLPI_VERSION"
echo "Ce script installe par défaut GLPI $DEFAULT_GLPI_VERSION."
if ask_yes_no "Souhaitez-vous installer une autre version de GLPI ?"; then
    while true; do
        read -r -p "Numéro de version GLPI souhaité (format X.Y.Z) : " GLPI_VERSION
        [[ "$GLPI_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && break
        echo "❌ Format invalide, exemple attendu : 11.0.13"
    done
fi
GLPI_MAJOR="${GLPI_VERSION%%.*}"

# Version minimale de PHP selon la version de GLPI
if [ "$GLPI_MAJOR" -ge 11 ]; then
    PHP_MIN="8.2"
else
    PHP_MIN="7.4"
fi
echo "➡️  GLPI $GLPI_VERSION (PHP $PHP_MIN minimum requis)"

# === Infos utilisateur ===
while true; do
    read -r -p "Nom de la base de données GLPI [glpi] : " DB_NAME
    DB_NAME="${DB_NAME:-glpi}"
    [[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]] && break
    echo "❌ Nom invalide (lettres, chiffres et _ uniquement)."
done
while true; do
    read -r -p "Nom de l'utilisateur MariaDB pour GLPI [glpi] : " DB_USER
    DB_USER="${DB_USER:-glpi}"
    [[ "$DB_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]] && break
    echo "❌ Nom invalide (lettres, chiffres et _ uniquement, 32 caractères max)."
done
while true; do
    read -r -s -p "Mot de passe de l'utilisateur MariaDB : " DB_PASS
    echo
    if [ -z "$DB_PASS" ]; then
        echo "❌ Le mot de passe ne peut pas être vide."
        continue
    fi
    read -r -s -p "Confirmez le mot de passe : " DB_PASS2
    echo
    [ "$DB_PASS" = "$DB_PASS2" ] && break
    echo "❌ Les mots de passe ne correspondent pas."
done
unset DB_PASS2

read -r -p "Nom de domaine (ServerName) d'Apache [my.glpi.local] : " SERVER_NAME
SERVER_NAME="${SERVER_NAME:-my.glpi.local}"

AUTO_DB_INSTALL=false
if ask_yes_no "Initialiser automatiquement la base GLPI (sans passer par l'assistant web) ?"; then
    AUTO_DB_INSTALL=true
fi

if [ -d "$GLPI_DIR" ] && [ -n "$(ls -A "$GLPI_DIR" 2>/dev/null)" ]; then
    echo "⚠️  Le dossier $GLPI_DIR existe déjà et n'est pas vide."
    if ! ask_yes_no "Voulez-vous le remplacer (son contenu sera sauvegardé) ?"; then
        echo "Installation annulée."
        exit 1
    fi
fi

# === Mise à jour du système ===
step "Mise à jour du système..."
apt-get update
apt-get upgrade -y
apt-get install -y ca-certificates curl wget gnupg2 lsb-release apt-transport-https unzip cron

# === Choix de la version de PHP ===
step "Choix de la version de PHP..."
NATIVE_PHP="$(apt-cache depends php 2>/dev/null | grep -oE 'php[0-9]+\.[0-9]+' | head -n1 | sed 's/^php//' || true)"
if [ -n "$NATIVE_PHP" ] && version_ge "$NATIVE_PHP" "$PHP_MIN"; then
    PHP_VERSION="$NATIVE_PHP"
    echo "✅ PHP $PHP_VERSION est disponible dans les dépôts officiels de la distribution."
else
    PHP_VERSION="8.3"
    echo "ℹ️  La version PHP des dépôts officiels (${NATIVE_PHP:-aucune}) est insuffisante, PHP $PHP_VERSION sera installé depuis un dépôt tiers."
fi

if ask_yes_no "Version de PHP proposée : $PHP_VERSION. Souhaitez-vous en installer une autre ?"; then
    while true; do
        read -r -p "Numéro de version PHP souhaité (format X.Y) : " PHP_VERSION
        if [[ ! "$PHP_VERSION" =~ ^[0-9]+\.[0-9]+$ ]]; then
            echo "❌ Format invalide, exemple attendu : 8.3"
        elif ! version_ge "$PHP_VERSION" "$PHP_MIN"; then
            echo "❌ GLPI $GLPI_VERSION nécessite au moins PHP $PHP_MIN."
        else
            break
        fi
    done
fi

# === Ajout du dépôt PHP tiers si nécessaire ===
step "Vérification du dépôt PHP..."
if php_available "$PHP_VERSION"; then
    echo "✅ PHP $PHP_VERSION disponible, aucun dépôt tiers nécessaire."
else
    echo "➡️  Ajout du dépôt PHP tiers..."
    if [[ "$DISTRO" == "ubuntu" ]]; then
        apt-get install -y software-properties-common
        LC_ALL=C.UTF-8 add-apt-repository -y ppa:ondrej/php
    else
        curl -fsSL -o /tmp/debsuryorg-archive-keyring.deb https://packages.sury.org/debsuryorg-archive-keyring.deb
        dpkg -i /tmp/debsuryorg-archive-keyring.deb
        rm -f /tmp/debsuryorg-archive-keyring.deb
        echo "deb [signed-by=/usr/share/keyrings/debsuryorg-archive-keyring.gpg] https://packages.sury.org/php/ ${CODENAME:-$(lsb_release -sc)} main" \
            > /etc/apt/sources.list.d/php.list
    fi
    apt-get update
    if ! php_available "$PHP_VERSION"; then
        echo "❌ PHP $PHP_VERSION n'est pas disponible pour $DISTRO $DISTRO_VERSION, même avec le dépôt tiers."
        exit 1
    fi
fi

# === Installation des paquets ===
step "Installation d'Apache, MariaDB, PHP $PHP_VERSION et des extensions..."
P="php$PHP_VERSION"
apt-get install -y apache2 mariadb-server \
    "$P" "$P-common" "$P-cli" "$P-gd" "$P-intl" "$P-mbstring" "$P-bcmath" \
    "$P-mysql" "$P-xml" "$P-zip" "$P-curl" "$P-bz2" "$P-ldap" "$P-opcache" \
    "$P-apcu" "libapache2-mod-$P"

# Définir la version PHP CLI par défaut
if [ -x "/usr/bin/php$PHP_VERSION" ]; then
    update-alternatives --set php "/usr/bin/php$PHP_VERSION" || true
fi

# === Configuration de MariaDB ===
step "Configuration de MariaDB..."
systemctl enable --now mariadb
if ! command -v mysql > /dev/null 2>&1; then
    echo "❌ MariaDB n'est pas installé ou accessible, l'installation a échoué."
    exit 1
fi

DB_PASS_SQL="$(sql_escape "$DB_PASS")"

# Sécurisation minimale (équivalent de mysql_secure_installation)
mysql <<SQL
DROP USER IF EXISTS ''@'localhost';
DROP USER IF EXISTS ''@'$(hostname)';
DROP DATABASE IF EXISTS test;
CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${DB_USER}'@'localhost' IDENTIFIED BY '${DB_PASS_SQL}';
ALTER USER '${DB_USER}'@'localhost' IDENTIFIED BY '${DB_PASS_SQL}';
GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'localhost';
FLUSH PRIVILEGES;
SQL

# Fuseaux horaires (recommandé par GLPI)
echo "➡️  Import des fuseaux horaires dans MariaDB..."
mysql_tzinfo_to_sql /usr/share/zoneinfo 2>/dev/null | mysql mysql || echo "⚠️  Import des fuseaux horaires incomplet (non bloquant)."
mysql -e "GRANT SELECT ON \`mysql\`.\`time_zone_name\` TO '${DB_USER}'@'localhost'; FLUSH PRIVILEGES;"
echo "✅ Base de données '${DB_NAME}' et utilisateur '${DB_USER}' prêts."

# === Téléchargement de GLPI ===
step "Téléchargement de GLPI $GLPI_VERSION..."
GLPI_URL="https://github.com/glpi-project/glpi/releases/download/${GLPI_VERSION}/glpi-${GLPI_VERSION}.tgz"
TMP_DIR="$(mktemp -d)"
if ! wget -q --show-progress -O "$TMP_DIR/glpi.tgz" "$GLPI_URL"; then
    echo "❌ Impossible de télécharger GLPI $GLPI_VERSION ($GLPI_URL)."
    echo "   Vérifiez le numéro de version : https://github.com/glpi-project/glpi/releases"
    rm -rf "$TMP_DIR"
    exit 1
fi
echo "✅ Fichier téléchargé avec succès."

if [ -d "$GLPI_DIR" ] && [ -n "$(ls -A "$GLPI_DIR" 2>/dev/null)" ]; then
    BACKUP="${GLPI_DIR}.bak.$(date +%Y%m%d%H%M%S)"
    mv "$GLPI_DIR" "$BACKUP"
    echo "ℹ️  Ancienne installation sauvegardée dans $BACKUP"
fi
mkdir -p "$GLPI_DIR"
tar -xzf "$TMP_DIR/glpi.tgz" -C "$GLPI_DIR" --strip-components=1
rm -rf "$TMP_DIR"

# === Déplacement des dossiers config / files hors de la racine web ===
step "Sécurisation des dossiers (config, données, logs)..."
mkdir -p "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR"

# Le contenu (et non le dossier lui-même) est déplacé, sinon on obtient /etc/glpi/config
cp -a "$GLPI_DIR/config/." "$GLPI_CONFIG_DIR/"
cp -a "$GLPI_DIR/files/." "$GLPI_VAR_DIR/"
rm -rf "$GLPI_DIR/config" "$GLPI_DIR/files"

# Fichier downstream.php (méthode officielle GLPI)
cat > "$GLPI_DIR/inc/downstream.php" <<EOF
<?php
define('GLPI_CONFIG_DIR', '${GLPI_CONFIG_DIR}/');
if (file_exists(GLPI_CONFIG_DIR . '/local_define.php')) {
    require_once GLPI_CONFIG_DIR . '/local_define.php';
}
EOF

cat > "$GLPI_CONFIG_DIR/local_define.php" <<EOF
<?php
define('GLPI_VAR_DIR', '${GLPI_VAR_DIR}');
define('GLPI_LOG_DIR', '${GLPI_LOG_DIR}');
EOF

# Droits : le code appartient à root, seuls les dossiers nécessaires sont accessibles en écriture
chown -R root:root "$GLPI_DIR"
find "$GLPI_DIR" -type d -exec chmod 755 {} +
find "$GLPI_DIR" -type f -exec chmod 644 {} +
if [ -d "$GLPI_DIR/marketplace" ]; then
    chown -R www-data:www-data "$GLPI_DIR/marketplace"
fi
chown -R www-data:www-data "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR"
find "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR" -type d -exec chmod 750 {} +

# === Configuration de PHP ===
step "Configuration de PHP..."
TIMEZONE="$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo UTC)"
for SAPI in apache2 cli; do
    PHP_INI_FILE="/etc/php/$PHP_VERSION/$SAPI/php.ini"
    if [ ! -f "$PHP_INI_FILE" ]; then
        echo "❌ Le fichier $PHP_INI_FILE est introuvable."
        exit 1
    fi
    set_php_ini "date.timezone" "$TIMEZONE" "$PHP_INI_FILE"
    set_php_ini "memory_limit" "256M" "$PHP_INI_FILE"
done
PHP_INI_FILE="/etc/php/$PHP_VERSION/apache2/php.ini"
set_php_ini "session.cookie_httponly" "On" "$PHP_INI_FILE"
set_php_ini "session.cookie_samesite" "Lax" "$PHP_INI_FILE"
set_php_ini "upload_max_filesize" "20M" "$PHP_INI_FILE"
set_php_ini "post_max_size" "20M" "$PHP_INI_FILE"
set_php_ini "max_execution_time" "600" "$PHP_INI_FILE"
echo "✅ php.ini configuré (fuseau horaire : $TIMEZONE)."

# === Configuration d'Apache ===
step "Configuration d'Apache..."
cat > /etc/apache2/sites-available/glpi.conf <<EOF
<VirtualHost *:80>
    ServerName ${SERVER_NAME}
    DocumentRoot ${GLPI_DIR}/public

    <Directory ${GLPI_DIR}/public>
        Require all granted
        AllowOverride All

        RewriteEngine On

        # Transmettre les en-têtes d'autorisation à PHP
        RewriteCond %{HTTP:Authorization} ^(.+)\$
        RewriteRule .* - [E=HTTP_AUTHORIZATION:%{HTTP:Authorization}]

        # Rediriger toutes les requêtes vers le routeur GLPI, sauf fichiers existants
        RewriteCond %{REQUEST_FILENAME} !-f
        RewriteRule ^(.*)\$ index.php [QSA,L]
    </Directory>

    ErrorLog \${APACHE_LOG_DIR}/glpi_error.log
    CustomLog \${APACHE_LOG_DIR}/glpi_access.log combined
</VirtualHost>
EOF

# Désactiver les autres versions de PHP éventuellement actives dans Apache
for MOD in /etc/apache2/mods-enabled/php*.load; do
    [ -e "$MOD" ] || continue
    MOD_NAME="$(basename "$MOD" .load)"
    if [ "$MOD_NAME" != "php$PHP_VERSION" ]; then
        a2dismod "$MOD_NAME"
    fi
done
a2enmod "php$PHP_VERSION" rewrite
a2ensite glpi
a2dissite 000-default || true
apache2ctl configtest
systemctl enable apache2
systemctl restart apache2

# === Tâche planifiée GLPI ===
step "Configuration de la tâche cron de GLPI..."
cat > /etc/cron.d/glpi <<EOF
# Exécution des actions automatiques de GLPI
* * * * * www-data /usr/bin/php${PHP_VERSION} ${GLPI_DIR}/front/cron.php > /dev/null 2>&1
EOF
chmod 644 /etc/cron.d/glpi
echo "✅ Cron GLPI configuré (/etc/cron.d/glpi)."

# === Initialisation de la base (optionnelle) ===
if [ "$AUTO_DB_INSTALL" = true ]; then
    echo
    echo "➡️  Initialisation de la base de données GLPI..."
    if runuser -u www-data -- "/usr/bin/php$PHP_VERSION" "$GLPI_DIR/bin/console" db:install \
        --db-host=localhost --db-name="$DB_NAME" --db-user="$DB_USER" --db-password="$DB_PASS" \
        --default-language=fr_FR --no-interaction; then
        if [ -f "$GLPI_DIR/install/install.php" ]; then
            mv "$GLPI_DIR/install/install.php" "$GLPI_DIR/install/install.php.bak"
        fi
        echo "✅ Base initialisée et install.php désactivé."
    else
        AUTO_DB_INSTALL=false
        echo "⚠️  L'initialisation automatique a échoué, terminez l'installation via l'assistant web."
    fi
fi
unset DB_PASS DB_PASS_SQL

# === Fin de l'installation ===
IP="$(hostname -I | awk '{print $1}')"
echo
echo "✅ Installation terminée avec succès !"
echo "➡️  Accédez à GLPI via : http://$IP/"
echo "ℹ️  Utilisez http://$SERVER_NAME/ si vous l'ajoutez à votre DNS ou à votre fichier hosts."
if [ "$AUTO_DB_INSTALL" = true ]; then
    echo "🔐 Comptes par défaut : glpi/glpi, tech/tech, normal/normal, post-only/postonly"
    echo "   ⚠️  Changez ces mots de passe (ou désactivez ces comptes) dès la première connexion !"
else
    echo "ℹ️  Terminez l'installation via l'assistant web, puis lancez :"
    echo "    sudo bash ./auto_remove_install_php_fr.sh"
fi
echo "📄 Journal d'installation : $LOG_FILE"
