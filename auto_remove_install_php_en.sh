#!/bin/bash
#
# Disables install.php once the GLPI web installation wizard is completed.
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

GLPI_DIR="/var/www/glpi"
GLPI_CONFIG_DIR="/etc/glpi"
INSTALL_FILE="$GLPI_DIR/install/install.php"

# Do not disable install.php until GLPI is configured
if [ ! -f "$GLPI_CONFIG_DIR/config_db.php" ]; then
    echo "⚠️  GLPI does not seem to be configured yet ($GLPI_CONFIG_DIR/config_db.php not found)."
    echo "   Finish the web installation wizard first, then run this script again."
    exit 1
fi

# === Final security step: renaming the install.php file ===
if [ -f "$INSTALL_FILE" ]; then
    mv "$INSTALL_FILE" "$INSTALL_FILE.bak"
    chmod 000 "$INSTALL_FILE.bak"
    echo "✅ install.php has been renamed to install.php.bak for security purposes."
elif [ -f "$INSTALL_FILE.bak" ]; then
    echo "ℹ️  install.php is already disabled."
else
    echo "⚠️  $INSTALL_FILE not found: is GLPI installed in $GLPI_DIR?"
    exit 1
fi

echo "🔐 Remember to change the passwords of the default accounts (glpi, tech, normal, post-only)."
