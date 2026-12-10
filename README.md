# commons

The frame every project shares: one set of `make` commands, compose fragments and
secret loading for every module. It knows no project, language or provider; each project
tells it what it needs in `commons.ctx`, `.github/modules.json` and the scripts of its own modules.

## Adopt

```sh
git submodule add https://github.com/br4zz4/commons .commons
.commons/bin/init
```

`init` is idempotent and never overwrites: it creates `Makefile` (with
`include .commons/make/main.mk`), `commons.ctx`, `compose.yml` and the `.gitignore` entry, then
runs `make conform` to list what is missing. Fill `commons.ctx`, then run `make git.origin.setup`
once the generated `pr.yml` is on the default branch.

## commons.ctx

```
COMMONS_PROJECT=myproject
COMMONS_ENVS=development,test,staging,production
COMMONS_ENV_LOCAL=development
COMMONS_ENV_CHECK=test
COMMONS_ENV_REMOTE=staging
COMMONS_VAULT=myproject
COMMONS_RESTRICTED_VAULT=myproject::restricted
COMMONS_RESTRICTED_ENVS=production
COMMONS_SCOPE={vault}:secrets.{module}.{side}.{env}
COMMONS_REF=v1
```

Comment out `COMMONS_VAULT` for a project without ward. See `docs/contract.md` for every key.

## Commands

| make | runs |
|---|---|
| `<m>.lint` `<m>.audit` `<m>.test` | `<code>/run/<step>` when it exists (compose container, same script in CI), else `<code>/ci/checks/<step>.sh` |
| `<m>.build` | `<code>/ci/checks/build.sh` |
| `<m>.validate` `<m>.plan` | `<infra>/ci/checks/<step>.sh` |
| `<m>.<name>` | `<code>/run/<name>` |
| `<m>.shell` `<m>.db` `<m>.keys` | shell, `psql "$DATABASE_URL"`, key names of the scope |
| `<m>.remote` `<m>.secrets` | `<infra>/ops/remote.sh`, secret push through `<infra>/ops/secrets.sh` |
| `build-image <m> <dev\|agent\|release>` | module image (see Images; run `commons build-image` directly) |
| `up` `down` `logs` | compose services (`up` follows `DEV_MODE`, see Dev mode) |
| `conform` `git.origin.setup` `commons.update` `help` | project checks and maintenance |

Every command takes `ENV=`, `ARGS=`, `DEV_MODE=` and, for restricted environments, `CONFIRM=<project>`.

## Images

`commons build-image <module> <dev|agent|release> [--tag T]... [--platform P] [--push] [--cache-ref R]` builds the module image from one generic Dockerfile (`docker/Dockerfile.tmpl`). Without `--tag` the image is `<project>-<module>:<target>`; with `--tag` only the given tags are applied.

`--cache-ref R` (CI) reads and writes the layer cache in the registry (`type=registry,ref=R,mode=max`) and pushes the image straight from the builder, so it requires `--push`. It runs on a `docker-container` buildx builder named `commons`, created on demand. Runners are ephemeral, so this is what lets `base`, `tools` and `deps` come back as `CACHED` when the manifests did not change. Without the flag the command is the plain `docker build`.

Stages: `base` (runtime) → `tools` (compilers) → `deps` (manifests + dependencies) → `dev` (dev tools, `CMD_DEV`) → `agent` (coding agent runtime) · `source` (code) → `release` (dependencies + code, `release.env`, user, `CMD_RELEASE`). Each stage copies only its own scripts, so editing a `dev` script never invalidates `deps`.

Layout in commons:

```
docker/
  Dockerfile.tmpl
  common/                      stage scripts of every stack (agent)
  stacks/<stack>/              ruby, go, elixir, node
    defaults.env               BASE_IMAGE, CMD_DEV, CMD_RELEASE, EXPOSE, RELEASE_USER, DEPS_PATHS
    manifests                  dependency files, one per line (Gemfile, Gemfile.lock)
    base.env                   KEY=VALUE, becomes ENV after the base stage
    release.env                KEY=VALUE, becomes ENV in the release stage
    agent.env                  KEY=VALUE, becomes ENV in the agent stage
    <stage>.<NN>.<name>.sh     stage scripts, steps of 10
```

Layout in the module (`<code>/.module/`):

```
build.env                      STACK, STACK_VERSION and overrides of defaults.env
release.env                    optional, extra ENV for release
scripts/<stage>.<NN>.<name>.sh module scripts, `50` by convention
```

Scripts are named `<stage>.<NN>.<name>.sh` with stage in `base|tools|deps|dev|agent|release`. Common, stack and module scripts are merged by file name (the module wins on equal names) and run in name order with `set -e`; a failure aborts the build and prints the script name. A stage without scripts is fine.

`DEPS_ENV` (`release` for the release target, `dev` for `dev` and `agent`) reaches the `deps` scripts; `STACK_VERSION`, `PROJECT` and `RELEASE_USER` reach every stage.

```sh
# <code>/.module/build.env
STACK=ruby
STACK_VERSION=3.4.7

commons build-image core dev
commons build-image core agent
commons build-image core release --platform linux/amd64 --tag registry/app:1.0 --push
commons build-image core release --platform linux/amd64 --tag registry/app:1.0 --push --cache-ref registry/app:buildcache
```

### Node stack

`BASE_IMAGE=node:<STACK_VERSION>-slim`, `npm run dev` / `npm start` on port 3000. `package.json` and `package-lock.json` are required by `npm ci`, which installs every dependency (dev ones included) with the npm cache kept between builds. `release` sets `NODE_ENV=production`, runs `npm run build` when it exists, prunes the dev dependencies and runs as `app`; `/source` is read-only for that user (grant writable directories in `<code>/.module/scripts/release.50.<name>.sh`).

- add `node_modules` to `<code>/.dockerignore`, otherwise a local install is copied over the image's in `release`;
- a compose service that mounts the code on `/source` hides the installed `node_modules`; keep them with an extra volume `- /source/node_modules`;
- only the root manifests are copied before `npm ci`, so npm workspaces and install scripts that read the source are not supported.

### Agent stage

`agent` is the image a coding agent works in: the `dev` image, with the same dependencies, plus Node 24 (`node`, `npm`; not reinstalled when the base image already has it), `gh`, `git` and Chromium from Debian packages (the stack base images must be Debian). It runs as the non-root user `1000:1000` with `HOME=/home/agent` and `WARD_OPTIONAL=1`, and holds no secret. Chromium runs without its sandbox, which a container with no extra privileges cannot create.

It follows the main container contract of the [kandev Kubernetes executor](https://github.com/kdlbs/kandev/blob/main/docs/public/k8s.md): `/opt/kandev`, `/run/kandev/home`, `/workspace` and `/var/lib/kandev` are writable. Kandev mounts volumes over them and replaces `HOME`, so set `runAsUser: 1000`, `runAsGroup: 1000` and `fsGroup: 1000` in the pod template. `npm install -g` writes to `/opt/kandev/npm-global`, and the `DEPS_PATHS` of the stack belong to the agent user.

In the `node` stack `agent` moves `/source/node_modules` to `/node_modules`, so a repository cloned anywhere (`/workspace/<name>`) runs its tests with no install: `require`, ESM `import` and `npm run` walk up the directories. `/node_modules` belongs to the agent user (Vite cache) and `/node_modules/.bin` is on `PATH`. The dependencies are those of the lockfile the image was built from.

Module customisation goes in `<code>/.module/scripts/agent.<NN>.<name>.sh`, which runs as root; `agent.90.permissions.sh` runs last and hands the writable paths to the agent user.

## Compose

```yaml
include:
  - .commons/compose/database.yml
  - .commons/compose/mail.yml
```

The database reads `DATABASE_PORT`, `DATABASE_USERNAME` and `DATABASE_PASSWORD` from `.env` and fails when any is missing (the server listens on `DATABASE_PORT` too, so host and container share one port). `cache.yml` and `mail.yml` work the same way: `CACHE_PORT`, `MAIL_PORT` and `SMTP_PORT` come from `.env`, have no default and fail when missing.

There is no Redis by default: Rails projects use Solid Cache and Solid Queue on Postgres. `cache.yml` is opt-in: declare `redis` in the module `services` of `.github/modules.json` (or include `.commons/compose/cache.yml` by hand, port `COMMONS_CACHE_PORT`) and record the exception in an ADR.

`commons run <module> <script>` runs the script in the module's compose service when `compose.yml` has a service named like the module (profiles included). It builds the dev image (`commons build-image <module> dev`, cached) and runs `docker compose run --rm --service-ports <module> ./run/<script>`, so the service's `depends_on` brings the dependencies up. With any other `ENV` (for example `make core.console ENV=staging`) the script still runs in the container, with `--no-deps`, `ENVIRONMENT` and `WARD_CONTEXT` of that environment (a restricted environment asks for confirmation on the host before docker). Without such a service the script runs on the host as before.

`lint`, `audit` and `test` use `<code>/run/<step>` when it exists: in the compose service's container when there is one (as above), and the pipeline runs that same script on the host. Without `run/<step>` they fall back to `<code>/ci/checks/<step>.sh`. `build`, `validate` and `plan` are unchanged.

`commons shell <module>` opens a `zsh` (or `$COMMONS_SHELL`) in that same service after building the dev image, and always exits 0 (the exit status of the last command typed in an interactive shell is not an error). A module `run/shell` overrides it. Only `start` and `server` publish the service ports; every other script runs without them, so two runs never fight over a port.

### Dev mode

`DEV_MODE` says where the app and its dependencies run in development; `ENV` says only which secrets are loaded. Precedence: `DEV_MODE` in the environment or on the `make` line > `DEV_MODE=` in the `.env` at the project root > `container`. Any other value fails with `commons: DEV_MODE <x> inválido (container|host|native)`.

```
# DEV_MODE: onde o app e as dependências rodam (default: container)
#   container  app e dependências no docker
#   host       app na máquina, dependências no docker (sobem sozinhas)
#   native     app e dependências na máquina, nenhum docker
# DEV_MODE=container
```

| `DEV_MODE` | `<m>.<run>`, `<m>.lint\|audit\|test`, `<m>.shell` | `make up` |
|---|---|---|
| `container` | in the module's compose service | dependencies, then each module with a service and `run/start` |
| `host` | on the host with mise and ward; for the local and check environments the dependencies (services outside the `tools` profile) are brought up first with `docker compose up -d --wait` | dependencies only |
| `native` | on the host; warns when `DATABASE_HOST`/`DATABASE_PORT` of the `.env` do not accept a connection; docker is never called | prints `commons: DEV_MODE=native, nada a subir` |

`make down` runs `docker compose --profile '*' down --remove-orphans`, so the app started by `make up` goes down with the dependencies.

### Module base service

`compose/module.yml` is a base dev service to extend, so a project only declares what is its own:

```yaml
services:
  core:
    extends: {file: .commons/compose/module.yml, service: module}
    image: <project>-core:dev
    environment:
      WARD_CONTEXT: secrets.core.code.development
    volumes:
      - ./modules/core/code:/source
```

It brings `working_dir`, `command: ["./run/start"]` (used by `make up`; `commons run` overrides it), the root `.env`, `DATABASE_HOST`, `SMTP_HOST`, the ward wiring, the `WEB_PORT` mapping, the read-only vault and `depends_on: database (healthy)`. Relative paths resolve against `.commons/compose/`, so it expects the commons at `.commons/` in the project root.

### Build-time placeholders

The `ruby` stack precompiles the Bootsnap cache in the release stage (`release.05.bootsnap.sh`, only when the app has `bin/rails` and the `bootsnap` gem), so a container does not rebuild `tmp/cache/bootsnap` on every cold start.

`<code>/.module/precompile.env` (`KEY=VALUE`, `#` and blank lines ignored) holds the variables `assets:precompile` needs when the release image is built without runtime secrets. It reaches only the release stage, so editing it never invalidates the dependency layer.

## Worktrees

`make worktree.setup SLOT=<1..10>` prepares a git worktree so several can run services side by side. Run it inside `<project>/.worktrees/<name>`, never in the root checkout.

- copies `.env` and `.ward` from the root checkout; every `*_PORT` becomes base + SLOT × 100 (`DATABASE_PORT=4005` with `SLOT=2` gives `4205`) and every `*_URL` carrying `:<base>` follows;
- initialises submodules and writes `.commons-worktree` (`COMMONS_WORKTREE`, `COMMONS_WORKTREE_SLOT`, git-excluded);
- from then on compose runs as project `<COMMONS_PROJECT>-<worktree>`, so containers and volumes never mix with the root;
- builds the dev image of each module with a compose service, then runs the hooks `.project/worktree/*.sh` and `<code>/run/worktree.setup` in name order (`COMMONS_WORKTREE` and `COMMONS_WORKTREE_SLOT` exported).

Fails without touching any file when `SLOT` is missing or outside 1..10, in the root checkout, or when a resulting port passes 65535. `make worktree.teardown` runs `docker compose down --volumes --remove-orphans` for the worktree project; call it before removing the worktree.

## Example

`examples/polyglot` has a ruby, a go and an elixir module with the same hooks; the CI of this
repo runs `make <m>.lint` and `make <m>.test` on each.
