#!/bin/bash
#
# ScriptGLPI - Automated GLPI installation on Debian / Ubuntu
# Apache + MariaDB + PHP
#

# Check that the script is run with bash (must be done first)
if [ -z "$BASH_VERSION" ]; then
    echo "❌ This script must be run with bash, not with sh."
    exit 1
fi

# Check that the script is run with root privileges
if [ "$EUID" -ne 0 ]; then
    echo "❌ You must run this script with sudo."
    exit 1
fi

set -Eeuo pipefail

# === Default settings ===
DEFAULT_GLPI_VERSION="11.0.13"
GLPI_DIR="/var/www/glpi"
GLPI_CONFIG_DIR="/etc/glpi"
GLPI_VAR_DIR="/var/lib/glpi"
GLPI_LOG_DIR="/var/log/glpi"
LOG_FILE="/var/log/glpi_install.log"
TOTAL_STEPS=11
STEP=0

export DEBIAN_FRONTEND=noninteractive

# All output is also written to the log file
touch "$LOG_FILE" && chmod 600 "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1
echo "===== GLPI installation - $(date) ====="

trap 'echo "❌ Error on line $LINENO (command: $BASH_COMMAND). See $LOG_FILE"' ERR

# === Helper functions ===
step() {
    STEP=$((STEP + 1))
    echo
    echo "[$STEP/$TOTAL_STEPS] $*"
}

# version_ge A B: true if A >= B
version_ge() {
    [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$2" ]
}

# ask_yes_no "question": true if the user answers y/yes
ask_yes_no() {
    local answer
    read -r -p "$1 (y/N): " answer
    [[ "${answer,,}" =~ ^(o|oui|y|yes)$ ]]
}

# set_php_ini key value file: sets (or appends) a php.ini directive
set_php_ini() {
    local key="$1" value="$2" file="$3"
    if grep -Eq "^[[:space:]]*;?[[:space:]]*${key}[[:space:]]*=" "$file"; then
        sed -i -E "s|^[[:space:]]*;?[[:space:]]*${key}[[:space:]]*=.*|${key} = ${value}|" "$file"
    else
        echo "${key} = ${value}" >> "$file"
    fi
}

# Escapes a string for use inside single quotes in an SQL query
sql_escape() {
    local s="${1//\\/\\\\}"
    printf '%s' "${s//\'/\\\'}"
}

# Is the phpX.Y package available in the configured repositories?
php_available() {
    apt-cache show "php$1" > /dev/null 2>&1
}

# === Distribution detection ===
step "Detecting Linux distribution..."
if [ ! -f /etc/os-release ]; then
    echo "❌ Unable to detect the distribution (file /etc/os-release not found)."
    exit 1
fi
# shellcheck disable=SC1091
source /etc/os-release
DISTRO="${ID:-unknown}"
DISTRO_VERSION="${VERSION_ID:-}"
CODENAME="${VERSION_CODENAME:-}"

case "$DISTRO" in
    ubuntu|debian)
        ;;
    *)
        if [[ "${ID_LIKE:-}" == *ubuntu* ]]; then
            DISTRO="ubuntu"
            CODENAME="${UBUNTU_CODENAME:-$CODENAME}"
            echo "⚠️  Ubuntu-based distribution detected ($ID), not tested."
        elif [[ "${ID_LIKE:-}" == *debian* ]]; then
            DISTRO="debian"
            echo "⚠️  Debian-based distribution detected ($ID), not tested."
        else
            echo "❌ Distribution $DISTRO is not supported by this script."
            exit 1
        fi
        ;;
esac
echo "✅ Distribution detected: $DISTRO $DISTRO_VERSION ($CODENAME)"

# === GLPI version choice ===
GLPI_VERSION="$DEFAULT_GLPI_VERSION"
echo "By default this script installs GLPI $DEFAULT_GLPI_VERSION."
if ask_yes_no "Would you like to install another version of GLPI?"; then
    while true; do
        read -r -p "Desired GLPI version (format X.Y.Z): " GLPI_VERSION
        [[ "$GLPI_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && break
        echo "❌ Invalid format, expected e.g.: 11.0.13"
    done
fi
GLPI_MAJOR="${GLPI_VERSION%%.*}"

# Minimum PHP version depending on GLPI version
if [ "$GLPI_MAJOR" -ge 11 ]; then
    PHP_MIN="8.2"
else
    PHP_MIN="7.4"
fi
echo "➡️  GLPI $GLPI_VERSION (PHP $PHP_MIN minimum required)"

# === User input ===
while true; do
    read -r -p "GLPI database name [glpi]: " DB_NAME
    DB_NAME="${DB_NAME:-glpi}"
    [[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]] && break
    echo "❌ Invalid name (letters, digits and _ only)."
done
while true; do
    read -r -p "MariaDB user name for GLPI [glpi]: " DB_USER
    DB_USER="${DB_USER:-glpi}"
    [[ "$DB_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]] && break
    echo "❌ Invalid name (letters, digits and _ only, 32 characters max)."
done
while true; do
    read -r -s -p "MariaDB user password: " DB_PASS
    echo
    if [ -z "$DB_PASS" ]; then
        echo "❌ The password cannot be empty."
        continue
    fi
    read -r -s -p "Confirm the password: " DB_PASS2
    echo
    [ "$DB_PASS" = "$DB_PASS2" ] && break
    echo "❌ Passwords do not match."
done
unset DB_PASS2

read -r -p "Apache domain name (ServerName) [my.glpi.local]: " SERVER_NAME
SERVER_NAME="${SERVER_NAME:-my.glpi.local}"

AUTO_DB_INSTALL=false
if ask_yes_no "Automatically initialize the GLPI database (skip the web wizard)?"; then
    AUTO_DB_INSTALL=true
fi

if [ -d "$GLPI_DIR" ] && [ -n "$(ls -A "$GLPI_DIR" 2>/dev/null)" ]; then
    echo "⚠️  The directory $GLPI_DIR already exists and is not empty."
    if ! ask_yes_no "Do you want to replace it (its content will be backed up)?"; then
        echo "Installation cancelled."
        exit 1
    fi
fi

# === System update ===
step "Updating the system..."
apt-get update
apt-get upgrade -y
apt-get install -y ca-certificates curl wget gnupg2 lsb-release apt-transport-https unzip cron

# === PHP version choice ===
step "Choosing the PHP version..."
NATIVE_PHP="$(apt-cache depends php 2>/dev/null | grep -oE 'php[0-9]+\.[0-9]+' | head -n1 | sed 's/^php//' || true)"
if [ -n "$NATIVE_PHP" ] && version_ge "$NATIVE_PHP" "$PHP_MIN"; then
    PHP_VERSION="$NATIVE_PHP"
    echo "✅ PHP $PHP_VERSION is available in the distribution's official repositories."
else
    PHP_VERSION="8.3"
    echo "ℹ️  The PHP version from the official repositories (${NATIVE_PHP:-none}) is too old, PHP $PHP_VERSION will be installed from a third-party repository."
fi

if ask_yes_no "Suggested PHP version: $PHP_VERSION. Would you like to install another one?"; then
    while true; do
        read -r -p "Desired PHP version (format X.Y): " PHP_VERSION
        if [[ ! "$PHP_VERSION" =~ ^[0-9]+\.[0-9]+$ ]]; then
            echo "❌ Invalid format, expected e.g.: 8.3"
        elif ! version_ge "$PHP_VERSION" "$PHP_MIN"; then
            echo "❌ GLPI $GLPI_VERSION requires at least PHP $PHP_MIN."
        else
            break
        fi
    done
fi

# === Add third-party PHP repository if needed ===
step "Checking the PHP repository..."
if php_available "$PHP_VERSION"; then
    echo "✅ PHP $PHP_VERSION available, no third-party repository needed."
else
    echo "➡️  Adding third-party PHP repository..."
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
        echo "❌ PHP $PHP_VERSION is not available for $DISTRO $DISTRO_VERSION, even with the third-party repository."
        exit 1
    fi
fi

# === Package installation ===
step "Installing Apache, MariaDB, PHP $PHP_VERSION and extensions..."
P="php$PHP_VERSION"
apt-get install -y apache2 mariadb-server \
    "$P" "$P-common" "$P-cli" "$P-gd" "$P-intl" "$P-mbstring" "$P-bcmath" \
    "$P-mysql" "$P-xml" "$P-zip" "$P-curl" "$P-bz2" "$P-ldap" "$P-opcache" \
    "$P-apcu" "libapache2-mod-$P"

# Set the default PHP CLI version
if [ -x "/usr/bin/php$PHP_VERSION" ]; then
    update-alternatives --set php "/usr/bin/php$PHP_VERSION" || true
fi

# === MariaDB configuration ===
step "Configuring MariaDB..."
systemctl enable --now mariadb
if ! command -v mysql > /dev/null 2>&1; then
    echo "❌ MariaDB is not installed or reachable, installation failed."
    exit 1
fi

DB_PASS_SQL="$(sql_escape "$DB_PASS")"

# Minimal hardening (equivalent to mysql_secure_installation)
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

# Time zones (recommended by GLPI)
echo "➡️  Importing time zones into MariaDB..."
mysql_tzinfo_to_sql /usr/share/zoneinfo 2>/dev/null | mysql mysql || echo "⚠️  Time zone import incomplete (non-blocking)."
mysql -e "GRANT SELECT ON \`mysql\`.\`time_zone_name\` TO '${DB_USER}'@'localhost'; FLUSH PRIVILEGES;"
echo "✅ Database '${DB_NAME}' and user '${DB_USER}' ready."

# === GLPI download ===
step "Downloading GLPI $GLPI_VERSION..."
GLPI_URL="https://github.com/glpi-project/glpi/releases/download/${GLPI_VERSION}/glpi-${GLPI_VERSION}.tgz"
TMP_DIR="$(mktemp -d)"
if ! wget -q --show-progress -O "$TMP_DIR/glpi.tgz" "$GLPI_URL"; then
    echo "❌ Unable to download GLPI $GLPI_VERSION ($GLPI_URL)."
    echo "   Check the version number: https://github.com/glpi-project/glpi/releases"
    rm -rf "$TMP_DIR"
    exit 1
fi
echo "✅ File downloaded successfully."

if [ -d "$GLPI_DIR" ] && [ -n "$(ls -A "$GLPI_DIR" 2>/dev/null)" ]; then
    BACKUP="${GLPI_DIR}.bak.$(date +%Y%m%d%H%M%S)"
    mv "$GLPI_DIR" "$BACKUP"
    echo "ℹ️  Previous installation backed up to $BACKUP"
fi
mkdir -p "$GLPI_DIR"
tar -xzf "$TMP_DIR/glpi.tgz" -C "$GLPI_DIR" --strip-components=1
rm -rf "$TMP_DIR"

# === Move config / files directories out of the web root ===
step "Securing directories (config, data, logs)..."
mkdir -p "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR"

# Move the content (not the directory itself), otherwise we would get /etc/glpi/config
cp -a "$GLPI_DIR/config/." "$GLPI_CONFIG_DIR/"
cp -a "$GLPI_DIR/files/." "$GLPI_VAR_DIR/"
rm -rf "$GLPI_DIR/config" "$GLPI_DIR/files"

# downstream.php file (official GLPI method)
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

# Permissions: code is owned by root, only required directories are writable
chown -R root:root "$GLPI_DIR"
find "$GLPI_DIR" -type d -exec chmod 755 {} +
find "$GLPI_DIR" -type f -exec chmod 644 {} +
if [ -d "$GLPI_DIR/marketplace" ]; then
    chown -R www-data:www-data "$GLPI_DIR/marketplace"
fi
chown -R www-data:www-data "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR"
find "$GLPI_CONFIG_DIR" "$GLPI_VAR_DIR" "$GLPI_LOG_DIR" -type d -exec chmod 750 {} +

# === PHP configuration ===
step "Configuring PHP..."
TIMEZONE="$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo UTC)"
for SAPI in apache2 cli; do
    PHP_INI_FILE="/etc/php/$PHP_VERSION/$SAPI/php.ini"
    if [ ! -f "$PHP_INI_FILE" ]; then
        echo "❌ File $PHP_INI_FILE not found."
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
echo "✅ php.ini configured (time zone: $TIMEZONE)."

# === Apache configuration ===
step "Configuring Apache..."
cat > /etc/apache2/sites-available/glpi.conf <<EOF
<VirtualHost *:80>
    ServerName ${SERVER_NAME}
    DocumentRoot ${GLPI_DIR}/public

    <Directory ${GLPI_DIR}/public>
        Require all granted
        AllowOverride All

        RewriteEngine On

        # Ensure authorization headers are passed to PHP
        RewriteCond %{HTTP:Authorization} ^(.+)\$
        RewriteRule .* - [E=HTTP_AUTHORIZATION:%{HTTP:Authorization}]

        # Redirect all requests to the GLPI router, unless the file exists
        RewriteCond %{REQUEST_FILENAME} !-f
        RewriteRule ^(.*)\$ index.php [QSA,L]
    </Directory>

    ErrorLog \${APACHE_LOG_DIR}/glpi_error.log
    CustomLog \${APACHE_LOG_DIR}/glpi_access.log combined
</VirtualHost>
EOF

# Disable any other PHP version enabled in Apache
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

# === GLPI scheduled task ===
step "Configuring the GLPI cron job..."
cat > /etc/cron.d/glpi <<EOF
# Run GLPI automatic actions
* * * * * www-data /usr/bin/php${PHP_VERSION} ${GLPI_DIR}/front/cron.php > /dev/null 2>&1
EOF
chmod 644 /etc/cron.d/glpi
echo "✅ GLPI cron configured (/etc/cron.d/glpi)."

# === Database initialization (optional) ===
if [ "$AUTO_DB_INSTALL" = true ]; then
    echo
    echo "➡️  Initializing the GLPI database..."
    if runuser -u www-data -- "/usr/bin/php$PHP_VERSION" "$GLPI_DIR/bin/console" db:install \
        --db-host=localhost --db-name="$DB_NAME" --db-user="$DB_USER" --db-password="$DB_PASS" \
        --default-language=en_GB --no-interaction; then
        if [ -f "$GLPI_DIR/install/install.php" ]; then
            mv "$GLPI_DIR/install/install.php" "$GLPI_DIR/install/install.php.bak"
        fi
        echo "✅ Database initialized and install.php disabled."
    else
        AUTO_DB_INSTALL=false
        echo "⚠️  Automatic initialization failed, finish the installation with the web wizard."
    fi
fi
unset DB_PASS DB_PASS_SQL

# === End of installation ===
IP="$(hostname -I | awk '{print $1}')"
echo
echo "✅ Installation completed successfully!"
echo "➡️  Access GLPI at: http://$IP/"
echo "ℹ️  Use http://$SERVER_NAME/ if you add it to your DNS or hosts file."
if [ "$AUTO_DB_INSTALL" = true ]; then
    echo "🔐 Default accounts: glpi/glpi, tech/tech, normal/normal, post-only/postonly"
    echo "   ⚠️  Change these passwords (or disable these accounts) at first login!"
else
    echo "ℹ️  Finish the installation with the web wizard, then run:"
    echo "    sudo bash ./auto_remove_install_php_en.sh"
fi
echo "📄 Installation log: $LOG_FILE"
