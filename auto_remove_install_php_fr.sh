#!/bin/bash
#
# Désactive install.php une fois l'assistant d'installation web de GLPI terminé.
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

GLPI_DIR="/var/www/glpi"
GLPI_CONFIG_DIR="/etc/glpi"
INSTALL_FILE="$GLPI_DIR/install/install.php"

# Ne pas désactiver install.php tant que GLPI n'est pas configuré
if [ ! -f "$GLPI_CONFIG_DIR/config_db.php" ]; then
    echo "⚠️  GLPI ne semble pas encore configuré ($GLPI_CONFIG_DIR/config_db.php introuvable)."
    echo "   Terminez d'abord l'assistant d'installation web, puis relancez ce script."
    exit 1
fi

# === Sécurisation finale : renommage du fichier install.php ===
if [ -f "$INSTALL_FILE" ]; then
    mv "$INSTALL_FILE" "$INSTALL_FILE.bak"
    chmod 000 "$INSTALL_FILE.bak"
    echo "✅ Fichier install.php renommé en install.php.bak pour plus de sécurité."
elif [ -f "$INSTALL_FILE.bak" ]; then
    echo "ℹ️  install.php est déjà désactivé."
else
    echo "⚠️  $INSTALL_FILE introuvable : GLPI est-il installé dans $GLPI_DIR ?"
    exit 1
fi

echo "🔐 Pensez à changer les mots de passe des comptes par défaut (glpi, tech, normal, post-only)."
