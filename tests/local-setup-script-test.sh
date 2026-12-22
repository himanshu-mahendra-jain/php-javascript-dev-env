#!/usr/bin/env bash
# Runs local/local-setup.sh in a new container and checks what it did.
#
# Usage: tests/local-setup-script-test.sh <image> installs|refuses
#
# <image> is a Debian or Ubuntu image, such as debian:stable. The second
# argument says what the script has to do on that release:
#
#   installs  The release has a Node.js that Playwright supports. The setup
#             runs twice. The first run has no terminal. The second has one,
#             and the test types the Git email at its prompt. The checks
#             cover the installed tools and the settings, and that the second
#             run changes no file that the first one wrote.
#   refuses   The release has an older Node.js. The setup has to stop before
#             it changes the system.
#
# The setup runs in a container and not on the machine that runs the test,
# because it upgrades every package and changes files in /etc.
#
# Set DOCKER to change the docker command, for example DOCKER="sudo docker".
# Exits 0 when every check passes, 1 otherwise. The container is removed at
# the end.

set -u

image="${1:?usage: $0 <image> installs|refuses}"
expected="${2:?usage: $0 <image> installs|refuses}"
case "$expected" in
installs | refuses) ;;
*)
    echo "The second argument must be installs or refuses, not $expected." >&2
    exit 2
    ;;
esac

read -r -a docker_cmd <<<"${DOCKER:-docker}"
repository="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
container="local-setup-script-test-$$"
# The output of each setup run is saved here, because the checks after a run
# read it.
work="$(mktemp -d)"
failures=0

readonly SETUP=/repository/local/local-setup.sh
readonly SETUP_LOG=/var/log/phpjs-dev-environment-setup.log
readonly VSCODE_SOURCE=/etc/apt/sources.list.d/vscode.sources
readonly VSCODE_KEYRING=/usr/share/keyrings/microsoft.gpg
# The files that the setup writes outside a package. Their checksums are
# compared between runs.
readonly SETTINGS_FILES=(/etc/gai.conf /etc/environment "$VSCODE_SOURCE" "$VSCODE_KEYRING")
# The name is in Git before the second run, and the test types the email.
readonly GIT_NAME="Name Set Before The Setup"
readonly GIT_EMAIL="typed-at-the-prompt@example.com"

# The trap removes the container on every exit path, so that a failed run
# does not leave one behind.
trap '"${docker_cmd[@]}" rm --force "$container" >/dev/null 2>&1; rm -rf "$work"' EXIT

as_root() {
    "${docker_cmd[@]}" exec --user root "$container" "$@"
}

# The setup is made for a person who runs it with sudo from their own
# account, so the test runs it the same way, as the user "tester".
# DEBIAN_FRONTEND keeps packages from asking questions during the setup,
# because nobody is there to answer them.
readonly AS_TESTER=(exec --user tester --env HOME=/home/tester --env DEBIAN_FRONTEND=noninteractive)

as_tester() {
    "${docker_cmd[@]}" "${AS_TESTER[@]}" "$container" "$@"
}

# check <name> <command...>: run the command and record the result. A failed
# check also prints the last lines the command wrote, to show why it failed,
# and check then returns 1.
check() {
    local name="$1" output
    shift
    if output="$("$@" 2>&1)"; then
        echo "ok    $name"
    else
        echo "FAIL  $name"
        [ -n "$output" ] && tail -n 15 <<<"$output" | sed 's/^/      /'
        failures=$((failures + 1))
        return 1
    fi
}

# Prints one checksum line for each settings file that exists and the name
# of each one that does not, so that two states of the system can be compared
# as text.
settings_state() {
    # The single quotes are intended: the shell in the container has to
    # expand the variables.
    # shellcheck disable=SC2016
    as_root sh -c 'for file in "$@"; do
        if [ -e "$file" ]; then sha256sum "$file"; else echo "missing $file"; fi
    done' sh "${SETTINGS_FILES[@]}"
}

# Prints every installed package with its version.
package_state() {
    # The single quotes are intended: dpkg-query has to read the format.
    # shellcheck disable=SC2016
    as_root dpkg-query --show --showformat '${Package} ${Version} ${db:Status-Abbrev}\n'
}

# Succeeds when /etc/gai.conf has exactly one precedence line for the range
# and that line has the value.
gai_precedence_is() {
    local range="$1" value="$2" lines
    lines="$(as_root grep -E "^[[:space:]]*precedence[[:space:]]+${range}[[:space:]]" /etc/gai.conf)" || return 1
    [ "$(wc -l <<<"$lines")" -eq 1 ] || return 1
    [ "$(awk '{print $3}' <<<"$lines")" = "$value" ]
}

# Succeeds when the PHP module is loaded.
php_has_module() {
    as_tester php -m | grep -ixF "$1" >/dev/null
}

echo "== container"
if ! check "a container of $image starts" \
    "${docker_cmd[@]}" run --detach --name "$container" \
    --volume "$repository:/repository:ro" --shm-size=2g \
    "$image" sleep infinity; then
    echo "1 check failed"
    exit 1
fi

# The image has only what a container needs. These commands add what the
# setup expects from an installed system: sudo, a user with a home directory
# and the time zone data. sudo removes most variables from the environment,
# so the sudoers file names DEBIAN_FRONTEND as one that it passes on to the
# setup.
# shellcheck disable=SC2016
if ! check "the container gets sudo and the user tester" as_root sh -c '
    export DEBIAN_FRONTEND=noninteractive
    apt-get update &&
        apt-get install -y --no-install-recommends sudo tzdata &&
        useradd --create-home --shell /bin/bash tester &&
        printf "%s\n" "tester ALL=(ALL) NOPASSWD: ALL" \
            "Defaults:tester env_keep += \"DEBIAN_FRONTEND\"" >/etc/sudoers.d/tester &&
        chmod 0440 /etc/sudoers.d/tester'; then
    echo "1 check failed"
    exit 1
fi

settings_before="$(settings_state)"
packages_before="$(package_state)"

echo "== arguments"
help_prints_usage() {
    as_tester bash "$SETUP" --help | grep '^Usage:'
}

unknown_argument_is_refused() {
    local status
    as_tester sudo bash "$SETUP" --no-such-option
    status=$?
    [ "$status" -eq 2 ] && ! as_root test -e "$SETUP_LOG"
}

check "--help prints the usage text without sudo" help_prints_usage
check "an unknown argument ends the setup with exit code 2 before it starts" \
    unknown_argument_is_refused

# run_setup <log file> <command...>: run the setup with the command, save
# what it prints and print the last lines, which check shows when the run
# fails. The exit status is the setup's.
run_setup() {
    local log="$1" status
    shift
    "$@" >"$log" 2>&1 </dev/null
    status=$?
    tail -n 15 "$log"
    return "$status"
}

if [ "$expected" = refuses ]; then
    echo "== setup on a release whose Node.js is too old"
    setup_exits_with_1() {
        run_setup "$work/setup.log" as_tester sudo bash "$SETUP"
        [ $? -eq 1 ]
    }

    check "the setup stops with exit code 1" setup_exits_with_1
    check "it says which Node.js version it needs" \
        grep -F "This script needs Node.js" "$work/setup.log"
    check "it changed no settings file" test "$(settings_state)" = "$settings_before"
    check "it installed, upgraded and removed no package" \
        test "$(package_state)" = "$packages_before"
else
    echo "== first run, without a terminal"
    # The later checks all need a finished setup, so the test ends here when
    # the first run fails. Their failures would only repeat this one.
    if ! check "the setup finishes with exit code 0" \
        run_setup "$work/first-run.log" as_tester sudo bash "$SETUP"; then
        echo "1 check failed"
        exit 1
    fi
    check "the log file ends with the completion message" \
        as_root sh -c "tail -n 2 $SETUP_LOG | grep -F 'Setup is complete.'"
    check "the setup says that it cannot ask for the Git settings" \
        grep -F "there is no terminal to ask in" "$work/first-run.log"
    check "Git has no name for the user" \
        sh -c '! "$@"' sh as_tester git config --global user.name

    echo "== installed tools"
    # These are the commands of the README's section "Check the Setup".
    check "php runs a script" as_tester php -r 'echo "PHP is working!\n";'
    check "node runs a script" as_tester node -e 'console.log("Node.js is working!");'
    check "composer reports a version" as_tester composer --version
    check "npm reports a version" as_tester npm --version
    check "npx playwright reports a version" as_tester npx playwright --version
    check "Visual Studio Code is installed from Microsoft's repository" \
        as_root sh -c "apt-cache policy code | grep -F packages.microsoft.com"
    # These are the modules of the PHP packages that the setup installs, and
    # ctype, pdo and tokenizer, which the setup's comment says come with them.
    for module in bcmath ctype curl gd gmp intl ldap mbstring mysqli pdo \
        pdo_mysql pdo_pgsql pdo_sqlite pgsql soap sqlite3 tokenizer xml zip; do
        check "PHP has the module $module" php_has_module "$module"
    done
    # The browser check prints its own result lines, one for each browser.
    # shellcheck disable=SC2016
    as_tester sh -c 'NODE_PATH="$(npm root --global)" node /repository/tests/open-a-page-in-each-playwright-browser.js' ||
        failures=$((failures + 1))

    echo "== settings"
    check "/etc/gai.conf has one line for ::1/128 with precedence 50" gai_precedence_is "::1/128" 50
    check "/etc/gai.conf has one line for ::/0 with precedence 40" gai_precedence_is "::/0" 40
    check "/etc/gai.conf has one line for 2002::/16 with precedence 30" gai_precedence_is "2002::/16" 30
    check "/etc/gai.conf has one line for ::/96 with precedence 20" gai_precedence_is "::/96" 20
    check "/etc/gai.conf has one line for ::ffff:0:0/96 with precedence 100" gai_precedence_is "::ffff:0:0/96" 100
    check "/etc/environment sets ELECTRON_OZONE_PLATFORM_HINT to auto" \
        as_root grep -x "ELECTRON_OZONE_PLATFORM_HINT=auto" /etc/environment
    check "every user can read the VS Code keyring" \
        test "$(as_root stat --format %a "$VSCODE_KEYRING")" = 644
    apt_update_has_no_warning() {
        local output
        output="$(as_root apt-get update 2>&1)" || return 1
        ! grep -E '^(W|E|N):' <<<"$output"
    }
    check "apt-get update reports no warning about a repository" apt_update_has_no_warning
    check "the setup left no download directory in /tmp" \
        test -z "$(as_root find /tmp -mindepth 1 -maxdepth 1 -name 'tmp.*')"
    check "every file in the user's home directory belongs to the user" \
        test -z "$(as_root find /home/tester ! -user tester)"

    echo "== second run, on a terminal, with a Git name already set"
    as_tester git config --global user.name "$GIT_NAME"
    settings_after_first_run="$(settings_state)"
    # The name prompt has an answer too, although the setup must not ask for
    # the name. Without an answer a setup that asks would wait until the job
    # is stopped, and with one the check of the name below fails.
    check "the setup finishes with exit code 0" \
        run_setup "$work/second-run.log" \
        python3 "$repository/tests/answer-prompts-on-a-terminal.py" \
        "Enter your full name for Git: =A Name That Must Not Replace The Other" \
        "Enter your email for Git: =$GIT_EMAIL" \
        -- "${docker_cmd[@]}" "${AS_TESTER[@]}" --interactive --tty "$container" \
        sudo bash "$SETUP"
    check "it changed no settings file" \
        test "$(settings_state)" = "$settings_after_first_run"
    check "it kept the Git name that was set" \
        test "$(as_tester git config --global user.name)" = "$GIT_NAME"
    check "it saved the Git email typed at its prompt" \
        test "$(as_tester git config --global user.email)" = "$GIT_EMAIL"
    check "it set the credential helper that keeps credentials for 30 days" \
        test "$(as_tester git config --global credential.helper)" = "cache --timeout=2592000"
    check "every file in the user's home directory still belongs to the user" \
        test -z "$(as_root find /home/tester ! -user tester)"
fi

if [ "$failures" -eq 0 ]; then
    echo "all checks passed"
else
    echo "$failures check(s) failed"
    exit 1
fi
