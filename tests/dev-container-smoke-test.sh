#!/usr/bin/env bash
# Checks a running dev container of this repository from the host.
#
# Usage: tests/dev-container-smoke-test.sh <container-id>
#
# Start the container with the dev container CLI from the repository's
# directory, because the checks read files of the repository through the
# workspace directory that the CLI mounts in the container:
#
#   npx --yes @devcontainers/cli up --workspace-folder .
#
# Set DOCKER to change the docker command, for example DOCKER="sudo docker".
# Exits 0 when every check passes, 1 otherwise.
#
# The checks download two small packages from Packagist and from the npm
# registry. They write only below /tmp in the container.

set -u

container="${1:?usage: $0 <container-id>}"
read -r -a docker_cmd <<<"${DOCKER:-docker}"
failures=0

# The checks copy the project with lock files to this directory and install
# its dependencies there, so that the repository's own copy stays as it is.
readonly PROJECT=/tmp/project-with-lock-files
readonly EMPTY_DIRECTORY=/tmp/directory-without-a-project

# No user is named, so each command runs as the user that the container was
# started with. The check of the user below depends on that.
in_container() {
    "${docker_cmd[@]}" exec "$container" "$@"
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

# Succeeds when the PHP module is loaded.
php_has_module() {
    in_container php -m | grep -ixF "$1" >/dev/null
}

# Succeeds when /etc/gai.conf has exactly one precedence line for the range
# and that line has the value.
gai_precedence_is() {
    local range="$1" value="$2" lines
    lines="$(in_container grep -E "^[[:space:]]*precedence[[:space:]]+${range}[[:space:]]" /etc/gai.conf)" || return 1
    [ "$(wc -l <<<"$lines")" -eq 1 ] || return 1
    [ "$(awk '{print $3}' <<<"$lines")" = "$value" ]
}

# Prints the checksums of the project's two lock files.
lock_file_checksums() {
    in_container sha256sum "$PROJECT/composer.lock" "$PROJECT/package-lock.json"
}

# The dev container CLI mounts the repository in the container. The mount is
# the container's only bind mount, and its destination is the workspace
# directory.
workspace="$("${docker_cmd[@]}" inspect --format \
    '{{range .Mounts}}{{if eq .Type "bind"}}{{.Destination}}{{end}}{{end}}' "$container")"
if [ -z "$workspace" ] || ! in_container test -f "$workspace/.devcontainer/devcontainer.json"; then
    echo "The container $container does not have this repository as its workspace." >&2
    echo "Start it with the dev container CLI as the comment at the top of $0 shows." >&2
    exit 1
fi

echo "== container settings"
check "commands run as the user dev" test "$(in_container id --user --name)" = dev
check "an init process is the container's first process" \
    test "$(in_container cat /proc/1/comm)" = docker-init
check "/dev/shm has 2 GiB" \
    test "$(in_container df --block-size=1 --output=size /dev/shm | tail -n 1 | tr -d ' ')" = 2147483648
check "a program runs from /tmp" \
    in_container sh -c 'cp /bin/true /tmp/copy-of-true && /tmp/copy-of-true && rm /tmp/copy-of-true'

echo "== tools"
# These are the commands of the README's section "Check the Setup".
check "php runs a script" in_container php -r 'echo "PHP is working!\n";'
check "node runs a script" in_container node -e 'console.log("Node.js is working!");'
check "composer reports a version" in_container composer --version
check "npm reports a version" in_container npm --version
check "npx playwright reports a version" in_container npx playwright --version
check "git reports a version" in_container git --version
# These are the modules of the PHP packages that the Containerfile installs,
# and ctype, pdo and tokenizer, which its comment says come with them.
for module in bcmath ctype curl gd gmp intl ldap mbstring mysqli pdo \
    pdo_mysql pdo_pgsql pdo_sqlite pgsql soap sqlite3 tokenizer xml zip; do
    check "PHP has the module $module" php_has_module "$module"
done

echo "== Playwright browsers"
# The browser check prints its own result lines, one for each browser.
# shellcheck disable=SC2016
in_container sh -c 'NODE_PATH="$(npm root --global)" node "$1"' sh \
    "$workspace/tests/open-a-page-in-each-playwright-browser.js" ||
    failures=$((failures + 1))
# The check uses IDs that no account in the container has, because the dev
# container tools give dev the IDs of the host user on a Linux host, and the
# checks of the start command below pass by dev's own IDs alone on a host
# whose user has the IDs that dev was created with.
# shellcheck disable=SC2016
check "a user with other IDs can create a directory in the browser directory" \
    "${docker_cmd[@]}" exec --user 54321:54321 "$container" sh -c \
    'mkdir "$PLAYWRIGHT_BROWSERS_PATH/write-check" && rmdir "$PLAYWRIGHT_BROWSERS_PATH/write-check"'

echo "== address precedence"
check "/etc/gai.conf has one line for ::1/128 with precedence 50" gai_precedence_is "::1/128" 50
check "/etc/gai.conf has one line for ::/0 with precedence 40" gai_precedence_is "::/0" 40
check "/etc/gai.conf has one line for 2002::/16 with precedence 30" gai_precedence_is "2002::/16" 30
check "/etc/gai.conf has one line for ::/96 with precedence 20" gai_precedence_is "::/96" 20
check "/etc/gai.conf has one line for ::ffff:0:0/96 with precedence 100" gai_precedence_is "::ffff:0:0/96" 100

echo "== dependencies on start"
# The command is read from devcontainer.json, so that the checks run what a
# starting container runs. Node.js reads the file, because the container has
# no other JSON tool.
start_command="$(in_container node --print \
    "require('$workspace/.devcontainer/devcontainer.json').postStartCommand")"

in_container rm -rf "$PROJECT" "$EMPTY_DIRECTORY"
in_container cp -r "$workspace/tests/project-with-lock-files" "$PROJECT"
in_container mkdir "$EMPTY_DIRECTORY"
checksums_before="$(lock_file_checksums)"

# Runs the start command in the directory, as a starting container runs it
# in the workspace directory.
run_start_command() {
    "${docker_cmd[@]}" exec --workdir "$1" "$container" sh -c "$start_command"
}

start_command_skips_both_installs() {
    local output
    output="$(run_start_command "$EMPTY_DIRECTORY" 2>&1)" || return 1
    grep -F "Skipping composer" <<<"$output" && grep -F "Skipping npm" <<<"$output"
}

# The project's lock files name psr/log 3.0.0 and ms 2.1.2, and its
# composer.json and package.json allow the later versions that exist. An
# install that ignored a lock file would install a later version, and one
# that updated it would change the file.
check "the start command finishes in a project with both lock files" \
    run_start_command "$PROJECT"
check "it changed neither composer.lock nor package-lock.json" \
    test "$(lock_file_checksums)" = "$checksums_before"
check "Composer installed the version that composer.lock names" \
    test "$(in_container node --print "require('$PROJECT/vendor/composer/installed.json').packages[0].version")" = 3.0.0
check "npm installed the version that package-lock.json names" \
    test "$(in_container node --print "require('$PROJECT/node_modules/ms/package.json').version")" = 2.1.2
check "the start command skips both installs in a directory without a project" \
    start_command_skips_both_installs

if [ "$failures" -eq 0 ]; then
    echo "all checks passed"
else
    echo "$failures check(s) failed"
    exit 1
fi
