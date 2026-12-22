#!/bin/bash

set -euo pipefail

LOG_FILE="/var/log/phpjs-dev-environment-setup.log"
# --fail makes curl exit with an error on an HTTP error status. Without it curl
# exits with 0 and passes the server's error page on as if it were the file.
# The two time limits end a download from a server that does not answer or
# that stops sending, because curl has no time limit of its own and the setup
# would wait for such a server without end.
CURL_OPTS=(--fail --silent --show-error --location --connect-timeout 15 --max-time 300)
REQUIRED_DISK_GB=5

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a "$LOG_FILE"
}

# append_line <file> <line> adds the line at the end of the file. When the last
# line of the file does not end with a newline, a newline is added first, because
# the new text would otherwise become part of that line. The command
# substitution removes a newline, so its result is empty when the file ends
# with one.
append_line() {
    if [[ -s "$1" && -n "$(tail -c 1 "$1")" ]]; then
        echo >> "$1"
    fi
    echo "$2" >> "$1"
}

exit_gracefully() {
    log "Setup stopped because of the error above."
    exit 1
}

# set -e ends the script at the first failed command without saying which one
# failed, so this trap logs the line number and the command before the exit.
trap 'log "ERROR: Command failed at line ${LINENO}: ${BASH_COMMAND}"' ERR

# sudo sets SUDO_USER to the name of the user who ran it. The empty default
# keeps set -u from ending the script when root runs it directly, because
# SUDO_USER is unset in that case.
SUDO_USER="${SUDO_USER:-}"

# --- Arguments ---
# The script takes no options. It stops at any other argument, because a
# mistyped option would otherwise start a full setup. This check comes before
# the root check so that the usage text can be read without sudo.
usage() {
    cat <<EOF_USAGE
Usage: sudo bash ${BASH_SOURCE[0]}

Installs PHP, Composer, Node.js, npm, Playwright, Git and Visual Studio Code
on this Debian or Ubuntu system. The script takes no options.

  -h, --help, help    Print this text and exit.
EOF_USAGE
}

if (( $# > 0 )); then
    case "$1" in
        -h | --help | help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
fi

# --- 1. Initial Sanity Checks ---
# This check runs before the first log() call and prints with echo because
# log() appends to a file in /var/log, which only root can write.
if [[ "${EUID}" -ne 0 ]]; then
    echo "This script must run as root. Run it with sudo." >&2
    exit 1
fi

# Downloads are saved in this directory before they are checked or installed.
# The EXIT trap removes it on every exit path. It is the script's only EXIT
# trap, because setting a second one would replace it.
DOWNLOAD_DIR="$(mktemp -d)"
trap 'rm -rf "$DOWNLOAD_DIR"' EXIT

log "Starting system setup..."

# The Playwright browsers and the Git configuration are set up for the user who
# invoked sudo, so both steps are skipped when root runs the script directly.
if [[ -z "$SUDO_USER" ]]; then
    log "The script was not started with sudo, so there is no user to set up. The Playwright browsers and the Git configuration will be skipped."
fi

# --- 2. Prerequisite Check ---
# The script calls apt-get and not apt, because apt is made for people at a
# terminal and its output and options may change between releases.
log "Checking for the apt package manager..."
if ! command -v apt-get &> /dev/null; then
    log "This script needs the apt package manager, and this system does not have it."
    exit_gracefully
fi
log "Found apt."

# Playwright has Linux browsers only for amd64 and arm64.
ARCHITECTURE="$(dpkg --print-architecture)"
if [[ "$ARCHITECTURE" != "amd64" && "$ARCHITECTURE" != "arm64" ]]; then
    log "This script needs an amd64 or arm64 system, and this one is ${ARCHITECTURE}."
    exit_gracefully
fi

# --- 3. System Resource Check ---
log "Checking the free disk space..."
# df -k reports the free space on the root file system in 1 KiB blocks, so
# dividing by 1024 twice gives whole gigabytes. Without -k, df uses the block
# size in BLOCK_SIZE or DF_BLOCK_SIZE when the environment sets one.
AVAILABLE_GB=$(df -k --output=avail / | tail -n 1)
AVAILABLE_GB=$((AVAILABLE_GB / 1024 / 1024))

if (( AVAILABLE_GB < REQUIRED_DISK_GB )); then
    log "Not enough disk space: setup needs about ${REQUIRED_DISK_GB} GB, and only ${AVAILABLE_GB} GB is free."
    exit_gracefully
fi
log "Free disk space: ${AVAILABLE_GB} GB."

# --- 4. Package Lists and Node.js Version Check ---
# Playwright needs Node.js 20 or later, and some releases of Debian and Ubuntu
# have an older one. The version is checked after the package lists are current
# and before anything is installed or configured, so that a release that is too
# old stays as it is.
log "Updating the package lists..."
apt-get update
NODEJS_VERSION="$(apt-cache show --no-all-versions nodejs 2>/dev/null | sed -n 's/^Version: //p' || true)"
if ! dpkg --compare-versions "${NODEJS_VERSION:-0}" ge 20; then
    log "This script needs Node.js 20 or later for Playwright, and apt offers ${NODEJS_VERSION:-none} on this system."
    exit_gracefully
fi
log "apt offers Node.js ${NODEJS_VERSION}."

# --- 5. Configure gai.conf for IPv4 Precedence ---
# getaddrinfo() returns the addresses of a host in the order of these precedence
# values. They are glibc's default values except for ::ffff:0:0/96, which stands
# for IPv4 and has 100 instead of 10, so that programs try a host's IPv4
# addresses before its IPv6 addresses. All five lines are needed, because glibc
# drops its whole default table when gai.conf has any precedence line. A range
# that already has a line is left alone: glibc uses the first line for a range,
# so a second one would have no effect.
log "Checking the IPv4 and IPv6 precedence in /etc/gai.conf..."
for entry in "::1/128 50" "::/0 40" "2002::/16 30" "::/96 20" "::ffff:0:0/96 100"; do
    range="${entry% *}"
    if ! grep -qsE "^[[:space:]]*precedence[[:space:]]+${range}([[:space:]]|$)" /etc/gai.conf; then
        append_line /etc/gai.conf "precedence ${entry}"
        log "Added 'precedence ${entry}' to /etc/gai.conf."
    fi
done

# --- 6. Standard System Update ---
# --with-new-pkgs lets the upgrade install a package that a newer version of
# an installed package depends on. Without it apt-get holds that package back
# at its old version.
log "Updating the installed packages..."
apt-get upgrade -y --with-new-pkgs

# --- 7. Install Essential Packages ---
log "Installing ca-certificates, curl, git, gnupg, unzip and zip..."
apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    git \
    gnupg \
    unzip \
    zip

# --- 8. Install Visual Studio Code ---
# Repository files that are already on the system are left as they are, because
# an administrator may have written them. "apt-cache madison" lists the versions
# that the configured repositories offer and prints nothing when there are none.
if command -v code &> /dev/null; then
    log "Visual Studio Code is already installed."
elif [[ -n "$(apt-cache madison code)" ]]; then
    log "Installing Visual Studio Code from the repository that apt already uses..."
    apt-get install -y code
elif VSCODE_SOURCES="$(grep -rl --include='*.list' --include='*.sources' 'packages\.microsoft\.com/repos/code' /etc/apt)"; then
    log "Skipping Visual Studio Code because its repository is set up but apt finds no package there. Check these files: ${VSCODE_SOURCES//$'\n'/, }"
else
    log "Installing Visual Studio Code..."
    # The keyring has both of Microsoft's signing keys, microsoft.asc and
    # microsoft-2025.asc, because apt has to accept the repository whichever of
    # the two it is signed with. The keyring is saved at the path the VS Code
    # package uses for its own key, and the package does not overwrite a file
    # that already exists there.
    #
    # The keyring is built in the download directory first, so that a failed
    # download does not replace a working keyring with an empty or partial one.
    curl "${CURL_OPTS[@]}" -o "$DOWNLOAD_DIR/microsoft.asc" https://packages.microsoft.com/keys/microsoft.asc
    curl "${CURL_OPTS[@]}" -o "$DOWNLOAD_DIR/microsoft-2025.asc" https://packages.microsoft.com/keys/microsoft-2025.asc
    # The keys of an existing keyring are kept, because another repository may
    # use the same file. --show-keys fails when the file is missing or is not a
    # keyring. --homedir keeps gpg from creating ~/.gnupg. --dearmor converts a
    # keyring in text format, because apt does not find binary keys that follow
    # text, and copies a binary keyring unchanged.
    if gpg --homedir "$DOWNLOAD_DIR" --show-keys /usr/share/keyrings/microsoft.gpg &> /dev/null; then
        gpg --dearmor < /usr/share/keyrings/microsoft.gpg > "$DOWNLOAD_DIR/microsoft.gpg"
    fi
    gpg --dearmor < "$DOWNLOAD_DIR/microsoft.asc" >> "$DOWNLOAD_DIR/microsoft.gpg"
    gpg --dearmor < "$DOWNLOAD_DIR/microsoft-2025.asc" >> "$DOWNLOAD_DIR/microsoft.gpg"
    mkdir -p /usr/share/keyrings
    # install gives the keyring mode 0644 whatever the umask is, because apt
    # checks signatures as the unprivileged user _apt and rejects the
    # repository when that user cannot read the keyring.
    install -m 0644 "$DOWNLOAD_DIR/microsoft.gpg" /usr/share/keyrings/microsoft.gpg
    # The source goes in vscode.sources, the file the VS Code package manages,
    # so that apt does not list the repository twice.
    cat > /etc/apt/sources.list.d/vscode.sources <<EOF_SOURCES
Types: deb
URIs: https://packages.microsoft.com/repos/code
Suites: stable
Components: main
Architectures: ${ARCHITECTURE}
Signed-By: /usr/share/keyrings/microsoft.gpg
EOF_SOURCES
    apt-get update
    apt-get install -y code
fi

# --- 9. Install Node.js, npm, and Playwright ---
log "Installing Node.js and npm with apt..."
apt-get install -y --no-install-recommends nodejs npm

log "Installing Playwright globally..."
npm install -g @playwright/test

# npm puts the commands of global packages in the bin directory of its global
# prefix. Playwright is called by that path and not through npx, because npx
# first looks in node_modules in the current directory and in every directory
# above it, and would run a project's own copy of Playwright as root.
PLAYWRIGHT="$(npm prefix --global)/bin/playwright"

# "playwright install-deps" installs system packages, so it runs as root. The
# browsers are downloaded as the user who invoked sudo because Playwright keeps
# them in the home directory of the user who runs the download.
log "Installing the system packages that the Playwright browsers need..."
"$PLAYWRIGHT" install-deps

if [[ -n "$SUDO_USER" ]]; then
    log "Installing Playwright browsers for user '$SUDO_USER'..."
    sudo -u "$SUDO_USER" -H "$PLAYWRIGHT" install
    log "Installed Playwright and its browsers."
else
    log "Skipping the Playwright browsers because the script was not started with sudo."
fi

# --- 10. Install PHP and Extensions ---
log "Installing PHP and its extensions..."
# Each name is a metapackage that depends on the package for the PHP version of
# the Debian or Ubuntu release, so an upgrade to the next release moves every
# extension to its PHP version. php-cli is installed and not php, because php
# also installs the Apache module. Extensions that are not listed, such as
# ctype, pdo and tokenizer, have no package of their own: they are in the
# packages that php-cli and php-xml depend on. The php-tokenizer package is a
# separate PHP library, not the extension.
apt-get install -y --no-install-recommends \
    php-cli php-bcmath php-curl php-gd php-gmp php-intl php-ldap php-mbstring \
    php-mysql php-pgsql php-soap php-sqlite3 php-xml php-zip

# --- 11. Install Composer ---
log "Installing Composer..."
# The installer is saved in the download directory. Saving it in the current
# directory would leave a root-owned file in the directory the script was
# started from whenever the install fails.
COMPOSER_INSTALLER="$DOWNLOAD_DIR/composer-setup.php"
EXPECTED_CHECKSUM="$(curl "${CURL_OPTS[@]}" https://composer.github.io/installer.sig)"
curl "${CURL_OPTS[@]}" -o "$COMPOSER_INSTALLER" https://getcomposer.org/installer
if ! echo "${EXPECTED_CHECKSUM}  ${COMPOSER_INSTALLER}" | sha384sum -c --status -; then
    log "ERROR: The Composer installer does not match its published checksum."
    exit_gracefully
fi
php "$COMPOSER_INSTALLER" --install-dir=/usr/local/bin --filename=composer
log "Installed Composer."

# --- 12. Configure Git for the User (skip if already configured) ---
# git_as_user runs git as the user who invoked sudo. -H makes sudo set HOME to
# that user's home directory, where Git keeps the user's settings. On a system
# whose sudoers file keeps HOME, sudo otherwise passes on the HOME this script
# was started with, which is /root when it is started from a root shell. -C /
# runs git outside any repository, so that a repository in the current directory
# does not add its own settings to the result.
git_as_user() {
    sudo -u "$SUDO_USER" -H git -C / "$@"
}

if [[ -n "$SUDO_USER" ]]; then
    # "git config" without --global also finds values in the system file and in
    # included files. It fails when there is no value, and the variable is then
    # empty.
    configured_name="$(git_as_user config user.name || true)"
    configured_email="$(git_as_user config user.email || true)"

    if [[ -n "$configured_name" && -n "$configured_email" ]]; then
        log "Git already has a name and an email for user '$SUDO_USER'."
    elif [[ ! -t 0 ]]; then
        log "Skipping the Git configuration because there is no terminal to ask in. Set it yourself with 'git config --global user.name' and 'git config --global user.email'."
    else
        git_name="$configured_name"
        git_email="$configured_email"
        # Only a missing value is asked for. read fails when the input ends,
        # which is what Ctrl+D does at an empty prompt. The loops stop then, and
        # the email is not asked for without a name, so that the rest of the
        # setup still runs.
        while [[ -z "$git_name" ]]; do
            read -r -p "Enter your full name for Git: " git_name || break
        done
        while [[ -n "$git_name" && -z "$git_email" ]]; do
            read -r -p "Enter your email for Git: " git_email || break
        done

        if [[ -z "$git_name" || -z "$git_email" ]]; then
            # The cursor is still on the line of the unanswered prompt.
            echo
            log "Skipping the Git configuration because the input ended before every value was typed. Set it yourself with 'git config --global user.name' and 'git config --global user.email'."
        else
            log "Configuring Git for user '$SUDO_USER'..."
            if [[ -z "$configured_name" ]]; then
                git_as_user config --global user.name "$git_name"
            fi
            if [[ -z "$configured_email" ]]; then
                git_as_user config --global user.email "$git_email"
            fi
            # The cache helper is added only when no credential helper is set,
            # neither for every URL (credential.helper) nor for a single one
            # (credential.<url>.helper), because Git would use it next to the
            # helper that the user chose. It keeps the credentials in memory for
            # 2592000 seconds, which is 30 days.
            if ! git_as_user config --get-regexp '^credential\.(.*\.)?helper$' &>/dev/null; then
                git_as_user config --global credential.helper 'cache --timeout=2592000'
            fi
            log "Configured Git."
        fi
    fi
else
    log "Skipping the Git configuration because the script was not started with sudo."
fi

# --- 13. Enable Wayland Support for Electron Apps ---
# Electron versions 28 to 37 read ELECTRON_OZONE_PLATFORM_HINT. With the value
# "auto" an app built on one of them runs on Wayland in a Wayland session and on
# X11 in any other. Electron 38 and later ignore the variable and do the same by
# default.
log "Turning on Wayland support for Electron apps..."

# A value that is already set is kept, whatever it is, because a second line
# for the same variable would override it.
if ! grep -q '^ELECTRON_OZONE_PLATFORM_HINT=' /etc/environment; then
    append_line /etc/environment 'ELECTRON_OZONE_PLATFORM_HINT=auto'
    log "Added ELECTRON_OZONE_PLATFORM_HINT=auto to /etc/environment."
else
    log "/etc/environment already sets ELECTRON_OZONE_PLATFORM_HINT."
fi

# --- 14. Clean Up ---
# "apt autoremove" is not run here, because it would also remove packages that
# apt considered unused before this script started.
log "Deleting the package files that apt downloaded..."
apt-get clean

# --- 15. Final Message ---
log "Setup is complete."
log "Reboot so that every change takes effect: sudo reboot"
