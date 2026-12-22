# PHP & JavaScript Development Environment

[![Open in GitHub Codespaces](https://github.com/codespaces/badge.svg)](https://codespaces.new/himanshu-mahendra-jain/php-javascript-dev-env)

A PHP and JavaScript development environment. Run it as a dev container in GitHub Codespaces, or install it on your own Debian or Ubuntu machine with one setup script.

## What's Inside

| Tool | Description |
| --- | --- |
| **PHP** | The PHP version that your Debian or Ubuntu release ships (Debian stable in the container), with the common extensions |
| **Composer** | PHP dependency manager |
| **Node.js & npm** | The official Debian or Ubuntu packages |
| **Playwright** | Browser automation and testing, with its browsers and the system packages they need |
| **Git** | Version control |
| **Utilities** | `ca-certificates`, `curl`, `gnupg`, `unzip`, `zip` |
| **VS Code** | Code editor with Wayland support turned on (local setup only) |

## Choose a Setup

| | [GitHub Codespaces](#1-dev-containers-github-codespaces) | [Local Setup Script](#2-direct-install-local-setup-script) |
| --- | --- | --- |
| **Where it runs** | In a container on GitHub | Directly on your Debian or Ubuntu system |
| **Setup** | A few clicks; GitHub builds the container | One command; the script installs each tool |
| **Internet** | Always needed | Needed only during setup |
| **What you can change** | The container image and its settings | Anything on your system |
| **Cost** | Free within the limits of GitHub's free tier | Free |

## Prerequisites

- **Disk**: 5 GB free. The local script checks this and stops if there is less.
- **RAM**: 4 GB, with 8 GB recommended
- **Operating system**: Debian or Ubuntu on amd64 or arm64, for the local setup. The release has to be recent enough to have a Node.js version that Playwright supports. The local script checks this before it installs anything.
- **Network**: an internet connection during setup, and the whole time you use Codespaces

## Setup Methods

### 1. Dev Containers: GitHub Codespaces

Codespaces runs the environment as a container, isolated from your own machine. `.devcontainer/Containerfile` defines it. A GitHub Actions workflow builds its `base` stage, tests the finished container and publishes the stage to ghcr.io, on each change and once a week. `devcontainer.json` passes that image to the build as `BASE_IMAGE`, so a new codespace downloads the tools and does not install them.

- **Base image**: `debian:stable-slim`, running as the non-root user `dev`
- **Tools**: PHP, Composer, Node.js, npm and Playwright, ready to use
- **Dependencies on start**: each time the workspace starts, it runs `composer install` if the project has a `composer.json`, and `npm install --no-save` and `npx playwright install` if it has a `package.json`. Both install commands use the versions in the project's lock file when it has one, and neither changes that file. If you add a dependency to `composer.json` or `package.json` by hand, update the lock file yourself.

To set it up, click the **Open in GitHub Codespaces** badge at the top of this page, then **Create codespace**. To work in your own copy of the repo instead:

1. Fork this repo to your GitHub account.
2. In your fork, click **Code**, then **Codespaces**, then **Create codespace on main** (or on the branch you want).

Codespaces finds `.devcontainer` and builds the environment for you. A codespace gets the published image, so a change you make to the Containerfile shows up only after the workflow has published it from `main`. To build from your Containerfile, or when the creation log says that the image on ghcr.io was not found or access was denied, delete the `args` block from `.devcontainer/devcontainer.json` and rebuild. The build then installs every tool itself, which takes a few minutes longer.

### 2. Direct Install: Local Setup Script

`local/local-setup.sh` installs and configures the tools directly on your Debian or Ubuntu system, with no container or virtual machine. It needs root (`sudo`) access.

- **Native speed**: nothing runs through a virtualization layer
- **Full control**: everything is on your own system, so you can change any of it and use it with your other tools and services
- **Works offline**: you need the internet only during setup
- **More tools**: VS Code, on top of what the container has

To set it up:

```bash
git clone <repo-url>
cd php-javascript-dev-env
sudo bash local/local-setup.sh
```

- The script takes no options and stops at any argument it does not know. `--help` prints a short usage text.
- The script asks for your Git name and your email if Git does not have them yet.
- Reboot afterwards so that every change takes effect.
- The setup log is at `/var/log/phpjs-dev-environment-setup.log`.

**Warning**: the script changes your system directly. It upgrades the installed packages, adds Microsoft's apt repository for VS Code, sets `/etc/gai.conf` to prefer IPv4 over IPv6, and edits `/etc/environment`. Back up anything important before you run it.

## Git Configuration

When Git does not have your name or your email yet, the local script asks for the missing value and saves it with the first or second command. It then runs the third, unless you already have a credential helper. Run them yourself to set or change the values:

```bash
git config --global user.name "Your Name"
git config --global user.email "your.email@example.com"
git config --global credential.helper "cache --timeout=2592000"
```

The last command keeps your Git credentials in memory for up to 30 days.

## Check the Setup

After setup, run these commands. Each one prints a message or a version number when its tool works:

```bash
php -r 'echo "PHP is working!\n";'
node -e 'console.log("Node.js is working!");'
composer --version
npm --version
npx playwright --version
```

## Project Structure

```
php-javascript-dev-env/
├── .devcontainer/                      # Dev container for GitHub Codespaces
│   ├── Containerfile                   # Container image definition
│   └── devcontainer.json               # Dev container settings
├── .github/
│   ├── dependabot.yml                  # Weekly updates for the workflows' actions
│   └── workflows/
│       ├── container-test-and-publish-base-image.yml   # Lint, test, publish the base image
│       └── local-setup-script-test.yml                 # Run the setup script in containers
├── local/                              # Local installation
│   └── local-setup.sh                  # Setup script
├── tests/
│   ├── dev-container-smoke-test.sh     # Checks a running dev container
│   ├── local-setup-script-test.sh      # Runs the setup script in a container and checks the result
│   ├── answer-prompts-on-a-terminal.py # Types the answers to the setup's Git prompts
│   ├── open-a-page-in-each-playwright-browser.js   # Browser check that both tests run
│   └── project-with-lock-files/        # Project that the smoke test installs dependencies for
├── LICENSE                             # MIT license
└── README.md                           # Project documentation
```

## Tests

Both workflows run on every pull request and once a week. To run the tests on your own machine you need Docker, Node.js and Python 3.

The first test builds the `base` stage under the name in `devcontainer.json`, so that Docker uses your local image in place of the published one. It then starts the dev container and checks it:

```bash
docker build --target base \
  --tag "$(node -p "require('./.devcontainer/devcontainer.json').build.args.BASE_IMAGE")" \
  --file .devcontainer/Containerfile .devcontainer
npx --yes @devcontainers/cli up --workspace-folder .
tests/dev-container-smoke-test.sh <container-id>
```

The second command prints the container ID in its last line.

The second test runs the setup script in a new container, never on your machine, and removes the container at the end. The last argument says what the script has to do on that release: `installs`, or `refuses` for a release whose Node.js is too old for Playwright.

```bash
tests/local-setup-script-test.sh debian:stable installs
tests/local-setup-script-test.sh ubuntu:24.04 refuses
```

## License

Licensed under the MIT License. See [LICENSE](LICENSE).
