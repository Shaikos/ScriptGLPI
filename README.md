# ScriptGLPI

<p align="center">
  <img src="https://img.shields.io/badge/Built%20with-Bash-1f425f?style=for-the-badge">
  <img src="https://img.shields.io/badge/License-MIT-green?style=for-the-badge">
  <img src="https://img.shields.io/badge/GLPI-11.0.13-blue?style=for-the-badge">
  <img src="https://img.shields.io/badge/OS-Debian%2FUbuntu-yellow?style=for-the-badge">
  <img alt="GLPI IMG" src="https://glpi-project.org/wp-content/uploads/2022/01/assets-2.png">
</p>

---
## About this script
This script automates the full installation of **GLPI** (default 11.0.13, any version can be chosen) on a Debian/Ubuntu server.  
It installs and configures **Apache**, **MariaDB**, **PHP**, and sets up GLPI ready to use.

### ✨ Features
- Uses the PHP version shipped by your distribution when it is recent enough, and only adds the [Ondřej Surý](https://deb.sury.org/) repository when needed
- Checks that the chosen PHP version meets GLPI requirements (PHP ≥ 8.2 for GLPI 11+)
- Moves `config`, `files` and logs out of the web root (`/etc/glpi`, `/var/lib/glpi`, `/var/log/glpi`) following the official GLPI recommendations
- Creates the database and user (safe to re-run), imports MariaDB time zones
- Hardens PHP session cookies (`HttpOnly`, `SameSite`) and tunes `php.ini`
- Configures the Apache virtual host and the GLPI cron job (`/etc/cron.d/glpi`)
- Optional: initializes the GLPI database automatically (no web wizard needed)
- Logs everything to `/var/log/glpi_install.log`

Please note: GLPI is installed without SSL by default. If you plan to make it accessible externally or require SSL encryption, it is recommended to set up a reverse proxy.

## 🧩 Default Accounts

More info in the 📄 [Docs](https://glpi-install.readthedocs.io/en/latest/install/wizard.html#end-of-installation)

| Login / Password     | Role               |
|----------------------|--------------------|
| glpi / glpi           | Admin account      |
| tech / tech           | Technical account  |
| normal / normal       | Normal account     |
| post-only / postonly  | Post-only account  |

---

## 📋 Requirements

- A fresh **Debian/Ubuntu** server
- Root privileges (`sudo`)
- Internet access
- You need Git ```sudo apt install git```
---

## 🚀 How to Use

1. **Clone the repository:**

```bash
git clone https://github.com/Shaikos/ScriptGLPI.git
cd ScriptGLPI
```

2. **Run the script as root:**

```bash
sudo bash ./install_glpi_en.sh
```
*(or `install_glpi_fr.sh` if you want the French version)*

3. **Follow the prompts:**
   - Choose the **GLPI version** (or keep the default).
   - Enter the name for your **GLPI database**.
   - Enter the **MariaDB user** and **password** that will have access to the GLPI database.
   - Enter the Apache **ServerName** (default `my.glpi.local`).
   - Choose whether the database should be initialized automatically, and confirm/change the PHP version.

4. **Access GLPI:**
   - After installation, the script will display your server's IP address.
   - Visit `http://your-server-ip/` or `http://my.glpi.local/` if you configure your `/etc/hosts` file.


5. **Secure your installation:**
   - After completing the GLPI web installation wizard, **run the script** to rename the `install.php` file (not needed if you chose automatic database initialization):

```bash
sudo bash ./auto_remove_install_php_en.sh
```

*(or `auto_remove_install_php_fr.sh` if you want the French version)*

---

## 📋 Operating System Compatibility

| **OS**      | **Version** | **Compatibility**   |
|-------------|-------------|---------------------|
| **Debian**  | 11          | ✅ Compatible (PHP from sury.org) |
| **Debian**  | 12          | ✅ Compatible       |
| **Debian**  | 13          | ⚠️ Not tested       |
| **Ubuntu**  | 22.04       | ⚠️ Not tested (PHP from ondrej PPA) |
| **Ubuntu**  | 24.04       | ✅ Compatible       |
| **Ubuntu**  | 25.04 / 25.10 | ⚠️ Not tested (native PHP) |

---

## ❗ Important Notes

- This script **does not** install SSL certificates. You should manually set up HTTPS if needed.
- Ensure your server's firewall allows HTTP/HTTPS traffic (ports 80/443).
- Change the passwords of the default accounts right after the first login.
- If you run into any trouble, please refer to the log file for more information. (`sudo less /var/log/glpi_install.log`)

---

## 📜 License

This project is open-source under the **MIT license**.  
Feel free to modify, improve, and share it!

---
