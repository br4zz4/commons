---
title: DEV_MODE escolhe onde o app e as dependências rodam (container, host, native)
status: done
created: 2026-12-09
updated: 2026-12-09
owner: "@oporpino"
certainty: high
---

# DEV_MODE escolhe onde o app e as dependências rodam

> **TLDR**: uma variável `DEV_MODE=container|host|native` (no `.env` do projeto, sobrescrevível na chamada) passa a decidir se `make <m>.<cmd>` roda no container ou no host e o que `make up` sobe; `ENV` continua decidindo só quais segredos, inclusive dentro do container; e `make <m>.keys` passa a funcionar sob agente.

# what

Como dev Brazza, quero escolher no `.env` se o app roda no container ou direto na minha máquina (com as dependências no docker ou nativas), para usar o mesmo `make core.test` / `make core.console` / `make up` em qualquer um dos três jeitos sem trocar de comando.

## out of scope

- Modo por módulo (`DEV_MODE_CORE`): um `DEV_MODE` vale para o projeto inteiro.
- Detectar conflito de porta: `make core.start` com o app já no ar via `make up` falha com o erro do próprio docker.
- Instalar ou gerenciar Postgres/mail nativos no modo `native`.
- `make <m>.secrets` sob agente: o push precisa ler valores para achar chaves vazias ou `CHANGE_ME` e continua operação humana.
- Mudança de efeito colateral aceita: `make <m>.remote` passa a rodar sob agente (a checagem de colisão só lê nomes; `ward exec` usa os valores sem expô-los; produção segue exigindo `CONFIRM`).
- Ler o `.env` inteiro no processo do commons: só as chaves citadas nesta spec (`DEV_MODE`, `DATABASE_HOST`, `DATABASE_PORT`).

## acceptance criteria

    Cenário: default sem DEV_MODE mantém o comportamento atual
      Dado um projeto com serviço `core` no compose.yml e sem DEV_MODE no .env nem no ambiente
      Quando roda `make core.test`
      Então o script roda via `docker compose run --rm core ./run/test`

    Cenário: DEV_MODE do .env
      Dado `DEV_MODE=host` no .env da raiz
      Quando roda `make core.console`
      Então `./run/console` roda no host sob `mise exec` com o escopo de development carregado pelo ward

    Cenário: precedência da chamada sobre o .env
      Dado `DEV_MODE=host` no .env
      Quando roda `make core.console DEV_MODE=container`
      Então o script roda no container

    Cenário alternativo: valor inválido
      Dado `DEV_MODE=local` no .env
      Quando roda qualquer `make core.<x>` ou `make up`
      Então falha com `commons: DEV_MODE local inválido (container|host|native)` sem chamar docker nem ward

    Cenário: host sobe as dependências antes de rodar
      Dado `DEV_MODE=host` e o Postgres do compose parado
      Quando roda `make core.test`
      Então o commons roda `docker compose up -d --wait` (sem profile, só database e mail) antes do script
      E `./run/test` roda no host

    Cenário: host com ambiente remoto não sobe dependências
      Dado `DEV_MODE=host`
      Quando roda `make core.console ENV=staging`
      Então nenhum `docker compose up` é chamado e o script roda no host com o escopo de staging

    Cenário: hooks no host
      Dado `DEV_MODE=host`
      Quando roda `make core.lint`, `make core.audit` ou `make core.test`
      Então `run/<passo>` roda no host com o escopo de check (`ENVIRONMENT=test`)

    Cenário: shell no host
      Dado `DEV_MODE=host`
      Quando roda `make core.shell`
      Então abre o `$SHELL` no host sob mise e ward, sem `docker compose run`

    Cenário: native não chama docker
      Dado `DEV_MODE=native`
      Quando roda `make core.test`
      Então nenhum comando `docker` é chamado e o script roda no host
      E se `DATABASE_HOST`/`DATABASE_PORT` do .env não aceitarem conexão, imprime o aviso do dbcheck e segue

    Cenário: ENV não local roda no container
      Dado `DEV_MODE=container`
      Quando roda `make core.console ENV=staging`
      Então roda `docker compose run --rm --no-deps -e ENVIRONMENT=staging -e WARD_CONTEXT=secrets.core.code.staging core ./run/console`

    Cenário alternativo: produção no container exige confirmação no host
      Dado `DEV_MODE=container` e production em COMMONS_RESTRICTED_ENVS
      Quando roda `make core.console ENV=production` sem CONFIRM e sem TTY
      Então falha com `ambiente production exige CONFIRM=<projeto>` antes de qualquer `docker`

    Cenário: make up no container sobe deps e app
      Dado `DEV_MODE=container` e o módulo `core` com `run/start`
      Quando roda `make up`
      Então a imagem dev é construída, `docker compose up -d --wait` sobe as deps e `docker compose up -d --wait core` sobe o app rodando `./run/start`
      E `make down` derruba deps e app

    Cenário: make up no host
      Dado `DEV_MODE=host`
      Quando roda `make up`
      Então só `docker compose up -d --wait` (deps) roda

    Cenário: make up no native
      Dado `DEV_MODE=native`
      Quando roda `make up`
      Então imprime `commons: DEV_MODE=native, nada a subir` e sai 0 sem chamar docker

    Cenário: keys sob agente
      Dado o ward em modo agente (`FAKE_WARD_AIMODE=1` nos testes, agente real no uso)
      Quando roda `make core.keys`
      Então lista os nomes das chaves do escopo sem ler valores e sai 0

    Cenário: run e hook no host sob agente
      Dado `DEV_MODE=host` e o ward em modo agente
      Quando roda `make core.test.diff`
      Então o script roda sob `ward exec` e passa, sem a mensagem "modo de agente"

    Cenário: macOS e Linux
      Dado `sh` POSIX em macOS e Linux
      Quando a suíte `tests/run.sh` roda nos jobs unit-macos e unit-linux
      Então todos os casos novos passam nos dois

# why

Hoje o commons decide sozinho: se o `compose.yml` tem serviço com o nome do módulo, todo `run/*` e todo hook `lint|audit|test` vão para o container (`bin/commons:53` e `:91`); o único jeito de rodar no host é um `ENV` não local, o que mistura duas perguntas diferentes (onde roda × quais segredos). Quem prefere rodar Ruby direto na máquina (mais rápido, debugger nativo, sem rebuild de imagem) não tem como, e quem quer o app inteiro no docker não tem um `make up` que suba o app. Além disso, `make core.console ENV=staging` só roda no host porque o commons não repassa o ambiente ao container, não por impossibilidade. Uma variável explícita com três valores responde "onde roda" de um jeito só, e `ENV` volta a responder só "quais segredos".

`make <m>.keys` falha sob agente porque `commons_scope_names` usa `ward secrets --json`, que o ward bloqueia em modo agente (lê valores); listar nomes não precisa de valores.

# how

Sem feature flag: o default `container` reproduz o comportamento de hoje (exceto `ENV` não local, que passa a ir ao container, decisão explícita desta spec); os modos novos só ligam com `DEV_MODE` setado. Sem telas. `staging: none` (biblioteca). Todo código é `sh` POSIX (macOS e Linux), checado por `shellcheck -S warning`. Testes só no `tests/run.sh` e fakes em `tests/fixtures/` (tester). Local: `shellcheck`; a suíte completa roda no CI do PR (`unit-linux`, `unit-macos`).

Vocabulário (vai para `docs/contract.md`):

- **dev mode**: onde o app e as dependências rodam no desenvolvimento. `container` = app e deps no docker; `host` = app no host, deps no docker (sobem sozinhas); `native` = app e deps no host, nenhum docker.
- **dependências (deps)**: serviços do `compose.yml` fora do profile `tools` (database, mail, cache).
- **ENV / ambiente**: quais segredos e `ENVIRONMENT` (development, test, staging, production). Independente do dev mode.

## PR 1 — `keys` sem ler valores (branch: `fix/keys-names-only`, base: `main`)
**Entrega:** `commons_scope_names` lista nomes sem `ward secrets --json`, então `keys` funciona sob agente. `commons_scope_json` continua só para `commons_scope_missing` (secrets).
**Arquivos:**
- Test `tests/fixtures/fakebin/ward` (tester): subcomando `catalog --json` que devolve os paths do escopo (formato real confirmado antes com `ward catalog --json` num projeto com vault) e funciona com `FAKE_WARD_AIMODE=1`
- Test `tests/run.sh` (tester): `t_aimode_keys_fails` vira `t_aimode_keys_lists_names` (rc 0, nomes `A` e `B` na saída, `never_leaks`); `t_aimode_hook_fails` renomeado para `t_aimode_hook_runs` (já passa hoje; nome passa a dizer o que verifica)
- Modify `lib/ctx.sh` → `commons_scope_names` usa `ward catalog --json` filtrado pelo escopo (vault + secret-path), sem valores
**Passos:** confirmar o formato do `ward catalog --json` → testes vermelhos → troca em `commons_scope_names` → verdes → commit `fix: list scope key names without reading values`
**Pronto para prod:** `keys`, `remote` (colisão) e `secrets` (lista de nomes) leem os mesmos nomes por outra fonte; `secrets` segue lendo valores para o check de vazios.
**Valida:** `shellcheck -S warning bin/* lib/*.sh tests/*.sh`; CI `unit-linux` e `unit-macos` verdes.

## PR 2 — Resolução do `DEV_MODE` e modos host/native em run, hook e shell (branch: `feat/dev-mode-2`, base: `fix/keys-names-only`)
**Entrega:** o commons resolve o dev mode e despacha `run`, `hook` (lint/audit/test) e `shell` por ele; host sobe as deps antes; native não chama docker.
**Arquivos:**
- Create `lib/dotenv.sh` → `commons_dotenv_get <KEY>`: lê `KEY=valor` do `$COMMONS_ROOT/.env` (ignora `#` e linhas vazias, tira aspas simples/duplas e espaços nas pontas, última ocorrência vence, `.env` ausente = vazio); não exporta nada
- Create `lib/mode.sh` → `commons_resolve_mode`: `${DEV_MODE:-$(commons_dotenv_get DEV_MODE)}`, vazio = `container`; fora de `container|host|native` morre com `DEV_MODE <x> inválido (container|host|native)`; exporta `COMMONS_DEV_MODE`. `commons_deps_up`: `compose_check` + `docker compose up -d --wait` quando há `compose.yml`
- Modify `bin/commons`:
  - carrega `lib/dotenv.sh` e `lib/mode.sh`; `commons_resolve_mode` roda logo após `commons_load_ctx` para `hook`, `run`, `shell`, `up`
  - `cmd_run`: `container` → regra atual (compose quando há serviço e env local); `host` → `commons_deps_up` se o env resolvido é `COMMONS_ENV_LOCAL` ou `COMMONS_ENV_CHECK`, depois host; `native` → host
  - `cmd_hook`: o desvio para `run_in_compose` só acontece em `container`; em `host` sobe deps (env de check) e roda `run/<passo>` no host; `native` roda no host
  - `cmd_shell`: o caminho compose só em `container`; `host`/`native` caem no shell do host (`dbcheck.sh warn` + `$SHELL`)
  - `native`: antes do script, `DB_HOST`/`DB_PORT` recebem `DATABASE_HOST`/`DATABASE_PORT` do `.env` quando não vierem do ambiente, e roda `lib/dbcheck.sh warn`
- Modify `make/main.mk` → `export DEV_MODE` (junto de `ENV` e `CONFIRM`), para `make core.x DEV_MODE=host` chegar ao script
- Test `tests/run.sh` (tester): casos `t_mode_default_container`, `t_mode_from_dotenv`, `t_mode_cli_overrides_dotenv`, `t_mode_invalid_fails_before_docker`, `t_mode_host_runs_deps_up_then_host`, `t_mode_host_remote_env_no_deps`, `t_mode_host_hook_runs_on_host`, `t_mode_host_shell_on_host`, `t_mode_native_never_calls_docker`, `t_mode_native_dbcheck_warns`, `t_mode_host_aimode_runs` (ward fake em `FAKE_WARD_AIMODE=1`), `t_dotenv_get_parsing` (comentário, aspas, ausência); o fake `docker` registra os argumentos no `FAKE_LOG`
**Passos:** testes vermelhos → `lib/dotenv.sh` → `lib/mode.sh` → despacho em `bin/commons` → `main.mk` → verdes → commit `feat: choose host or container with DEV_MODE`
**Pronto para prod:** sem `DEV_MODE` o default `container` mantém run/hook/shell exatamente como hoje (casos `t_cr_*` e `t_hs_*` existentes seguem verdes sem mudança).
**Valida:** `shellcheck -S warning bin/* lib/*.sh tests/*.sh`; CI `unit-linux` e `unit-macos` verdes.

## PR 3 — `ENV` não local no container (branch: `feat/dev-mode-3`, base: `feat/dev-mode-2`)
**Entrega:** em `container`, qualquer `ENV` roda no container com o escopo daquele ambiente; a confirmação de restritos acontece no host antes do docker.
**Arquivos:**
- Modify `bin/commons` → `cmd_run` em `container` com serviço: sempre `run_in_compose` (remove a condição `COMMONS_CURRENT_ENV = COMMONS_ENV_LOCAL`); `run_in_compose` recebe o env default do chamador (`COMMONS_ENV_LOCAL` em `run`, `COMMONS_ENV_CHECK` em `hook`), chama `commons_resolve_env` + `commons_guard` antes do build e, quando o env resolvido não é `COMMONS_ENV_LOCAL` nem `COMMONS_ENV_CHECK` (ambientes que usam as deps do compose), acrescenta `--no-deps -e ENVIRONMENT=<env> -e WARD_CONTEXT=<escopo sem o prefixo do vault>`; nesses dois ambientes o argv fica idêntico ao de hoje
- Test `tests/run.sh` (tester): `t_cr_service_with_non_local_env_runs_on_host` vira `t_cr_service_with_non_local_env_runs_in_compose` (argv com `--no-deps`, `ENVIRONMENT=staging`, `WARD_CONTEXT=secrets.core.code.staging`); novos `t_cr_restricted_env_guard_before_docker` (sem CONFIRM e sem TTY falha e o log não tem `docker`), `t_cr_restricted_env_confirm_runs_in_compose`, `t_cr_local_env_keeps_deps` (env local sem `--no-deps` nem `-e WARD_CONTEXT`), `t_hs_check_env_keeps_deps` (hook `test` no container com argv idêntico ao de hoje)
**Passos:** testes vermelhos → mudança em `cmd_run`/`run_in_compose` → verdes → commit `feat: run non-local ENV inside the dev container`
**Pronto para prod:** muda só o caminho `ENV` não local com serviço no compose; env local é idêntico ao PR 2.
**Valida:** `shellcheck -S warning bin/* lib/*.sh tests/*.sh`; CI `unit-linux` e `unit-macos` verdes.

## PR 4 — `make up` por modo e docs (branch: `feat/dev-mode-4`, base: `feat/dev-mode-3`)
**Entrega:** `up` sobe deps + app em `container`, só deps em `host`, nada em `native`; README e contrato documentam o dev mode.
**Arquivos:**
- Modify `compose/module.yml` → `command: ["./run/start"]` no serviço `module` (o `docker compose run ... ./run/<x>` continua sobrescrevendo)
- Modify `bin/commons` → `cmd_up`: `container` = `docker compose up -d --wait` e, para cada módulo com serviço no compose e `run/start`, `commons build-image <m> dev` + `docker compose up -d --wait <m>`; `host` = só o primeiro `up`; `native` = mensagem `commons: DEV_MODE=native, nada a subir` e exit 0. `cmd_down` passa a `docker compose --profile '*' down --remove-orphans` para derrubar o app
- Modify `README.md` → seção nova "Dev mode" (tabela dos três modos, precedência, deps = serviços fora do profile `tools`, `ENV` × `DEV_MODE`) e reescrita do parágrafo de `commons run` (linha 107: remove "commons never starts services on its own" e "the dev container knows only the local environment"); bloco de exemplo do `.env`:
  ```
  # DEV_MODE: onde o app e as dependências rodam (default: container)
  #   container  app e dependências no docker
  #   host       app na máquina, dependências no docker (sobem sozinhas)
  #   native     app e dependências na máquina, nenhum docker
  # DEV_MODE=container
  ```
- Modify `docs/contract.md` → seção "Dev mode" com o vocabulário acima, a precedência (`DEV_MODE` do ambiente/linha do make > `.env` > `container`) e a regra "DEV_MODE decide onde, ENV decide quais segredos"; item 7 de "Resolution" cita o `--no-deps`/`WARD_CONTEXT` no container
- Test `tests/run.sh` (tester): `t_up_container_deps_and_app`, `t_up_container_skips_module_without_start`, `t_up_host_deps_only`, `t_up_native_noop`, `t_down_all_profiles`
**Passos:** testes vermelhos → `module.yml` → `cmd_up`/`cmd_down` → verdes → README e contrato → commit `feat: make up follows DEV_MODE`
**Pronto para prod:** em `host` o `up` é idêntico ao de hoje; o `command` novo só é usado por `up` explícito do módulo.
**Valida:** `shellcheck -S warning bin/* lib/*.sh tests/*.sh`; CI `unit-linux` e `unit-macos` verdes; `docker compose -f tests/fixtures/project/compose.yml --profile tools config` (ou o compose do example) mostra `command: ./run/start` no serviço do módulo.

Depois do merge da pilha, mover a tag `v1` para o merge do PR 4, conforme o processo de release do commons (como na spec `20261124120000_git_origin_setup_default_branch.md`).

## PR 5 — lunetamagica adota o dev mode (repo `brazza-tech/lunetamagica`, branch: `chore/commons-dev-mode`, base: `main`)
**Entrega:** submodule `.commons` no novo `v1` e `.env.example` com o bloco do `DEV_MODE`.
**Arquivos:**
- Modify `.commons` (ponteiro do submodule, hoje `07b731f`) → commit da tag `v1` (via `make commons.update`)
- Modify `.env.example` → bloco comentado do `DEV_MODE` (o mesmo do README) logo após `WEB_PORT`
- Modify `AGENTS.md` (seção "Development Commands") → uma linha: `DEV_MODE` no `.env` (`container|host|native`) decide onde `make core.*` roda e o que `make up` sobe
**Pronto para prod:** sem `DEV_MODE` no `.env`, tudo segue no container como hoje; o CI não tem `.env` e não muda.
**Valida:** `make help`; `make core.test.diff` (container); com `DEV_MODE=host`: `make up`, `make core.test.diff`, `make core.console` (`exit` no prompt); `make core.console DEV_MODE=container ENV=staging` abre o console de staging no container.

## SEQUENCE
1. PR 1 — keys sem ler valores
2. PR 2 — resolução do DEV_MODE (host/native)
3. PR 3 — ENV não local no container
4. PR 4 — make up por modo e docs
5. PR 5 — lunetamagica adota (após mover `v1`)
Merge in this order: PR 1 → PR 2 → PR 3 → PR 4 → mover `v1` → PR 5

# definition of done

- [x] Todo cenário de "acceptance criteria" foi validado (automatizado ou verificado com comando exato)
- [x] Testes automáticos passando — `shellcheck` local verde e CI do PR verde (`unit-linux`, `unit-macos`, examples); a suíte completa roda só no CI
- [x] Toda task do "how" executada
- [x] Documentação atualizada (README, `docs/contract.md`, `.env.example` e `AGENTS.md` do lunetamagica)
- [x] Staging: `staging: none` (commons é biblioteca; o lunetamagica não muda telas)
- [x] Cada PR da sequência validado isoladamente (build e testes verdes sem os PRs seguintes)
- [x] Último PR liga a funcionalidade e remove código temporário (não há flag nem código temporário a remover)
- [x] `t_mode_default_container` e os `t_cr_*`/`t_hs_*` existentes verdes sem mudança de asserção, exceto o renomeado no PR 3 (cenário "default sem DEV_MODE")
- [x] `t_mode_from_dotenv` e `t_dotenv_get_parsing` verdes (cenário "DEV_MODE do .env")
- [x] `t_mode_cli_overrides_dotenv` verde e `make core.console DEV_MODE=container` com `.env` em host vai ao container no lunetamagica (cenário "precedência")
- [x] `t_mode_invalid_fails_before_docker` verde (cenário "valor inválido")
- [x] `t_mode_host_runs_deps_up_then_host` verde (cenário "host sobe as dependências")
- [x] `t_mode_host_remote_env_no_deps` verde (cenário "host com ambiente remoto")
- [x] `t_mode_host_hook_runs_on_host` verde para lint, audit e test (cenário "hooks no host")
- [x] `t_mode_host_shell_on_host` verde (cenário "shell no host")
- [x] `t_mode_native_never_calls_docker` e `t_mode_native_dbcheck_warns` verdes (cenário "native")
- [x] `t_cr_service_with_non_local_env_runs_in_compose` verde (cenário "ENV não local no container")
- [x] `t_cr_restricted_env_guard_before_docker` e `t_cr_restricted_env_confirm_runs_in_compose` verdes (cenário "produção exige confirmação")
- [x] `t_cr_local_env_keeps_deps` e `t_hs_check_env_keeps_deps` verdes (env local e de check no container não mudam)
- [x] `t_up_container_deps_and_app`, `t_up_container_skips_module_without_start` e `t_down_all_profiles` verdes (cenário "make up no container")
- [x] `t_up_host_deps_only` verde (cenário "make up no host")
- [x] `t_up_native_noop` verde (cenário "make up no native")
- [x] `t_aimode_keys_lists_names` verde e `make core.keys` sob agente real no lunetamagica lista nomes (cenário "keys sob agente")
- [x] `t_mode_host_aimode_runs` verde e `make core.test.diff DEV_MODE=host` rodado por um agente no lunetamagica passa sem "modo de agente" (cenário "run e hook no host sob agente")
- [x] CI `unit-macos` e `unit-linux` verdes no PR 4 (cenário "macOS e Linux")
- [x] Tag `v1` contém o merge do PR 4 (`git rev-parse v1` = merge do PR 4 em `origin/main`)
- [x] Submodule `.commons` do lunetamagica no commit de `v1` e PR 5 mergeado com CI verde
- [x] Banner `FINISHED` impresso como última saída (`br4zz4:finish`, Step 7), só com todos os itens acima marcados

Evidências: PRs #17 #18 #19 #20 mergeados (CI `unit-linux` e `unit-macos` verdes em cada head; a `main` a786534 verde após re-executar o `unit-macos`, cancelado por falha de runner); `v1` = a786534; lunetamagica PR #504 mergeado (CI `check/pr` verde); `make core.keys` sob agente lista nomes; `make core.test.diff DEV_MODE=host` sobe as deps e roda no host sob agente; `DEV_MODE=local` falha com a mensagem; `make up DEV_MODE=native` imprime `nada a subir`; staging `/up` 200 (sem telas afetadas). Follow-up: brazza-tech/lunetamagica#503 (gcloud na imagem dev).

## documentation

- `br4zz4/commons`: `README.md` (seção "Dev mode", parágrafo de `commons run`), `docs/contract.md` (seção "Dev mode", "Resolution").
- `brazza-tech/lunetamagica`: `.env.example` (bloco `DEV_MODE`), `AGENTS.md` ("Development Commands").
