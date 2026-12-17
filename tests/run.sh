#!/bin/sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/.." && pwd -P)
BIN="$REPO/bin/commons"
MODPY="$REPO/lib/modules.py"
TMP=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$TMP"' EXIT INT TERM
ORIG_PATH="$PATH"

unset CI CI_CACHE_DIR DEV_MODE ENV ENVIRONMENT CONFIRM GITHUB_ACTIONS TAG FAKE_WARD_EMPTY FAKE_WARD_NOKEY FAKE_WARD_NOSCOPE FAKE_WARD_AIMODE FAKE_WARD_CATALOG_FAIL

N=0
PASSED=0
FAILED=0
CASE_OK=1
RC=0

setup() {
  N=$((N + 1))
  C="$TMP/case$N"
  mkdir -p "$C"
  cp -R "$HERE/fixtures/project" "$C/project"
  cp -R "$HERE/fixtures/fakebin" "$C/fakebin"
  P="$C/project"
  chmod +x "$C"/fakebin/*
  find "$P" \( -path '*/ci/checks/*.sh' -o -path '*/run/*' \) -type f -exec chmod +x {} +
  ln -s "$REPO" "$P/.commons"
  HOOK_OUT="$C/hook.out"
  FAKE_LOG="$C/fake.log"
  : >"$FAKE_LOG"
  PATH="$C/fakebin:$ORIG_PATH"
  export HOOK_OUT FAKE_LOG PATH
}

cm() {
  ( cd "$P" && env "$@" ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?
}

diag() {
  CASE_OK=0
  printf '# %s\n' "$*"
}

rc_ok() {
  [ "$RC" -eq 0 ] || diag "esperava exit 0, veio $RC; stderr: $(tr '\n' '|' <"$C/err")"
}

rc_fail() {
  [ "$RC" -ne 0 ] || diag "esperava exit != 0, veio 0"
}

err_has() {
  grep -qF -- "$1" "$C/err" || diag "stderr sem '$1'; stderr: $(tr '\n' '|' <"$C/err")"
}

out_has() {
  grep -qxF -- "$1" "$C/out" || diag "stdout sem a linha '$1'; stdout: $(tr '\n' '|' <"$C/out")"
}

hook_has() {
  grep -qxF -- "$1" "$HOOK_OUT" 2>/dev/null || diag "hook sem a linha '$1'; hook: $(tr '\n' '|' <"$HOOK_OUT" 2>/dev/null)"
}

hook_ran() {
  [ -e "$HOOK_OUT" ] || diag "hook não rodou"
}

hook_not_ran() {
  [ ! -e "$HOOK_OUT" ] || diag "hook rodou e não devia"
}

log_has() {
  grep -qF -- "$1" "$FAKE_LOG" || diag "log sem '$1'; log: $(tr '\n' '|' <"$FAKE_LOG")"
}

log_lacks() {
  ! grep -qF -- "$1" "$FAKE_LOG" || diag "log tem '$1' e não devia; log: $(tr '\n' '|' <"$FAKE_LOG")"
}

never_leaks() {
  if cat "$C/out" "$C/err" | grep -q sekret; then
    diag "valor de secret vazou na saída"
  fi
}

ctx_without() {
  grep -v "^$1=" "$P/commons.ctx" >"$P/commons.ctx.new" && mv "$P/commons.ctx.new" "$P/commons.ctx"
}

phys() {
  ( cd "$1" && pwd -P )
}

run_case() {
  name="$1"
  fn="$2"
  setup
  CASE_OK=1
  "$fn"
  if [ "$CASE_OK" -eq 1 ]; then
    PASSED=$((PASSED + 1))
    printf 'ok - %s\n' "$name"
  else
    FAILED=$((FAILED + 1))
    printf 'not ok - %s\n' "$name"
  fi
}

t_hook_code() {
  # arrange
  code="$P/modules/core/code"
  # act
  cm "$BIN" hook core test
  # assert
  rc_ok
  hook_has "MODULE=core"
  hook_has "ENVIRONMENT=check"
  hook_has "CI_CACHE_DIR=$code/.ci-cache"
  hook_has "PWD=$(phys "$code")"
  hook_has "TAG="
  log_has "ward exec demo:secrets.core.code.check"
}

t_hook_steps_code() {
  # arrange
  code="$P/modules/core/code"
  # act
  cm "$BIN" hook core lint
  rc_ok
  hook_has "PWD=$(phys "$code")"
  rm -f "$HOOK_OUT"
  cm "$BIN" hook core audit
  rc_ok
  hook_has "PWD=$(phys "$code")"
  rm -f "$HOOK_OUT"
  cm "$BIN" hook core build
  # assert
  rc_ok
  hook_has "PWD=$(phys "$code")"
  hook_has "ENVIRONMENT=remote"
}

t_hook_infra() {
  # arrange
  infra="$P/modules/core/infra"
  # act
  cm "$BIN" hook core validate
  # assert
  rc_ok
  hook_has "PWD=$(phys "$infra")"
  hook_has "CI_CACHE_DIR=$infra/.ci-cache"
  hook_has "ENVIRONMENT=check"
  log_has "demo:secrets.core.infra.check"
  log_lacks "secrets.core.code"
}

t_hook_infra_plan_remote() {
  # arrange
  infra="$P/modules/core/infra"
  # act
  cm "$BIN" hook core plan
  # assert
  rc_ok
  hook_has "PWD=$(phys "$infra")"
  hook_has "ENVIRONMENT=remote"
  log_has "demo:secrets.core.infra.remote"
}

t_env_remote() {
  # arrange
  # act
  cm ENV=remote "$BIN" hook core test
  # assert
  rc_ok
  hook_has "ENVIRONMENT=remote"
  log_has "demo:secrets.core.code.remote"
}

t_env_over_environment() {
  # arrange
  # act
  cm ENV=remote ENVIRONMENT=dev "$BIN" hook core test
  # assert
  rc_ok
  hook_has "ENVIRONMENT=remote"
}

t_environment_over_default() {
  # arrange
  # act
  cm ENVIRONMENT=dev "$BIN" hook core test
  # assert
  rc_ok
  hook_has "ENVIRONMENT=dev"
  log_has "demo:secrets.core.code.dev"
}

t_default_env() {
  # arrange
  # act
  cm "$BIN" hook core test
  # assert
  rc_ok
  hook_has "ENVIRONMENT=check"
}

t_env_not_leaked() {
  # arrange
  # act
  cm ENV=remote "$BIN" hook core test
  # assert
  rc_ok
  hook_has "ENV=unset"
}

t_shell_env_not_leaked() {
  # arrange
  code="$P/modules/core/code"
  # act
  cm ENV=remote SHELL="$C/fakebin/recshell" "$BIN" shell core
  # assert
  rc_ok
  hook_has "ENV=unset"
  hook_has "PWD=$(phys "$code")"
  log_has "demo:secrets.core.code.remote"
}

t_missing_key() {
  # arrange
  ctx_without COMMONS_ENV_LOCAL
  # act
  cm make --no-print-directory core.shell
  # assert
  rc_fail
  err_has "commons: commons.ctx sem COMMONS_ENV_LOCAL"
  hook_not_ran
}

t_missing_key_direct() {
  # arrange
  ctx_without COMMONS_ENV_LOCAL
  # act
  cm "$BIN" hook core test
  # assert
  rc_fail
  err_has "commons: commons.ctx sem COMMONS_ENV_LOCAL"
  hook_not_ran
}

t_env_invalid() {
  # arrange
  # act
  cm make --no-print-directory core.test ENV=zzz
  # assert
  rc_fail
  err_has "commons: ambiente zzz fora de COMMONS_ENVS"
  hook_not_ran
}

t_ctx_env_outside_envs() {
  # arrange
  ctx_without COMMONS_ENV_CHECK
  printf 'COMMONS_ENV_CHECK=zzz\n' >>"$P/commons.ctx"
  # act
  cm "$BIN" hook core test
  # assert
  rc_fail
  err_has "commons: ambiente zzz fora de COMMONS_ENVS"
  hook_not_ran
}

t_no_ward() {
  # arrange
  ctx_without COMMONS_VAULT
  ctx_without COMMONS_RESTRICTED_VAULT
  ctx_without COMMONS_RESTRICTED_ENVS
  printf '# COMMONS_VAULT=x\n' >>"$P/commons.ctx"
  # act
  cm "$BIN" hook core test
  # assert
  rc_ok
  hook_has "MODULE=core"
  log_lacks "ward"
}

t_empty_scope() {
  # arrange
  # act
  cm FAKE_WARD_EMPTY=1 "$BIN" hook core test
  # assert
  rc_ok
  err_has "commons: escopo demo:secrets.core.code.check vazio"
  hook_ran
  log_lacks "ward exec"
}

t_noscope_hook_warns() {
  # arrange
  # act
  cm FAKE_WARD_NOSCOPE=1 "$BIN" hook core lint
  # assert
  rc_ok
  err_has "commons: escopo "
  err_has " vazio"
  if grep -q "sem acesso ao vault" "$C/err"; then diag "tratou escopo ausente como falta de chave"; fi
  hook_ran
  log_lacks "ward exec"
}

t_noscope_keys_fails() {
  # arrange
  # act
  cm FAKE_WARD_NOSCOPE=1 "$BIN" keys core
  # assert
  rc_fail
  err_has "commons: escopo demo:secrets.core.code.remote vazio"
  if grep -q "sem acesso ao vault" "$C/err"; then diag "tratou escopo ausente como falta de chave"; fi
}

t_noscope_secrets_fails() {
  # arrange
  # act
  cm FAKE_WARD_NOSCOPE=1 "$BIN" secrets core
  # assert
  rc_fail
  err_has "commons: escopo demo:secrets.core.code.remote vazio"
  if grep -q "sem acesso ao vault" "$C/err"; then diag "tratou escopo ausente como falta de chave"; fi
  hook_not_ran
}

t_ward_context_exported() {
  # arrange
  # act
  cm "$BIN" hook core test
  # assert
  rc_ok
  hook_has "WARD_CONTEXT=secrets.core.code.check"
}

t_ward_context_preserved() {
  # arrange
  # act
  cm WARD_CONTEXT=custom.ctx "$BIN" hook core test
  # assert
  rc_ok
  hook_has "WARD_CONTEXT=custom.ctx"
}

t_ward_context_empty_scope() {
  # arrange
  # act
  cm FAKE_WARD_EMPTY=1 "$BIN" hook core test
  # assert
  rc_ok
  err_has "commons: escopo demo:secrets.core.code.check vazio"
  hook_has "WARD_CONTEXT=unset"
}

t_ward_context_restricted() {
  # arrange
  # act
  cm ENV=prod CONFIRM=demo "$BIN" hook core test
  # assert
  rc_ok
  hook_has "WARD_CONTEXT=secrets.core.code.prod"
}

t_no_restricted_key() {
  # arrange
  # act
  cm ENV=prod CONFIRM=demo FAKE_WARD_NOKEY=1 "$BIN" hook core test
  # assert
  rc_fail
  err_has "commons: sem acesso ao vault demo::restricted (falta a chave)"
  hook_not_ran
}

t_guard_without_confirm() {
  # arrange
  # act
  cm ENV=prod "$BIN" hook core test
  # assert
  rc_fail
  hook_not_ran
  log_lacks "ward exec"
}

t_guard_wrong_confirm() {
  # arrange
  # act
  cm ENV=prod CONFIRM=other "$BIN" hook core test
  # assert
  rc_fail
  hook_not_ran
}

t_guard_confirm() {
  # arrange
  # act
  cm ENV=prod CONFIRM=demo "$BIN" hook core test
  # assert
  rc_ok
  hook_has "ENVIRONMENT=prod"
  log_has "ward exec demo::restricted:secrets.core.code.prod"
}

t_guard_github_actions() {
  # arrange
  # act
  cm ENV=prod GITHUB_ACTIONS=true "$BIN" hook core test
  # assert
  rc_ok
  hook_has "ENVIRONMENT=prod"
  log_has "demo::restricted:secrets.core.code.prod"
}

t_guard_via_environment() {
  # arrange
  # act
  cm ENVIRONMENT=prod "$BIN" hook core test
  # assert
  rc_fail
  hook_not_ran
}

t_default_vault_outside_restricted() {
  # arrange
  # act
  cm ENV=remote "$BIN" hook core test
  # assert
  rc_ok
  log_has "ward exec demo:secrets.core.code.remote"
  log_lacks "restricted"
}

t_no_mise_toml() {
  # arrange
  rm "$P/modules/core/code/mise.toml"
  # act
  cm "$BIN" hook core test
  # assert
  rc_fail
  err_has "commons: $P/modules/core/code sem mise.toml"
  hook_not_ran
}

t_step_outside_vocabulary() {
  # arrange
  # act
  cm "$BIN" hook core deploy
  # assert
  rc_fail
  hook_not_ran
}

t_step_console_not_a_hook() {
  # arrange
  # act
  cm "$BIN" hook core console
  # assert
  rc_fail
  hook_not_ran
}

t_script_not_executable() {
  # arrange
  chmod -x "$P/modules/core/code/ci/checks/test.sh"
  # act
  cm "$BIN" hook core test
  # assert
  [ ! -x "$P/modules/core/code/ci/checks/test.sh" ] || diag "script ainda executável"
  rc_ok
  hook_has "MODULE=core"
}

t_keys_names_only() {
  # arrange
  # act
  cm "$BIN" keys core
  # assert
  rc_ok
  out_has "A"
  out_has "B"
  [ "$(wc -l <"$C/out" | tr -d ' ')" = "2" ] || diag "esperava 2 linhas, veio: $(tr '\n' '|' <"$C/out")"
  never_leaks
  log_has "demo:secrets.core.code.remote"
}

t_keys_via_make() {
  # arrange
  # act
  cm make --no-print-directory core.keys
  # assert
  rc_ok
  out_has "A"
  out_has "B"
  never_leaks
}

t_keys_empty_scope_fails() {
  # arrange
  # act
  cm FAKE_WARD_EMPTY=1 "$BIN" keys core
  # assert
  rc_fail
  err_has "commons: escopo demo:secrets.core.code.remote vazio"
}

t_keys_no_key_fails() {
  # arrange
  # act
  cm FAKE_WARD_NOKEY=1 "$BIN" keys core
  # assert
  rc_fail
  err_has "commons: sem acesso ao vault demo (falta a chave)"
  never_leaks
}

t_keys_catalog_fails_with_message() {
  # arrange
  # act
  cm FAKE_WARD_CATALOG_FAIL=1 "$BIN" keys core
  # assert
  rc_fail
  err_has "falhou ao listar as chaves de"
  err_has "incorrect identity"
  never_leaks
}

t_keys_dedupes_groups() {
  # arrange
  # act
  cm "FAKE_WARD_PAIRS=smtp.USER=sekret1\nsmtp.PASS=sekret2\nA=sekret3" "$BIN" keys core
  # assert
  rc_ok
  [ "$(sort "$C/out" | tr '\n' ' ')" = "A smtp " ] || diag "stdout inesperado: $(tr '\n' '|' <"$C/out")"
  never_leaks
}

t_keys_clean_names() {
  # arrange
  # act
  cm "$BIN" keys core
  # assert
  rc_ok
  if grep -q "$(printf '\033')" "$C/out"; then diag "stdout com ANSI"; fi
  if grep -qiE 'active|overrides|=' "$C/out"; then diag "stdout com legenda ou valor"; fi
  [ "$(sort "$C/out" | tr '\n' ' ')" = "A B " ] || diag "stdout inesperado: $(tr '\n' '|' <"$C/out")"
  never_leaks
}

t_secrets_value_with_equals_and_spaces() {
  # arrange
  # act
  cm "FAKE_WARD_PAIRS=A=sekret x=y z\nB=" "$BIN" secrets core
  # assert
  rc_fail
  err_has "commons: sem valor: B"
  hook_not_ran
  never_leaks
}

t_secrets_equals_value_ok() {
  # arrange
  # act
  cm "FAKE_WARD_PAIRS=A=sekret1=x y\nB=sekret2 = z" "$BIN" secrets core
  # assert
  rc_ok
  hook_has "ENVIRONMENT=remote"
  never_leaks
}

t_keys_restricted_guard() {
  # arrange
  # act
  cm ENV=prod "$BIN" keys core
  # assert
  rc_fail
  never_leaks
}

t_run_args() {
  # arrange
  code="$P/modules/core/code"
  # act
  cm "$BIN" run core console one two
  # assert
  rc_ok
  hook_has "ARGS=one two"
  hook_has "MODULE=core"
  hook_has "ENVIRONMENT=dev"
  hook_has "PWD=$(phys "$code")"
  hook_has "CI_CACHE_DIR=unset"
  log_has "demo:secrets.core.code.dev"
}

t_run_ci_cache_with_ci() {
  # arrange
  code="$P/modules/core/code"
  # act
  cm CI=1 "$BIN" run core console
  # assert
  rc_ok
  hook_has "CI_CACHE_DIR=$code/.ci-cache"
}

t_run_ci_cache_preserved() {
  # arrange
  # act
  cm CI=1 CI_CACHE_DIR=/x "$BIN" run core console
  # assert
  rc_ok
  hook_has "CI_CACHE_DIR=/x"
}

t_run_ci_cache_preserved_without_ci() {
  # arrange
  # act
  cm CI_CACHE_DIR=/x "$BIN" run core console
  # assert
  rc_ok
  hook_has "CI_CACHE_DIR=/x"
}

t_hook_ci_cache_preserved() {
  # arrange
  # act
  cm CI_CACHE_DIR=/x "$BIN" hook core test
  # assert
  rc_ok
  hook_has "CI_CACHE_DIR=/x"
}

t_run_env_remote() {
  # arrange
  # act
  cm ENV=remote "$BIN" run core console
  # assert
  rc_ok
  hook_has "ENVIRONMENT=remote"
  hook_has "ENV=unset"
  log_has "demo:secrets.core.code.remote"
}

t_run_restricted_guard() {
  # arrange
  # act
  cm ENV=prod "$BIN" run core console
  # assert
  rc_fail
  hook_not_ran
}

t_run_missing_script() {
  # arrange
  # act
  cm "$BIN" run core nope
  # assert
  rc_fail
  hook_not_ran
}

t_unknown_module() {
  # arrange
  # act
  cm "$BIN" hook nope test
  # assert
  rc_fail
  err_has "commons: módulo nope desconhecido"
  hook_not_ran
}

t_invalid_module_name() {
  # arrange
  # act
  cm "$BIN" hook Bad-Name test
  # assert
  rc_fail
  hook_not_ran
}

t_invalid_name_in_modules_json() {
  # arrange
  printf '{"modules":{"Bad-Name":{},"core":{}}}\n' >"$P/.github/modules.json"
  # act
  cm "$BIN" hook core test
  # assert
  rc_fail
  err_has "fora de [a-z][a-z0-9_]*"
  hook_not_ran
}

t_py_list() {
  # arrange
  # act
  cm python3 -I "$MODPY" "$P" list
  # assert
  rc_ok
  [ "$(tr '\n' ' ' <"$C/out")" = "core plain " ] || diag "list: $(tr '\n' '|' <"$C/out")"
}

t_py_dir_defaults() {
  # arrange
  # act
  cm python3 -I "$MODPY" "$P" dir core code
  # assert
  rc_ok
  out_has "modules/core/code"
  cm python3 -I "$MODPY" "$P" dir core infra
  rc_ok
  out_has "modules/core/infra"
}

t_py_dir_override() {
  # arrange
  # act
  cm python3 -I "$MODPY" "$P" dir plain code
  # assert
  rc_ok
  out_has "modules/plain/app"
  cm python3 -I "$MODPY" "$P" dir plain infra
  rc_ok
  out_has "modules/plain/infra"
}

t_py_dir_override_infra() {
  # arrange
  printf '{"modules":{"x":{"infra":{"dir":"ops/x"}}}}\n' >"$P/.github/modules.json"
  # act
  cm python3 -I "$MODPY" "$P" dir x infra
  # assert
  rc_ok
  out_has "ops/x"
}

t_py_services() {
  # arrange
  # act
  cm python3 -I "$MODPY" "$P" services core
  # assert
  rc_ok
  [ "$(tr '\n' ' ' <"$C/out")" = "postgres redis " ] || diag "services: $(tr '\n' '|' <"$C/out")"
  cm python3 -I "$MODPY" "$P" services plain
  rc_ok
  [ ! -s "$C/out" ] || diag "plain deveria não ter serviços: $(tr '\n' '|' <"$C/out")"
}

t_py_invalid_name() {
  # arrange
  printf '{"modules":{"Bad":{}}}\n' >"$P/.github/modules.json"
  # act
  cm python3 -I "$MODPY" "$P" list
  # assert
  rc_fail
  err_has "commons:"
}

t_py_invalid_name_digit_first() {
  # arrange
  printf '{"modules":{"1core":{}}}\n' >"$P/.github/modules.json"
  # act
  cm python3 -I "$MODPY" "$P" list
  # assert
  rc_fail
}

t_py_invalid_json() {
  # arrange
  printf '{ nope' >"$P/.github/modules.json"
  # act
  cm python3 -I "$MODPY" "$P" list
  # assert
  rc_fail
  err_has "commons:"
}

t_py_missing_file() {
  # arrange
  rm "$P/.github/modules.json"
  # act
  cm python3 -I "$MODPY" "$P" list
  # assert
  rc_fail
  err_has "commons:"
}

t_py_unknown_module() {
  # arrange
  # act
  cm python3 -I "$MODPY" "$P" dir nope code
  # assert
  rc_fail
  err_has "commons: módulo nope desconhecido"
}

t_make_hook_args_env() {
  # arrange
  code="$P/modules/core/code"
  # act
  cm make --no-print-directory core.test ENV=remote ARGS=x
  # assert
  rc_ok
  hook_has "ARGS=x"
  hook_has "ENVIRONMENT=remote"
  hook_has "MODULE=core"
  hook_has "PWD=$(phys "$code")"
  hook_has "ENV=unset"
}

t_make_run_console() {
  # arrange
  # act
  cm make --no-print-directory core.console
  # assert
  rc_ok
  hook_has "MODULE=core"
  hook_has "ENVIRONMENT=dev"
}

t_make_run_args() {
  # arrange
  # act
  cm make --no-print-directory core.console ARGS="a b"
  # assert
  rc_ok
  hook_has "ARGS=a b"
}

t_make_plain_override_dir() {
  # arrange
  app="$P/modules/plain/app"
  # act
  cm make --no-print-directory plain.test
  # assert
  rc_ok
  hook_has "MODULE=plain"
  hook_has "PWD=$(phys "$app")"
  hook_has "CI_CACHE_DIR=$app/.ci-cache"
}

t_make_infra_step() {
  # arrange
  infra="$P/modules/core/infra"
  # act
  cm make --no-print-directory core.validate
  # assert
  rc_ok
  hook_has "PWD=$(phys "$infra")"
}

t_make_restricted_guard() {
  # arrange
  # act
  cm make --no-print-directory core.console ENV=prod
  # assert
  rc_fail
  hook_not_ran
}

t_make_restricted_confirm() {
  # arrange
  # act
  cm make --no-print-directory core.console ENV=prod CONFIRM=demo
  # assert
  rc_ok
  hook_has "ENVIRONMENT=prod"
  log_has "ward exec demo::restricted:secrets.core.code.prod"
}

t_make_reserved_run_not_a_target() {
  # arrange
  printf '#!/bin/sh\nprintf "RUN_LINT\\n" >"$HOOK_OUT"\n' >"$P/modules/core/code/run/lint"
  chmod +x "$P/modules/core/code/run/lint"
  # act
  cm make --no-print-directory core.lint
  # assert
  rc_ok
  hook_has "RUN_LINT"
  ! grep -qi "overriding\|ignoring" "$C/err" || diag "regra de make duplicada: $(tr '\n' '|' <"$C/err")"
}

install_psql() {
  cat >"$C/fakebin/psql" <<'EOF'
#!/bin/sh
{
  printf 'PSQL_ARGS=%s\n' "$*"
  printf 'PWD=%s\n' "$(pwd -P)"
} >"$HOOK_OUT"
EOF
  chmod +x "$C/fakebin/psql"
}

hide_psql() {
  shadow="$C/shadow"
  mkdir -p "$shadow"
  new_path="$C/fakebin"
  old_ifs="$IFS"
  IFS=:
  for dir in $ORIG_PATH; do
    if [ -x "$dir/psql" ]; then
      for entry in "$dir"/*; do
        [ "$(basename "$entry")" = psql ] && continue
        ln -sf "$entry" "$shadow/$(basename "$entry")" 2>/dev/null
      done
      case ":$new_path:" in
        *":$shadow:"*) ;;
        *) new_path="$new_path:$shadow" ;;
      esac
    else
      new_path="$new_path:$dir"
    fi
  done
  IFS="$old_ifs"
  PATH="$new_path"
  export PATH
}

t_db_without_url() {
  # arrange
  install_psql
  # act
  cm "$BIN" db core
  # assert
  rc_fail
  err_has "commons: sem DATABASE_URL"
  hook_not_ran
}

t_db_calls_psql() {
  # arrange
  install_psql
  code="$P/modules/core/code"
  # act
  cm DATABASE_URL=postgres://u@h/db "$BIN" db core
  # assert
  rc_ok
  hook_has "PSQL_ARGS=postgres://u@h/db"
  hook_has "PWD=$(phys "$code")"
  log_has "ward exec demo:secrets.core.code.dev"
}

t_db_without_psql() {
  # arrange
  hide_psql
  # act
  cm DATABASE_URL=postgres://u@h/db "$BIN" db core
  # assert
  rc_fail
  err_has "psql"
  hook_not_ran
}

t_db_via_make() {
  # arrange
  install_psql
  # act
  cm DATABASE_URL=postgres://u@h/db make --no-print-directory core.db
  # assert
  rc_ok
  hook_has "PSQL_ARGS=postgres://u@h/db"
}

t_db_unresolvable_host_fails() {
  # arrange
  install_psql
  # act
  cm DB_HOST=nohost.invalid "$BIN" db core
  # assert
  rc_fail
  err_has "o host nohost.invalid não resolve"
  err_has "localhost"
  hook_not_ran
}

t_shell_unresolvable_host_warns() {
  # arrange
  # act
  cm DB_HOST=nohost.invalid SHELL="$C/fakebin/recshell" "$BIN" shell core
  # assert
  rc_ok
  err_has "commons: aviso: o host nohost.invalid não resolve"
  hook_ran
}

t_shell_resolvable_host_silent() {
  # arrange
  # act
  cm DB_HOST=localhost SHELL="$C/fakebin/recshell" "$BIN" shell core
  # assert
  rc_ok
  if grep -q "aviso" "$C/err"; then diag "avisou com host válido"; fi
  hook_ran
}

t_db_host_skipped_with_database_url() {
  # arrange
  install_psql
  # act
  cm DB_HOST=nohost.invalid DATABASE_URL=postgres://u@h/db "$BIN" db core
  # assert
  rc_ok
  hook_has "PSQL_ARGS=postgres://u@h/db"
}

t_remote_runs_hook() {
  # arrange
  infra="$P/modules/core/infra"
  # act
  cm "$BIN" remote core one two
  # assert
  rc_ok
  hook_has "HOOK=remote.sh"
  hook_has "MODULE=core"
  hook_has "ENVIRONMENT=remote"
  hook_has "PWD=$(phys "$infra")"
  hook_has "ARGS=one two"
  hook_has "A=sekret1"
  hook_has "I=sekret3"
  hook_has "COMMONS_SECRET_KEYS=A B"
  log_has "ward exec demo:secrets.core.code.remote demo:secrets.core.infra.remote"
}

install_recint() {
  cat >"$C/fakebin/recint" <<'EOF'
#!/bin/sh
printf 'INTERP=recint\n' >"$HOOK_OUT"
EOF
  chmod +x "$C/fakebin/recint"
}

t_remote_executable_hook_uses_shebang() {
  # arrange
  install_recint
  printf '#!/usr/bin/env recint\n' >"$P/modules/core/infra/ops/remote.sh"
  chmod +x "$P/modules/core/infra/ops/remote.sh"
  # act
  cm "$BIN" remote core
  # assert
  rc_ok
  hook_has "INTERP=recint"
}

t_secrets_executable_hook_uses_shebang() {
  # arrange
  install_recint
  printf '#!/usr/bin/env recint\n' >"$P/modules/core/infra/ops/secrets.sh"
  chmod +x "$P/modules/core/infra/ops/secrets.sh"
  # act
  cm "$BIN" secrets core
  # assert
  rc_ok
  hook_has "INTERP=recint"
}

t_remote_non_executable_hook_runs_with_sh() {
  # arrange
  chmod -x "$P/modules/core/infra/ops/remote.sh"
  # act
  cm "$BIN" remote core
  # assert
  [ ! -x "$P/modules/core/infra/ops/remote.sh" ] || diag "hook ainda executável"
  rc_ok
  hook_has "HOOK=remote.sh"
}

t_secrets_non_executable_hook_runs_with_sh() {
  # arrange
  chmod -x "$P/modules/core/infra/ops/secrets.sh"
  # act
  cm "$BIN" secrets core
  # assert
  [ ! -x "$P/modules/core/infra/ops/secrets.sh" ] || diag "hook ainda executável"
  rc_ok
  hook_has "HOOK=secrets.sh"
}

t_aimode_hook_runs() {
  # arrange
  # act
  cm FAKE_WARD_AIMODE=1 "$BIN" hook core test
  # assert
  rc_ok
  hook_ran
  log_has "ward exec demo:secrets.core.code.check"
  never_leaks
}

t_aimode_keys_lists_names() {
  # arrange
  # act
  cm FAKE_WARD_AIMODE=1 "$BIN" keys core
  # assert
  rc_ok
  out_has "A"
  out_has "B"
  [ "$(sort "$C/out" | tr '\n' ' ')" = "A B " ] || diag "stdout inesperado: $(tr '\n' '|' <"$C/out")"
  never_leaks
  log_lacks "secrets --json"
}

t_aimode_secrets_fails() {
  # arrange
  # act
  cm FAKE_WARD_AIMODE=1 "$BIN" secrets core
  # assert
  rc_fail
  err_has "ele roda em modo de agente (rode fora do agente)"
  hook_not_ran
  never_leaks
}

t_aimode_remote_runs() {
  # arrange
  # act
  cm FAKE_WARD_AIMODE=1 "$BIN" remote core
  # assert
  rc_ok
  hook_ran
  never_leaks
}

t_nokey_is_not_empty_scope() {
  # arrange
  # act
  cm FAKE_WARD_NOKEY=1 "$BIN" hook core test
  # assert
  rc_fail
  err_has "commons: sem acesso ao vault demo (falta a chave)"
  if grep -q "vazio" "$C/err"; then diag "tratou falta de chave como escopo vazio"; fi
  hook_not_ran
}

t_remote_missing_hook() {
  # arrange
  rm "$P/modules/core/infra/ops/remote.sh"
  # act
  cm "$BIN" remote core
  # assert
  rc_fail
  err_has "commons: core sem modules/core/infra/ops/remote.sh"
  hook_not_ran
}

t_remote_collision() {
  # arrange
  # act
  cm FAKE_WARD_PAIRS=A=sekret1 FAKE_WARD_INFRA=A=sekret9 "$BIN" remote core
  # assert
  rc_fail
  err_has "A existe em demo:secrets.core.code.remote e demo:secrets.core.infra.remote"
  hook_not_ran
  log_lacks "ward exec"
  never_leaks
}

t_remote_restricted_guard() {
  # arrange
  # act
  cm ENV=prod "$BIN" remote core
  # assert
  rc_fail
  hook_not_ran
}

t_remote_via_make() {
  # arrange
  # act
  cm make --no-print-directory core.remote ARGS=x
  # assert
  rc_ok
  hook_has "HOOK=remote.sh"
  hook_has "ARGS=x"
}

t_secrets_green() {
  # arrange
  infra="$P/modules/core/infra"
  # act
  cm "$BIN" secrets core
  # assert
  rc_ok
  hook_has "HOOK=secrets.sh"
  hook_has "COMMONS_SECRET_KEYS=A B"
  hook_has "PWD=$(phys "$infra")"
  hook_has "ENVIRONMENT=remote"
  log_has "demo:secrets.core.code.remote"
}

t_secrets_env_override() {
  # arrange
  # act
  cm ENV=check "$BIN" secrets core
  # assert
  rc_ok
  hook_has "ENVIRONMENT=check"
  log_has "demo:secrets.core.code.check"
}

t_secrets_empty_value() {
  # arrange
  # act
  cm "FAKE_WARD_PAIRS=A=sekret1\nB=\nC=CHANGE_ME\nD=sekret4" "$BIN" secrets core
  # assert
  rc_fail
  err_has "commons: sem valor: B C"
  hook_not_ran
  never_leaks
}

t_secrets_change_me_only() {
  # arrange
  # act
  cm "FAKE_WARD_PAIRS=A=sekret1\nB=CHANGE_ME" "$BIN" secrets core
  # assert
  rc_fail
  err_has "commons: sem valor: B"
  hook_not_ran
  never_leaks
}

t_secrets_empty_scope() {
  # arrange
  # act
  cm FAKE_WARD_EMPTY=1 "$BIN" secrets core
  # assert
  rc_fail
  err_has "escopo demo:secrets.core.code.remote vazio"
  hook_not_ran
}

t_secrets_no_key() {
  # arrange
  # act
  cm FAKE_WARD_NOKEY=1 "$BIN" secrets core
  # assert
  rc_fail
  err_has "sem acesso ao vault demo"
  hook_not_ran
  never_leaks
}

t_secrets_missing_hook() {
  # arrange
  rm "$P/modules/core/infra/ops/secrets.sh"
  # act
  cm "$BIN" secrets core
  # assert
  rc_fail
  err_has "commons: core sem modules/core/infra/ops/secrets.sh"
  hook_not_ran
}

t_secrets_collision() {
  # arrange
  # act
  cm FAKE_WARD_PAIRS=A=sekret1 FAKE_WARD_INFRA=A=sekret9 "$BIN" secrets core
  # assert
  rc_fail
  err_has "A existe em"
  hook_not_ran
  never_leaks
}

t_secrets_restricted_guard() {
  # arrange
  # act
  cm ENV=prod "$BIN" secrets core
  # assert
  rc_fail
  hook_not_ran
  never_leaks
}

t_secrets_via_make() {
  # arrange
  # act
  cm make --no-print-directory core.secrets
  # assert
  rc_ok
  hook_has "HOOK=secrets.sh"
  hook_has "COMMONS_SECRET_KEYS=A B"
}

t_secrets_no_leak_on_any_failure() {
  # arrange
  # act
  cm "FAKE_WARD_PAIRS=A=sekret1\nB=" "$BIN" secrets core
  # assert
  rc_fail
  never_leaks
  cm FAKE_WARD_PAIRS=A=sekret1 FAKE_WARD_INFRA=A=sekret2 "$BIN" secrets core
  rc_fail
  never_leaks
  cm FAKE_WARD_PAIRS=A=sekret1 FAKE_WARD_INFRA=A=sekret2 "$BIN" remote core
  rc_fail
  never_leaks
  cm FAKE_WARD_NOKEY=1 "$BIN" secrets core
  rc_fail
  never_leaks
}

t_conform_green() {
  # arrange
  # act
  cm "$BIN" conform
  # assert
  rc_ok
  err_has "conform ok"
}

t_conform_green_via_make() {
  # arrange
  # act
  cm make --no-print-directory conform
  # assert
  rc_ok
}

t_conform_red_via_make() {
  # arrange
  ctx_without COMMONS_REF
  # act
  cm make --no-print-directory conform
  # assert
  rc_fail
  err_has "commons.ctx"
  err_has "COMMONS_REF"
}

t_conform_no_ctx() {
  # arrange
  rm "$P/commons.ctx"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has "commons.ctx"
}

t_conform_ctx_missing_key() {
  # arrange
  ctx_without COMMONS_PROJECT
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has "commons.ctx"
  err_has "COMMONS_PROJECT"
}

t_conform_ctx_each_required_key() {
  # arrange
  original=$(cat "$P/commons.ctx")
  for key in COMMONS_PROJECT COMMONS_ENVS COMMONS_ENV_LOCAL COMMONS_ENV_CHECK COMMONS_ENV_REMOTE COMMONS_REF; do
    printf '%s\n' "$original" >"$P/commons.ctx"
    ctx_without "$key"
    # act
    cm "$BIN" conform
    # assert
    rc_fail
    err_has "$key"
  done
}

t_conform_ctx_env_outside_envs() {
  # arrange
  sed -e 's/^COMMONS_ENV_LOCAL=.*/COMMONS_ENV_LOCAL=nope/' "$P/commons.ctx" >"$P/commons.ctx.new" && mv "$P/commons.ctx.new" "$P/commons.ctx"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has "commons.ctx"
  err_has "nope"
}

t_conform_modules_missing() {
  # arrange
  rm "$P/.github/modules.json"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has ".github/modules.json"
}

t_conform_modules_invalid() {
  # arrange
  printf '{ nope' >"$P/.github/modules.json"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has ".github/modules.json"
}

t_conform_modules_invalid_name() {
  # arrange
  printf '{"modules":{"Bad":{}}}\n' >"$P/.github/modules.json"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has ".github/modules.json"
  err_has "Bad"
}

t_conform_reserved_run_names() {
  # arrange
  for name in build validate plan shell db keys remote secrets; do
    printf '#!/bin/sh\n' >"$P/modules/core/code/run/$name"
    # act
    cm "$BIN" conform
    # assert
    rc_fail
    err_has "modules/core/code/run/$name"
    rm -f "$P/modules/core/code/run/$name"
  done
}

t_conform_reserved_run_in_override_dir() {
  # arrange
  mkdir -p "$P/modules/plain/app/run"
  printf '#!/bin/sh\n' >"$P/modules/plain/app/run/build"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has "modules/plain/app/run/build"
}

t_conform_ops_outside_vocabulary() {
  # arrange
  printf '#!/bin/sh\n' >"$P/modules/core/infra/ops/deploy.sh"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has "modules/core/infra/ops/deploy.sh"
}

t_conform_compose_missing_fragment() {
  # arrange
  printf 'include:\n  - .commons/compose/x.yml\n' >"$P/compose.yml"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has "compose.yml"
  err_has ".commons/compose/x.yml"
}

t_conform_compose_existing_fragment() {
  # arrange
  rm "$P/.commons"
  mkdir -p "$P/.commons/compose"
  : >"$P/.commons/compose/x.yml"
  printf 'include:\n  - .commons/compose/x.yml\n' >"$P/compose.yml"
  # act
  cm "$BIN" conform
  # assert
  rc_ok
}

t_conform_compose_absent_is_green() {
  # arrange
  rm -f "$P/compose.yml"
  # act
  cm "$BIN" conform
  # assert
  rc_ok
}

t_conform_multiple_violations() {
  # arrange
  ctx_without COMMONS_REF
  printf '#!/bin/sh\n' >"$P/modules/core/code/run/build"
  printf '#!/bin/sh\n' >"$P/modules/core/infra/ops/deploy.sh"
  printf 'include:\n  - .commons/compose/x.yml\n' >"$P/compose.yml"
  # act
  cm "$BIN" conform
  # assert
  rc_fail
  err_has "COMMONS_REF"
  err_has "modules/core/code/run/build"
  err_has "modules/core/infra/ops/deploy.sh"
  err_has ".commons/compose/x.yml"
}

run_case "hook: cwd no dir code, MODULE, ENVIRONMENT=check, CI_CACHE_DIR, TAG vazio" t_hook_code
run_case "hook: lint, audit e build rodam no dir code (build usa o env remote)" t_hook_steps_code
run_case "hook infra: validate lê o escopo infra" t_hook_infra
run_case "hook infra: plan usa o env remote e o escopo infra" t_hook_infra_plan_remote
run_case "ENV=remote muda o ambiente e o escopo" t_env_remote
run_case "precedência: ENV vence ENVIRONMENT" t_env_over_environment
run_case "precedência: ENVIRONMENT vence o default" t_environment_over_default
run_case "precedência: sem nada vale o default do comando" t_default_env
run_case "ENV não vaza ao hook" t_env_not_leaked
run_case "ENV não vaza ao shell" t_shell_env_not_leaked
run_case "chave faltando no ctx via make core.shell" t_missing_key
run_case "chave faltando no ctx via bin" t_missing_key_direct
run_case "make core.test ENV=zzz: ambiente fora de COMMONS_ENVS" t_env_invalid
run_case "COMMONS_ENV_* fora de COMMONS_ENVS" t_ctx_env_outside_envs
run_case "sem ward: # COMMONS_VAULT=x não chama ward" t_no_ward
run_case "escopo vazio: avisa e segue sem ward exec" t_empty_scope
run_case "escopo inexistente no ward: hook avisa vazio e segue" t_noscope_hook_warns
run_case "escopo inexistente no ward: keys falha como escopo vazio" t_noscope_keys_fails
run_case "escopo inexistente no ward: secrets falha como escopo vazio" t_noscope_secrets_fails
run_case "WARD_CONTEXT: lado code exporta o escopo sem o vault" t_ward_context_exported
run_case "WARD_CONTEXT: valor do chamador é preservado" t_ward_context_preserved
run_case "WARD_CONTEXT: escopo code vazio não define" t_ward_context_empty_scope
run_case "WARD_CONTEXT: ambiente restrito sem o prefixo do vault" t_ward_context_restricted
run_case "sem chave do vault restricted" t_no_restricted_key
run_case "guarda: ENV=prod sem TTY e sem CONFIRM falha sem rodar" t_guard_without_confirm
run_case "guarda: CONFIRM errado falha" t_guard_wrong_confirm
run_case "guarda: CONFIRM=demo roda com o vault restricted" t_guard_confirm
run_case "guarda: GITHUB_ACTIONS=true dispensa a confirmação" t_guard_github_actions
run_case "guarda: ENVIRONMENT=prod também é guardado" t_guard_via_environment
run_case "vault default fora dos ambientes restritos" t_default_vault_outside_restricted
run_case "mise sem mise.toml falha citando o dir" t_no_mise_toml
run_case "step fora do vocabulário é rejeitado" t_step_outside_vocabulary
run_case "console não é step de hook" t_step_console_not_a_hook
run_case "script não executável roda via sh" t_script_not_executable
run_case "keys imprime só os nomes, nunca os valores" t_keys_names_only
run_case "keys via make core.keys" t_keys_via_make
run_case "keys falha com escopo vazio" t_keys_empty_scope_fails
run_case "keys falha sem a chave do vault" t_keys_no_key_fails
run_case "keys: nomes limpos sem ANSI nem legenda" t_keys_clean_names
run_case "keys falha com mensagem quando o catalog falha" t_keys_catalog_fails_with_message
run_case "keys deduplica subgrupos" t_keys_dedupes_groups
run_case "secrets: valor com = e espaços não quebra a detecção" t_secrets_value_with_equals_and_spaces
run_case "secrets: valores com = e espaços passam" t_secrets_equals_value_ok
run_case "keys respeita a guarda de ambiente restrito" t_keys_restricted_guard
run_case "run core console passa args e variáveis de paridade" t_run_args
run_case "run com CI recebe CI_CACHE_DIR do módulo" t_run_ci_cache_with_ci
run_case "run com CI preserva CI_CACHE_DIR existente" t_run_ci_cache_preserved
run_case "run sem CI preserva CI_CACHE_DIR existente" t_run_ci_cache_preserved_without_ci
run_case "hook de ci/checks preserva CI_CACHE_DIR existente" t_hook_ci_cache_preserved
run_case "run usa ENV=remote quando pedido" t_run_env_remote
run_case "run respeita a guarda de ambiente restrito" t_run_restricted_guard
run_case "run de script inexistente falha" t_run_missing_script
run_case "módulo desconhecido falha" t_unknown_module
run_case "nome de módulo inválido na linha de comando falha" t_invalid_module_name
run_case "nome de módulo inválido no modules.json falha" t_invalid_name_in_modules_json
run_case "modules.py list" t_py_list
run_case "modules.py dir com defaults" t_py_dir_defaults
run_case "modules.py dir com override de code.dir" t_py_dir_override
run_case "modules.py dir com override de infra.dir" t_py_dir_override_infra
run_case "modules.py services" t_py_services
run_case "modules.py nome inválido" t_py_invalid_name
run_case "modules.py nome começando com dígito" t_py_invalid_name_digit_first
run_case "modules.py JSON inválido" t_py_invalid_json
run_case "modules.py sem modules.json" t_py_missing_file
run_case "modules.py módulo desconhecido" t_py_unknown_module
run_case "make core.test ENV=remote ARGS=x" t_make_hook_args_env
run_case "make core.console" t_make_run_console
run_case "make core.console ARGS com espaço" t_make_run_args
run_case "make plain.test usa o code.dir customizado" t_make_plain_override_dir
run_case "make core.validate roda no dir infra" t_make_infra_step
run_case "make core.console ENV=prod sem CONFIRM falha" t_make_restricted_guard
run_case "make core.console ENV=prod CONFIRM=demo roda" t_make_restricted_confirm
run_case "make: run/lint não duplica o target core.lint" t_make_reserved_run_not_a_target
run_case "db: sem DATABASE_URL falha" t_db_without_url
run_case "db: chama psql com DATABASE_URL no dir code" t_db_calls_psql
run_case "db: sem psql falha" t_db_without_psql
run_case "make core.db" t_db_via_make
run_case "db: host irresolúvel falha" t_db_unresolvable_host_fails
run_case "shell: host irresolúvel avisa e abre" t_shell_unresolvable_host_warns
run_case "shell: host ok sem aviso" t_shell_resolvable_host_silent
run_case "db: DATABASE_URL pula diagnóstico" t_db_host_skipped_with_database_url
run_case "remote: roda ops/remote.sh no dir infra com env dos dois escopos e ARGS" t_remote_runs_hook
run_case "remote: hook ausente falha citando o caminho" t_remote_missing_hook
run_case "remote: colisão entre escopos code e infra falha sem rodar o hook" t_remote_collision
run_case "remote respeita a guarda de ambiente restrito" t_remote_restricted_guard
run_case "make core.remote ARGS=x" t_remote_via_make
run_case "remote: hook executável com shebang próprio roda direto" t_remote_executable_hook_uses_shebang
run_case "secrets: hook executável com shebang próprio roda direto" t_secrets_executable_hook_uses_shebang
run_case "remote: hook não executável roda via sh" t_remote_non_executable_hook_runs_with_sh
run_case "secrets: hook não executável roda via sh" t_secrets_non_executable_hook_runs_with_sh
run_case "modo de agente: hook roda sem expor valores" t_aimode_hook_runs
run_case "modo de agente: keys lista só os nomes" t_aimode_keys_lists_names
run_case "modo de agente: secrets falha sem rodar o hook" t_aimode_secrets_fails
run_case "modo de agente: remote roda sem expor valores" t_aimode_remote_runs
run_case "sem chave do vault não vira escopo vazio" t_nokey_is_not_empty_scope
run_case "secrets: caso verde exporta COMMONS_SECRET_KEYS e roda o hook" t_secrets_green
run_case "secrets: ENV=check sobrescreve o default remote" t_secrets_env_override
run_case "secrets: valor vazio e CHANGE_ME listam só os nomes" t_secrets_empty_value
run_case "secrets: só CHANGE_ME" t_secrets_change_me_only
run_case "secrets: escopo vazio falha" t_secrets_empty_scope
run_case "secrets: sem chave do vault falha" t_secrets_no_key
run_case "secrets: hook ausente falha" t_secrets_missing_hook
run_case "secrets: colisão entre escopos falha" t_secrets_collision
run_case "secrets respeita a guarda de ambiente restrito" t_secrets_restricted_guard
run_case "make core.secrets" t_secrets_via_make
run_case "secrets/remote: nenhum valor vaza em qualquer falha" t_secrets_no_leak_on_any_failure
run_case "conform: verde no fixture" t_conform_green
run_case "make conform: verde" t_conform_green_via_make
run_case "make conform: vermelho" t_conform_red_via_make
run_case "conform: sem commons.ctx" t_conform_no_ctx
run_case "conform: ctx sem chave obrigatória" t_conform_ctx_missing_key
run_case "conform: cada chave obrigatória do ctx" t_conform_ctx_each_required_key
run_case "conform: ENV_* fora de ENVS" t_conform_ctx_env_outside_envs
run_case "conform: modules.json ausente" t_conform_modules_missing
run_case "conform: modules.json inválido" t_conform_modules_invalid
run_case "conform: nome de módulo inválido" t_conform_modules_invalid_name
t_conform_run_step_names_allowed() {
  # arrange
  for name in lint audit test; do
    printf '#!/bin/sh\n' >"$P/modules/core/code/run/$name"
  done
  # act
  cm "$BIN" conform
  # assert
  rc_ok
}

run_case "conform: run/ com nomes reservados" t_conform_reserved_run_names
run_case "conform: run/lint, run/audit e run/test são permitidos" t_conform_run_step_names_allowed
run_case "conform: run/ reservado em code.dir customizado" t_conform_reserved_run_in_override_dir
run_case "conform: ops fora do vocabulário" t_conform_ops_outside_vocabulary
run_case "conform: compose com fragment inexistente" t_conform_compose_missing_fragment
run_case "conform: compose com fragment existente" t_conform_compose_existing_fragment
run_case "conform: sem compose.yml é verde" t_conform_compose_absent_is_green
run_case "conform: múltiplas violações juntas" t_conform_multiple_violations

have_docker() {
  command -v docker >/dev/null 2>&1 && PATH="$ORIG_PATH" docker compose version >/dev/null 2>&1
}

have_daemon() {
  have_docker && PATH="$ORIG_PATH" docker info >/dev/null 2>&1
}

install_docker() {
  cat >"$C/fakebin/docker" <<'SH'
#!/bin/sh
if [ "$1" = compose ] && [ "$2" = version ]; then
  printf '%s\n' "${FAKE_COMPOSE_VERSION-2.27.0}"
  exit 0
fi
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
printf 'COMPOSE_PROJECT_NAME=%s\n' "${COMPOSE_PROJECT_NAME-unset}" >>"$FAKE_LOG"
SH
  chmod +x "$C/fakebin/docker"
}

frag() {
  printf '%s/compose/%s.yml' "$REPO" "$1"
}

frag_has() {
  grep -qF -- "$2" "$(frag "$1")" || diag "$1.yml sem '$2'"
}

frag_lacks() {
  ! grep -qiF -- "$2" "$(frag "$1")" || diag "$1.yml tem '$2' e não devia"
}

t_compose_config_valid() {
  # arrange
  if ! have_docker; then printf 'ok - skip: sem docker compose\n'; return; fi
  # act
  for f in database cache mail; do
    PATH="$ORIG_PATH" DATABASE_PORT=5432 DATABASE_USERNAME=postgres DATABASE_PASSWORD=postgres CACHE_PORT=6379 MAIL_PORT=8025 SMTP_PORT=1025 \
      docker compose -f "$(frag "$f")" config -q >"$C/out" 2>"$C/err"
    RC=$?
    # assert
    [ "$RC" -eq 0 ] || diag "$f.yml inválido: $(tr '\n' '|' <"$C/err")"
  done
}

compose_without() {
  PATH="$ORIG_PATH" DATABASE_PORT=5432 DATABASE_USERNAME=postgres DATABASE_PASSWORD=postgres CACHE_PORT=6379 MAIL_PORT=8025 SMTP_PORT=1025 \
    env -u "$2" docker compose -f "$(frag "$1")" config -q >"$C/out" 2>"$C/err"
  RC=$?
}

t_compose_requires_env() {
  # arrange
  if ! have_docker; then printf 'ok - skip: sem docker compose\n'; return; fi
  for pair in database:DATABASE_PORT database:DATABASE_USERNAME database:DATABASE_PASSWORD cache:CACHE_PORT mail:MAIL_PORT mail:SMTP_PORT; do
    # act
    compose_without "${pair%%:*}" "${pair#*:}"
    # assert
    [ "$RC" -ne 0 ] || diag "${pair%%:*}.yml sem ${pair#*:} deveria falhar"
    grep -qF "set ${pair#*:} in .env" "$C/err" || diag "${pair%%:*}.yml sem ${pair#*:}: mensagem ausente: $(tr '\n' '|' <"$C/err")"
  done
}

t_compose_database_contract() {
  # arrange
  # act
  # assert
  frag_has database "image: postgres:16-alpine"
  frag_has database "POSTGRES_USER: \${DATABASE_USERNAME:?set DATABASE_USERNAME in .env}"
  frag_has database "POSTGRES_PASSWORD: \${DATABASE_PASSWORD:?set DATABASE_PASSWORD in .env}"
  frag_has database "\"\${DATABASE_PORT}:\${DATABASE_PORT}\""
  frag_has database "command: [\"postgres\", \"-p\", \"\${DATABASE_PORT:?set DATABASE_PORT in .env}\"]"
  frag_lacks database "COMMONS_DB_PORT"
  frag_has database "database_data:/var/lib/postgresql/data"
  frag_has database "healthcheck:"
  frag_has database "pg_isready"
  frag_has database "  database:"
}

t_compose_cache_contract() {
  # arrange
  # act
  # assert
  frag_has cache "image: redis:7-alpine"
  frag_has cache "command: [\"redis-server\", \"--port\", \"\${CACHE_PORT:?set CACHE_PORT in .env}\"]"
  frag_has cache "\"\${CACHE_PORT}:\${CACHE_PORT}\""
  frag_has cache "REDISCLI_PORT: \${CACHE_PORT}"
  frag_lacks cache "COMMONS_CACHE_PORT"
  frag_has cache "healthcheck:"
  frag_has cache "redis-cli"
  frag_has cache "  cache:"
}

t_compose_mail_contract() {
  # arrange
  # act
  # assert
  frag_has mail "image: axllent/mailpit:v1"
  frag_has mail "MP_UI_BIND_ADDR: 0.0.0.0:\${MAIL_PORT:?set MAIL_PORT in .env}"
  frag_has mail "MP_SMTP_BIND_ADDR: 0.0.0.0:\${SMTP_PORT:?set SMTP_PORT in .env}"
  frag_has mail "\"\${MAIL_PORT}:\${MAIL_PORT}\""
  frag_has mail "\"\${SMTP_PORT}:\${SMTP_PORT}\""
  frag_lacks mail "COMMONS_MAIL_PORT"
  frag_lacks mail "COMMONS_SMTP_PORT"
  frag_has mail "healthcheck:"
  frag_has mail "  mail:"
}

t_compose_fragments_are_generic() {
  # arrange
  # act
  # assert
  for f in database cache mail; do
    frag_lacks "$f" "DATABASE_URL"
    frag_lacks "$f" "demo"
    ! grep -q '^name:' "$(frag "$f")" || diag "$f.yml tem 'name:' de projeto e não devia"
    frag_lacks "$f" "production"
    frag_lacks "$f" "staging"
    frag_lacks "$f" "development"
    frag_lacks "$f" "COMMONS_PROJECT"
  done
}

t_up_runs_compose_up_wait() {
  # arrange
  install_docker
  # act
  cm "$BIN" up
  # assert
  rc_ok
  log_has "docker compose up -d --wait"
  log_has "COMPOSE_PROJECT_NAME=demo"
}

t_down_without_volumes() {
  # arrange
  install_docker
  # act
  cm "$BIN" down
  # assert
  rc_ok
  log_has "docker compose --profile * down --remove-orphans"
  log_lacks " -v"
  log_lacks "--volumes"
  log_has "COMPOSE_PROJECT_NAME=demo"
}

t_logs_follows() {
  # arrange
  install_docker
  # act
  cm "$BIN" logs
  # assert
  rc_ok
  log_has "docker compose logs -f"
  log_has "COMPOSE_PROJECT_NAME=demo"
}

t_up_forwards_args() {
  # arrange
  install_docker
  # act
  cm "$BIN" up database
  # assert
  rc_ok
  log_has "docker compose up -d --wait database"
}

t_compose_old_version_fails() {
  # arrange
  install_docker
  for sub in up down logs; do
    # act
    cm FAKE_COMPOSE_VERSION=2.19.0 "$BIN" "$sub"
    # assert
    rc_fail
    err_has "commons: docker compose >= 2.20"
    log_lacks "docker compose $sub"
  done
}

t_compose_v1_version_fails() {
  # arrange
  install_docker
  # act
  cm FAKE_COMPOSE_VERSION=1.29.2 "$BIN" up
  # assert
  rc_fail
  err_has "commons: docker compose >= 2.20"
}

t_compose_min_version_ok() {
  # arrange
  install_docker
  # act
  cm FAKE_COMPOSE_VERSION=2.20.0 "$BIN" up
  # assert
  rc_ok
  log_has "docker compose up -d --wait"
}

t_compose_without_docker_fails() {
  # arrange
  mkdir "$C/emptybin"
  for t in sh env dirname cat grep tr sed awk python3 git uname mktemp; do
    src=$(PATH="$ORIG_PATH" command -v "$t") && ln -s "$src" "$C/emptybin/$t"
  done
  # act
  ( cd "$P" && PATH="$C/emptybin" "$BIN" up ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?
  # assert
  rc_fail
  err_has "commons: docker compose >= 2.20"
}

t_make_up() {
  # arrange
  install_docker
  # act
  cm make --no-print-directory up
  # assert
  rc_ok
  log_has "docker compose up -d --wait"
  log_has "COMPOSE_PROJECT_NAME=demo"
}

t_make_down() {
  # arrange
  install_docker
  # act
  cm make --no-print-directory down
  # assert
  rc_ok
  log_has "docker compose --profile * down --remove-orphans"
  log_lacks "--volumes"
}

t_make_logs() {
  # arrange
  install_docker
  # act
  cm make --no-print-directory logs
  # assert
  rc_ok
  log_has "docker compose logs -f"
}

mk_init_project() {
  I="$C/initproj"
  mkdir -p "$I/.commons"
  ( cd "$I" && git init -q . )
  cp -R "$REPO/bin" "$REPO/lib" "$REPO/make" "$REPO/compose" "$REPO/commons.ctx.example" "$I/.commons/"
}

init_run() {
  ( cd "$I" && env "$@" ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?
}

init_modules() {
  mkdir -p "$I/.github"
  cp "$HERE/fixtures/project/.github/modules.json" "$I/.github/modules.json"
}

init_sum() {
  ( cd "$I" && find . -path ./.commons -prune -o -path ./.git -prune -o -type f -print | LC_ALL=C sort | while read -r f; do cksum "$f"; done )
}

file_has() {
  grep -qxF -- "$2" "$1" || diag "$1 sem a linha '$2'; conteúdo: $(tr '\n' '|' <"$1")"
}

t_init_creates_files() {
  # arrange
  mk_init_project
  init_modules
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  file_has "$I/Makefile" "include .commons/make/main.mk"
  cmp -s "$I/commons.ctx" "$I/.commons/commons.ctx.example" || diag "commons.ctx difere do example"
  file_has "$I/compose.yml" "include:"
  file_has "$I/compose.yml" "  - .commons/compose/database.yml"
  file_has "$I/compose.yml" "  - .commons/compose/cache.yml"
  file_has "$I/compose.yml" "#  - .commons/compose/mail.yml"
  file_has "$I/.gitignore" ".ci-cache/"
}

t_init_runs_conform_and_lists_missing() {
  # arrange
  mk_init_project
  init_modules
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  [ -s "$C/err" ] || [ -s "$C/out" ] || diag "init não listou o que falta"
  grep -q "commons.ctx" "$C/out" "$C/err" || diag "saída não cita commons.ctx"
}

t_init_second_run_changes_nothing() {
  # arrange
  mk_init_project
  init_modules
  init_run .commons/bin/init
  init_sum >"$C/before"
  # act
  init_run .commons/bin/init
  init_sum >"$C/after"
  # assert
  rc_ok
  cmp -s "$C/before" "$C/after" || diag "segunda execução alterou arquivos"
  [ -s "$C/before" ] || diag "nenhum arquivo criado"
  [ "$(grep -cx '.ci-cache/' "$I/.gitignore")" -eq 1 ] || diag ".ci-cache/ duplicado"
}

t_init_second_run_changes_nothing_with_user_files() {
  # arrange
  mk_init_project
  init_modules
  printf 'node_modules/\n' >"$I/.gitignore"
  init_run .commons/bin/init
  init_sum >"$C/before"
  # act
  init_run .commons/bin/init
  init_sum >"$C/after"
  # assert
  rc_ok
  cmp -s "$C/before" "$C/after" || diag "segunda execução alterou arquivos"
  file_has "$I/.gitignore" "node_modules/"
}

t_init_existing_makefile_untouched() {
  # arrange
  mk_init_project
  init_modules
  printf 'all:\n\t@echo hi\n' >"$I/Makefile"
  cksum "$I/Makefile" >"$C/before"
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  cksum "$I/Makefile" >"$C/after"
  cmp -s "$C/before" "$C/after" || diag "Makefile alterado"
  err_has "Makefile sem 'include .commons/make/main.mk'"
}

t_init_existing_makefile_with_include_no_warning() {
  # arrange
  mk_init_project
  init_modules
  printf 'include .commons/make/main.mk\nall:\n\t@echo hi\n' >"$I/Makefile"
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  ! grep -qF "Makefile sem" "$C/err" || diag "avisou com include presente"
}

t_init_without_modules_json() {
  # arrange
  mk_init_project
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  file_has "$I/compose.yml" "services: {}"
}

t_init_without_services() {
  # arrange
  mk_init_project
  mkdir -p "$I/.github"
  printf '{"modules":{"core":{}}}\n' >"$I/.github/modules.json"
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  file_has "$I/compose.yml" "services: {}"
}

t_init_only_postgres() {
  # arrange
  mk_init_project
  mkdir -p "$I/.github"
  printf '{"modules":{"core":{"services":["postgres"]}}}\n' >"$I/.github/modules.json"
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  file_has "$I/compose.yml" "  - .commons/compose/database.yml"
  ! grep -qx "  - .commons/compose/cache.yml" "$I/compose.yml" || diag "cache incluído sem redis"
}

t_init_existing_compose_untouched() {
  # arrange
  mk_init_project
  init_modules
  printf 'services:\n  app:\n    image: x\n' >"$I/compose.yml"
  cksum "$I/compose.yml" >"$C/before"
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  cksum "$I/compose.yml" >"$C/after"
  cmp -s "$C/before" "$C/after" || diag "compose.yml alterado"
}

t_init_existing_ctx_untouched() {
  # arrange
  mk_init_project
  init_modules
  printf 'COMMONS_PROJECT=mine\n' >"$I/commons.ctx"
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  file_has "$I/commons.ctx" "COMMONS_PROJECT=mine"
}

t_init_outside_project_root_fails() {
  # arrange
  mk_init_project
  rm -rf "$I/.git"
  mkdir -p "$C/outer"
  ( cd "$C/outer" && git init -q . )
  mv "$I" "$C/outer/inner"
  I="$C/outer/inner"
  # act
  ( cd "$I" && .commons/bin/init ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?
  # assert
  rc_ok
  [ -f "$C/outer/Makefile" ] || diag "esperava Makefile na raiz do repo git"
}

t_init_under_symlink() {
  # arrange
  mk_init_project
  init_modules
  mv "$I" "$C/realproj"
  ln -s "$C/realproj" "$C/linkproj"
  I="$C/linkproj"
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  [ -f "$C/realproj/Makefile" ] || diag "Makefile não criado na raiz real"
  [ -f "$C/realproj/commons.ctx" ] || diag "commons.ctx não criado"
  file_has "$C/realproj/.gitignore" ".ci-cache/"
}

t_init_gitignore_without_trailing_newline() {
  # arrange
  mk_init_project
  init_modules
  printf 'node_modules/' >"$I/.gitignore"
  # act
  init_run .commons/bin/init
  # assert
  rc_ok
  file_has "$I/.gitignore" "node_modules/"
  file_has "$I/.gitignore" ".ci-cache/"
  [ "$(wc -l <"$I/.gitignore" | tr -d ' ')" = "2" ] || diag "esperava 2 linhas: $(tr '\n' '|' <"$I/.gitignore")"
}

t_init_generated_compose_is_valid() {
  # arrange
  if ! have_docker; then printf 'ok - skip: sem docker compose\n'; return; fi
  mk_init_project
  init_modules
  init_run .commons/bin/init
  # act
  ( cd "$I" && PATH="$ORIG_PATH" DATABASE_PORT=5432 DATABASE_USERNAME=postgres DATABASE_PASSWORD=postgres CACHE_PORT=6379 MAIL_PORT=8025 SMTP_PORT=1025 docker compose config -q ) >"$C/out" 2>"$C/err"
  RC=$?
  # assert
  rc_ok
}

t_compose_real_up_down_keeps_volume() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem daemon docker\n'; return; fi
  port=$(python3 -I -c 'import socket
a=socket.socket(); a.bind(("127.0.0.1",0)); b=socket.socket(); b.bind(("127.0.0.1",0))
print(a.getsockname()[1], b.getsockname()[1])')
  cport=${port% *}
  dport=${port#* }
  mk_init_project
  init_modules
  printf 'COMMONS_PROJECT=c3test%s\nCOMMONS_ENVS=dev,check,remote\nCOMMONS_ENV_LOCAL=dev\nCOMMONS_ENV_CHECK=check\nCOMMONS_ENV_REMOTE=remote\nCOMMONS_REF=v1\n' "$$" >"$I/commons.ctx"
  printf 'include:\n  - .commons/compose/database.yml\n  - .commons/compose/cache.yml\n' >"$I/compose.yml"
  proj="c3test$$"
  PATH="$ORIG_PATH"
  # act
  dbuser="u$$"
  dbpass="p$$"
  init_run CACHE_PORT="$cport" DATABASE_PORT="$dport" DATABASE_USERNAME="$dbuser" DATABASE_PASSWORD="$dbpass" .commons/bin/commons up
  up_rc=$RC
  ( cd "$I" && CACHE_PORT="$cport" DATABASE_PORT="$dport" DATABASE_USERNAME="$dbuser" DATABASE_PASSWORD="$dbpass" \
    docker compose -p "$proj" -f compose.yml exec -T database sh -c 'printf "%s\n" "$POSTGRES_USER" "$POSTGRES_PASSWORD" "$PGPORT"; pg_isready -U "$POSTGRES_USER" -p "$PGPORT"' ) >"$C/db_env" 2>&1
  ready_rc=$?
  docker volume ls -q --filter "name=${proj}_database_data" >"$C/vol_up" 2>/dev/null
  init_run CACHE_PORT="$cport" DATABASE_PORT="$dport" DATABASE_USERNAME="$dbuser" DATABASE_PASSWORD="$dbpass" .commons/bin/commons down
  down_rc=$RC
  docker volume ls -q --filter "name=${proj}_database_data" >"$C/vol_down" 2>/dev/null
  docker volume rm "${proj}_database_data" >/dev/null 2>&1
  PATH="$C/fakebin:$ORIG_PATH"
  # assert
  [ "$up_rc" -eq 0 ] || diag "up falhou rc=$up_rc"
  [ "$down_rc" -eq 0 ] || diag "down falhou rc=$down_rc"
  [ "$ready_rc" -eq 0 ] || diag "pg_isready falhou rc=$ready_rc: $(tr '\n' '|' <"$C/db_env")"
  [ "$(sed -n 1p "$C/db_env")" = "$dbuser" ] || diag "POSTGRES_USER não veio do .env: $(tr '\n' '|' <"$C/db_env")"
  [ "$(sed -n 2p "$C/db_env")" = "$dbpass" ] || diag "POSTGRES_PASSWORD não veio do .env"
  [ "$(sed -n 3p "$C/db_env")" = "$dport" ] || diag "PGPORT não veio do .env: $(tr '\n' '|' <"$C/db_env")"
  grep -q "accepting connections" "$C/db_env" || diag "pg_isready sem accepting connections"
  grep -qx "${proj}_database_data" "$C/vol_up" || diag "volume não existia após up"
  grep -qx "${proj}_database_data" "$C/vol_down" || diag "down removeu o volume database_data"
}

mk_gh_project() {
  GR="$C/remote.git"
  br="${GH_DEFAULT_BRANCH-main}"
  git init -q --bare -b "$br" "$GR"
  ( cd "$P" && git init -q -b "$br" . && git remote add origin "$GR" )
  if [ "${1-}" = workflow ]; then
    mkdir -p "$P/.github/workflows"
    printf 'name: %s\non: pull_request\n' "${2-check/pr}" >"$P/.github/workflows/pr.yml"
    ( cd "$P" && git add .github/workflows/pr.yml )
  else
    printf 'x\n' >"$P/readme.txt"
    ( cd "$P" && git add readme.txt )
  fi
  ( cd "$P" && git -c user.name=t -c user.email=t@t commit -q -m init && git push -q origin "$br" && git fetch -q origin )
}

gh_ctx() {
  printf '%s\n' "$@" >>"$P/commons.ctx"
}

stdin_has() {
  grep -qF -- "$1" "$FAKE_LOG.stdin" 2>/dev/null || diag "stdin do gh sem '$1'; stdin: $(tr '\n' '|' <"$FAKE_LOG.stdin" 2>/dev/null)"
}

stdin_lacks() {
  ! grep -qF -- "$1" "$FAKE_LOG.stdin" 2>/dev/null || diag "stdin do gh tem '$1' e não devia"
}

gh_count() {
  grep -cF -- "$1" "$FAKE_LOG" || true
}

t_gh_secrets_set() {
  # arrange
  printf 'sekret-token\n' >"$P/token.key"
  printf 'sekret-other\n' >"$P/other.key"
  gh_ctx "COMMONS_GITHUB_SECRETS=TOKEN:token.key,OTHER:other.key"
  # act
  cm "$BIN" git-origin-setup
  # assert
  rc_ok
  log_has "gh secret set TOKEN -R demo/repo"
  log_has "gh secret set OTHER -R demo/repo"
  stdin_has "secret set TOKEN -R demo/repo	sekret-token"
  stdin_has "secret set OTHER -R demo/repo	sekret-other"
  never_leaks
}

t_gh_secrets_missing_file() {
  # arrange
  printf 'sekret-other\n' >"$P/other.key"
  gh_ctx "COMMONS_GITHUB_SECRETS=GONE:gone.key,OTHER:other.key"
  # act
  cm "$BIN" git-origin-setup
  # assert
  rc_ok
  err_has "secret GONE pulado"
  log_lacks "gh secret set GONE"
  log_has "gh secret set OTHER -R demo/repo"
  never_leaks
}

t_gh_without_secrets_var() {
  # arrange
  # act
  cm "$BIN" git-origin-setup
  # assert
  rc_ok
  log_lacks "gh secret set"
}

t_gh_merge_patch() {
  # arrange
  # act
  cm "$BIN" git-origin-setup
  # assert
  rc_ok
  log_has "gh api -X PATCH repos/demo/repo"
  log_has "allow_merge_commit=true"
  log_has "allow_squash_merge=false"
  log_has "allow_rebase_merge=false"
  log_has "delete_branch_on_merge=true"
}

t_gh_ruleset_deferred() {
  # arrange
  mk_gh_project
  gh_ctx "COMMONS_REQUIRED_CHECK=check/pr"
  # act
  cm "$BIN" git-origin-setup
  # assert
  rc_ok
  err_has "ruleset adiado: nenhum workflow em main declara check/pr"
  log_lacks "-X POST"
  log_lacks "-X PUT"
  log_lacks "/rulesets"
}

t_gh_ruleset_created() {
  # arrange
  mk_gh_project workflow
  gh_ctx "COMMONS_REQUIRED_CHECK=check/pr"
  # act
  cm "$BIN" git-origin-setup
  # assert
  rc_ok
  log_has "gh api -X POST repos/demo/repo/rulesets --input -"
  log_lacks "-X PUT"
  stdin_has '"name":"commons-default-branch"'
  stdin_has '"context":"check/pr"'
  stdin_has '"integration_id":15368'
  stdin_has '"strict_required_status_checks_policy":true'
}

t_gh_ruleset_idempotent() {
  # arrange
  mk_gh_project workflow
  gh_ctx "COMMONS_REQUIRED_CHECK=check/pr"
  # act
  cm "$BIN" git-origin-setup
  rc_ok
  cm GH_RULESET_ID=7 "$BIN" git-origin-setup
  # assert
  rc_ok
  log_has "gh api -X PUT repos/demo/repo/rulesets/7 --input -"
  [ "$(gh_count '-X POST')" -eq 1 ] || diag "ruleset duplicado: $(gh_count '-X POST') POSTs"
  stdin_has "-X PUT repos/demo/repo/rulesets/7 --input -	{"
}

t_gh_ruleset_existing_put_only() {
  # arrange
  mk_gh_project workflow
  gh_ctx "COMMONS_REQUIRED_CHECK=check/pr"
  # act
  cm GH_RULESET_ID=42 "$BIN" git-origin-setup
  # assert
  rc_ok
  log_has "gh api -X PUT repos/demo/repo/rulesets/42 --input -"
  log_lacks "-X POST"
}

t_gh_ruleset_partial_name_deferred() {
  # arrange
  mk_gh_project workflow check/pr-x
  gh_ctx "COMMONS_REQUIRED_CHECK=check/pr"
  # act
  cm "$BIN" git-origin-setup
  # assert
  rc_ok
  err_has "ruleset adiado: nenhum workflow em main declara check/pr"
  log_lacks "-X POST"
  log_lacks "-X PUT"
  log_lacks "/rulesets"
}

t_gh_ruleset_duplicate_ids() {
  # arrange
  mk_gh_project workflow
  gh_ctx "COMMONS_REQUIRED_CHECK=check/pr"
  ids=$(printf '7\n8')
  # act
  cm "GH_RULESET_ID=$ids" "$BIN" git-origin-setup
  # assert
  rc_ok
  log_has "gh api -X PUT repos/demo/repo/rulesets/7 --input -"
  log_lacks "-X POST"
}

t_gh_no_required_check() {
  # arrange
  mk_gh_project workflow
  # act
  cm GH_RULESET_ID=7 "$BIN" git-origin-setup
  # assert
  rc_ok
  log_lacks "/rulesets"
  log_lacks "-X POST"
  log_lacks "-X PUT"
  log_has "gh api -X PATCH repos/demo/repo"
}

t_gh_default_branch_via_api() {
  # arrange
  mk_gh_project workflow
  gh_ctx "COMMONS_REQUIRED_CHECK=check/pr"
  # act
  cm "$BIN" git-origin-setup
  # assert
  rc_ok
  log_has "gh api repos/demo/repo --jq .default_branch"
  log_lacks "repo view -R"
  log_has "gh api -X POST repos/demo/repo/rulesets --input -"
}

t_gh_default_branch_custom() {
  # arrange
  GH_DEFAULT_BRANCH=trunk
  export GH_DEFAULT_BRANCH
  mk_gh_project workflow
  gh_ctx "COMMONS_REQUIRED_CHECK=check/pr"
  # act
  cm "$BIN" git-origin-setup
  # assert
  unset GH_DEFAULT_BRANCH
  rc_ok
  git -C "$P" cat-file -e origin/trunk:.github/workflows/pr.yml || diag "workflow fora de origin/trunk"
  log_has "gh api repos/demo/repo --jq .default_branch"
  log_has "gh api -X POST repos/demo/repo/rulesets --input -"
}

t_gh_make_target() {
  # arrange
  printf 'sekret-token\n' >"$P/token.key"
  gh_ctx "COMMONS_GITHUB_SECRETS=TOKEN:token.key"
  # act
  cm make --no-print-directory git.origin.setup
  # assert
  rc_ok
  log_has "gh secret set TOKEN -R demo/repo"
  log_has "gh api -X PATCH repos/demo/repo"
  never_leaks
}

mk_commons_clone() {
  CO="$C/commons-origin.git"
  CW="$C/commons-work"
  CL="$C/commons-clone"
  git init -q --bare -b main "$CO"
  git init -q -b main "$CW"
  mkdir -p "$CW/bin"
  cp -R "$REPO/bin" "$REPO/lib" "$REPO/make" "$REPO/compose" "$REPO/commons.ctx.example" "$CW/"
  ( cd "$CW" && git remote add origin "$CO" && git add . \
    && git -c user.name=t -c user.email=t@t commit -q -m one && git push -q origin main )
  git clone -q "$CO" "$CL"
  printf 'two\n' >"$CW/two.txt"
  ( cd "$CW" && git add two.txt && git -c user.name=t -c user.email=t@t commit -q -m two \
    && git tag v1 && git push -q origin main && git push -q origin v1 )
  git -C "$CL" rev-parse -q --verify refs/tags/v1 >/dev/null 2>&1 && diag "clone já tinha a tag v1"
  git -C "$CL" -c user.name=t -c user.email=t@t reset -q --hard HEAD~0
}

update_head_on_tag() {
  head=$(git -C "$CL" rev-parse HEAD)
  tag=$(git -C "$CL" rev-parse -q --verify 'refs/tags/v1^{commit}' 2>/dev/null)
  [ -n "$tag" ] || diag "clone sem a tag v1 após update"
  [ "$head" = "$tag" ] || diag "HEAD $head não está na tag v1 ($tag)"
}

t_update_bin() {
  # arrange
  mk_commons_clone
  # act
  cm "$CL/bin/commons" update
  # assert
  rc_ok
  update_head_on_tag
}

t_update_make() {
  # arrange
  mk_commons_clone
  rm "$P/.commons"
  ln -s "$CL" "$P/.commons"
  # act
  cm make --no-print-directory commons.update
  # assert
  rc_ok
  update_head_on_tag
}

t_update_uses_ctx_ref() {
  # arrange
  mk_commons_clone
  ( cd "$CW" && git tag v2 HEAD~1 && git push -q origin v2 )
  ctx_without COMMONS_REF
  printf 'COMMONS_REF=v2\n' >>"$P/commons.ctx"
  # act
  cm "$CL/bin/commons" update
  # assert
  rc_ok
  [ "$(git -C "$CL" rev-parse HEAD)" = "$(git -C "$CW" rev-parse 'v2^{commit}')" ] || diag "HEAD não está em v2"
}

t_update_moved_tag() {
  # arrange
  mk_commons_clone
  cm "$CL/bin/commons" update
  printf 'three\n' >"$CW/three.txt"
  ( cd "$CW" && git add three.txt && git -c user.name=t -c user.email=t@t commit -q -m three \
    && git tag -f v1 && git push -q origin main && git push -q -f origin v1 )
  # act
  cm "$CL/bin/commons" update
  # assert
  rc_ok
  [ "$(git -C "$CL" rev-parse HEAD)" = "$(git -C "$CW" rev-parse 'v1^{commit}')" ] || diag "HEAD não está na nova v1"
}

t_help_lists_everything() {
  # arrange
  printf 'deploy: ## deploys the thing\n\t@true\n' >>"$P/Makefile"
  mkdir -p "$P/.project/make"
  printf 'extra: ## extra target\n\t@true\n' >"$P/.project/make/extra.mk"
  # act
  cm "$BIN" help
  # assert
  rc_ok
  grep -qF "<m>.lint" "$C/out" || diag "help sem o comando <m>.lint"
  grep -qF "up|down|logs" "$C/out" || diag "help sem up|down|logs"
  grep -qF "git.origin.setup" "$C/out" || diag "help sem git.origin.setup"
  grep -qF "commons.update" "$C/out" || diag "help sem commons.update"
  out_has "module core"
  out_has "module plain"
  out_has "  core.console"
  out_has "project"
  out_has "deploy  deploys the thing"
  out_has "extra  extra target"
}

t_help_without_ctx() {
  # arrange
  rm "$P/commons.ctx"
  # act
  cm "$BIN" help
  # assert
  rc_ok
  grep -qF "git.origin.setup" "$C/out" || diag "help sem git.origin.setup"
  out_has "module core"
}

t_help_empty_dir_without_ctx() {
  # arrange
  mkdir -p "$C/empty"
  # act
  ( cd "$C/empty" && "$BIN" help ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?
  # assert
  rc_ok
  grep -qF "commands (make):" "$C/out" || diag "help sem cabeçalho"
}

t_help_flags() {
  # arrange
  # act
  cm "$BIN" --help
  # assert
  rc_ok
  grep -qF "commands (make):" "$C/out" || diag "--help sem cabeçalho"
}

t_make_default_goal_help() {
  # arrange
  # act
  cm make --no-print-directory
  # assert
  rc_ok
  grep -qF "commands (make):" "$C/out" || diag "make sem alvo não rodou help"
  out_has "  core.console"
}

t_make_help_target() {
  # arrange
  # act
  cm make --no-print-directory help
  # assert
  rc_ok
  out_has "module core"
}

run_case "compose: cada fragment passa em config -q" t_compose_config_valid
run_case "compose: fragments exigem portas e credenciais no .env" t_compose_requires_env
run_case "compose: database.yml conforme a tabela" t_compose_database_contract
run_case "compose: cache.yml conforme a tabela" t_compose_cache_contract
run_case "compose: mail.yml conforme a tabela" t_compose_mail_contract
run_case "compose: fragments sem projeto, ambiente nem DATABASE_URL" t_compose_fragments_are_generic
run_case "up: compose up -d --wait com COMPOSE_PROJECT_NAME" t_up_runs_compose_up_wait
run_case "down: --remove-orphans sem volumes" t_down_without_volumes
run_case "logs: compose logs -f" t_logs_follows
run_case "up: repassa argumentos" t_up_forwards_args
run_case "compose < 2.20 falha em up/down/logs" t_compose_old_version_fails
run_case "compose 1.x falha" t_compose_v1_version_fails
run_case "compose 2.20.0 é aceito" t_compose_min_version_ok
run_case "up sem docker falha com a mensagem de versão" t_compose_without_docker_fails
run_case "make up" t_make_up
run_case "make down" t_make_down
run_case "make logs" t_make_logs
run_case "init: cria Makefile, ctx, compose.yml e .gitignore" t_init_creates_files
run_case "init: roda conform e lista o que falta sem falhar" t_init_runs_conform_and_lists_missing
run_case "init: segunda execução não altera nenhum arquivo" t_init_second_run_changes_nothing
run_case "init: segunda execução preserva .gitignore existente" t_init_second_run_changes_nothing_with_user_files
run_case "init: Makefile próprio sem include fica intocado e avisa" t_init_existing_makefile_untouched
run_case "init: Makefile com include não avisa" t_init_existing_makefile_with_include_no_warning
run_case "init: sem modules.json gera services vazio" t_init_without_modules_json
run_case "init: módulos sem services geram services vazio" t_init_without_services
run_case "init: só postgres inclui só database" t_init_only_postgres
run_case "init: compose.yml existente intocado" t_init_existing_compose_untouched
run_case "init: commons.ctx existente intocado" t_init_existing_ctx_untouched
run_case "init: usa a raiz git quando commons está em subdiretório" t_init_outside_project_root_fails
run_case "init: projeto sob symlink" t_init_under_symlink
run_case "init: .gitignore sem newline final" t_init_gitignore_without_trailing_newline
run_case "init: compose.yml gerado é válido" t_init_generated_compose_is_valid
run_case "compose real: down mantém o volume database_data" t_compose_real_up_down_keeps_volume
run_case "git.origin.setup: gh secret set por par com a chave no stdin" t_gh_secrets_set
run_case "git.origin.setup: arquivo de secret ausente avisa e segue" t_gh_secrets_missing_file
run_case "git.origin.setup: sem COMMONS_GITHUB_SECRETS não grava secret" t_gh_without_secrets_var
run_case "git.origin.setup: PATCH de merge settings" t_gh_merge_patch
run_case "git.origin.setup: ruleset adiado sem workflow na default" t_gh_ruleset_deferred
run_case "git.origin.setup: ruleset criado com workflow na default" t_gh_ruleset_created
run_case "git.origin.setup: segunda execução faz PUT no mesmo id" t_gh_ruleset_idempotent
run_case "git.origin.setup: ruleset existente só recebe PUT" t_gh_ruleset_existing_put_only
run_case "git.origin.setup: name parcial não conta como declarado" t_gh_ruleset_partial_name_deferred
run_case "git.origin.setup: id de ruleset duplicado usa o primeiro" t_gh_ruleset_duplicate_ids
run_case "git.origin.setup: sem COMMONS_REQUIRED_CHECK não toca rulesets" t_gh_no_required_check
run_case "git.origin.setup: default branch via gh api sem repo view -R" t_gh_default_branch_via_api
run_case "git.origin.setup: default branch customizada (trunk)" t_gh_default_branch_custom
run_case "make git.origin.setup" t_gh_make_target
run_case "update: bin faz fetch --tags e checkout da tag" t_update_bin
run_case "update: make commons.update" t_update_make
run_case "update: usa COMMONS_REF do ctx" t_update_uses_ctx_ref
run_case "commons.update: tag v1 movida no remoto" t_update_moved_tag
run_case "help: comandos, módulos, run/* e alvos ## do projeto" t_help_lists_everything
run_case "help: funciona sem commons.ctx" t_help_without_ctx
run_case "help: funciona em diretório vazio" t_help_empty_dir_without_ctx
run_case "help: --help" t_help_flags
run_case "make sem alvo executa help" t_make_default_goal_help
run_case "make help" t_make_help_target

img_fake_docker() {
  IMG_CTX="$C/ctx"
  mkdir -p "$IMG_CTX"
  export IMG_CTX
  cat >"$C/fakebin/docker" <<'SH'
#!/bin/sh
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
if [ "$1" = buildx ] && [ "$2" = inspect ]; then
  case " $* " in
    *" commons-remote "*)
      case " $* " in
        *" --bootstrap "*)
          case "${FAKE_REMOTE_INSPECT-ok}" in
            ok) exit 0 ;;
            hang) exec sleep 5 ;;
            *) exit 1 ;;
          esac
          ;;
        *) exit 1 ;;
      esac
      ;;
  esac
fi
if [ "$1" = buildx ] && [ "$2" = inspect ] && [ "$3" = commons ]; then
  [ "${FAKE_BUILDER_EXISTS-1}" = 1 ]
  exit $?
fi
prev=""
for a in "$@"; do
  case "$a" in
    scripts=*) cp -R "${a#scripts=}" "$IMG_CTX/scripts" ;;
    precompile=*) cp -R "${a#precompile=}" "$IMG_CTX/precompile" ;;
    manifests=*) cp -R "${a#manifests=}" "$IMG_CTX/manifests" ;;
  esac
  [ "$prev" = -f ] && cp "$a" "$IMG_CTX/Dockerfile"
  prev="$a"
done
exit 0
SH
  chmod +x "$C/fakebin/docker"
}

img_module() {
  IMG_CODE="$P/modules/core/code"
  mkdir -p "$IMG_CODE/.module"
  printf 'STACK=%s\nSTACK_VERSION=3.4\n' "${1:-ruby}" >"$IMG_CODE/.module/build.env"
  printf 'source "https://rubygems.org"\n' >"$IMG_CODE/Gemfile"
  : >"$IMG_CODE/Gemfile.lock"
}

img_ctx_scripts() {
  ls "$IMG_CTX/scripts" | tr '\n' ' '
}

t_img_scripts_ordered_by_name() {
  # arrange
  img_fake_docker
  img_module
  mkdir -p "$IMG_CODE/.module/scripts"
  printf '#!/bin/sh\n' >"$IMG_CODE/.module/scripts/deps.50.extra.sh"
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_ok
  order=$(cd "$IMG_CTX/scripts" && ls deps.*.sh | tr '\n' ' ')
  [ "$order" = "deps.00.noop.sh deps.10.bundle.sh deps.50.extra.sh " ] || diag "ordem inesperada: $order"
}

t_img_module_overrides_same_name() {
  # arrange
  img_fake_docker
  img_module
  mkdir -p "$IMG_CODE/.module/scripts"
  printf '#!/bin/sh\n# module-wins\n' >"$IMG_CODE/.module/scripts/deps.10.bundle.sh"
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_ok
  grep -q 'module-wins' "$IMG_CTX/scripts/deps.10.bundle.sh" || diag "script do módulo não venceu"
  [ "$(ls "$IMG_CTX/scripts"/deps.10.* | wc -l | tr -d ' ')" = 1 ] || diag "deps.10 duplicado"
}

t_img_noop_for_all_stages() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_ok
  for stage in base tools deps dev release; do
    [ -f "$IMG_CTX/scripts/$stage.00.noop.sh" ] || diag "sem $stage.00.noop.sh: $(img_ctx_scripts)"
  done
}

t_img_script_name_outside_pattern() {
  # arrange
  img_fake_docker
  img_module
  mkdir -p "$IMG_CODE/.module/scripts"
  printf '#!/bin/sh\n' >"$IMG_CODE/.module/scripts/setup.sh"
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_fail
  err_has "script setup.sh fora do padrão <etapa>.<NN>.<nome>.sh"
  log_lacks "docker build"
}

t_img_invalid_target() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core staging
  # assert
  rc_fail
  err_has "alvo staging inválido"
  log_lacks "docker build"
}

t_img_missing_build_env() {
  # arrange
  img_fake_docker
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_fail
  err_has "core sem modules/core/code/.module/build.env"
  log_lacks "docker build"
}

t_img_unknown_stack() {
  # arrange
  img_fake_docker
  img_module cobol
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_fail
  err_has "STACK cobol desconhecida"
}

t_img_manifests_only_existing() {
  # arrange
  img_fake_docker
  img_module
  rm "$IMG_CODE/Gemfile.lock"
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_ok
  [ -f "$IMG_CTX/manifests/Gemfile" ] || diag "Gemfile não copiado"
  [ ! -e "$IMG_CTX/manifests/Gemfile.lock" ] || diag "Gemfile.lock inexistente apareceu no contexto"
}

t_img_no_manifests_fails() {
  # arrange
  img_fake_docker
  img_module
  rm "$IMG_CODE/Gemfile" "$IMG_CODE/Gemfile.lock"
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_fail
  err_has "nenhum manifesto de ruby encontrado"
}

t_img_default_tag() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core release
  # assert
  rc_ok
  log_has "-t demo-core:release"
  log_has "--target release"
}

t_img_custom_tag_replaces_default() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core dev --tag reg.io/app:1 --platform linux/amd64 --push
  # assert
  rc_ok
  log_has "-t reg.io/app:1"
  log_lacks "-t demo-core:dev"
  log_has "--platform linux/amd64"
  log_has "--push"
}

IMG_REAL_TAG=""

img_real_setup() {
  img_module
  mkdir -p "$IMG_CODE/run"
  printf '#!/bin/sh\nexec true\n' >"$IMG_CODE/run/server"
  printf '#!/bin/sh\nexec true\n' >"$IMG_CODE/run/start"
  chmod +x "$IMG_CODE/run/server" "$IMG_CODE/run/start"
  printf 'source "https://rubygems.org"\n' >"$IMG_CODE/Gemfile"
  printf 'GEM\n  remote: https://rubygems.org/\n  specs:\n\nPLATFORMS\n  ruby\n\nDEPENDENCIES\n\n' >"$IMG_CODE/Gemfile.lock"
  printf 'puts 1\n' >"$IMG_CODE/app.rb"
  IMG_REAL_TAG="commons-imgtest-$$-$N"
}

img_real_cleanup() {
  PATH="$ORIG_PATH" docker rmi -f "$IMG_REAL_TAG:dev" "$IMG_REAL_TAG:release" >/dev/null 2>&1
}

img_real_build() {
  cm BUILDKIT_PROGRESS=plain "$BIN" build-image core "$1" --tag "$IMG_REAL_TAG:$1"
  if [ "$RC" -ne 0 ] && grep -q 'parent snapshot does not exist' "$C/err"; then
    cm BUILDKIT_PROGRESS=plain "$BIN" build-image core "$1" --tag "$IMG_REAL_TAG:$1"
  fi
}

t_img_real_build_dev_and_release() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_real_setup
  # act
  img_real_build dev
  rc_ok
  dev_rc=$RC
  img_real_build release
  # assert
  rc_ok
  [ "$dev_rc" -eq 0 ] || diag "build dev falhou"
  PATH="$ORIG_PATH" docker image inspect "$IMG_REAL_TAG:dev" >/dev/null 2>&1 || diag "imagem dev ausente"
  PATH="$ORIG_PATH" docker image inspect "$IMG_REAL_TAG:release" >/dev/null 2>&1 || diag "imagem release ausente"
  img_real_cleanup
}

step_cached() {
  ids=$(grep -E "^#[0-9]+ \[$1 [0-9]+/[0-9]+\] $2" "$C/all" | sed -E 's/^#([0-9]+) .*/\1/' | sort -u)
  [ -n "$ids" ] || return 1
  for id in $ids; do
    grep -qE "^#$id CACHED" "$C/all" || return 1
  done
}

t_img_real_deps_layer_cached() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_real_setup
  img_real_build release
  rc_ok
  printf 'puts "%s"\n' "$$-$N-$(date +%s)" >"$IMG_CODE/app.rb"
  # act
  img_real_build release
  # assert
  rc_ok
  cat "$C/out" "$C/err" >"$C/all"
  step_cached "deps" "RUN" || diag "camada de deps não veio do cache"
  ! step_cached "source" "COPY" || diag "camada do código veio do cache e devia ser refeita"
  img_real_cleanup
}

t_img_real_failing_script_aborts() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_real_setup
  mkdir -p "$IMG_CODE/.module/scripts"
  printf '#!/bin/sh\nexit 1\n' >"$IMG_CODE/.module/scripts/deps.50.boom.sh"
  # act
  cm BUILDKIT_PROGRESS=plain "$BIN" build-image core dev --tag "$IMG_REAL_TAG:dev"
  # assert
  rc_fail
  cat "$C/out" "$C/err" >"$C/all"
  grep -qF 'falhou: /hooks/deps/deps.50.boom.sh' "$C/all" || diag "sem o nome do script que falhou: $(tail -5 "$C/all" | tr '\n' '|')"
  img_real_cleanup
}

t_img_real_release_non_root() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_real_setup
  img_real_build release
  rc_ok
  # act
  uid=$(PATH="$ORIG_PATH" docker run --rm --entrypoint id "$IMG_REAL_TAG:release" -u 2>/dev/null)
  # assert
  [ -n "$uid" ] && [ "$uid" != 0 ] || diag "release roda como root (uid='$uid')"
  img_real_cleanup
}

img_agent_stage() {
  awk '/^FROM /{on = ($0 ~ / AS agent$/)} on' "$IMG_CTX/Dockerfile"
}

img_agent_stage_has() {
  img_agent_stage | grep -qE -- "$1" || diag "etapa agent sem '$1': $(img_agent_stage | tr '\n' '|')"
}

t_img_agent_target() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core agent
  # assert
  rc_ok
  log_has "--target agent"
  log_has "-t demo-core:agent"
  log_has "--build-arg DEPS_ENV=dev"
  log_lacks "DEPS_ENV=agent"
}

t_img_agent_from_dev_runs_hooks() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core agent
  # assert
  rc_ok
  img_agent_stage_has '^FROM dev AS agent$'
  img_agent_stage_has '^COPY --from=scripts agent\.\*\.sh /hooks/agent/$'
  img_agent_stage_has '^RUN .*/hooks/agent/\*\.sh'
  [ -f "$IMG_CTX/scripts/agent.00.noop.sh" ] || diag "sem agent.00.noop.sh: $(img_ctx_scripts)"
}

t_img_agent_scripts_commons_and_module() {
  # arrange
  img_fake_docker
  img_module
  mkdir -p "$IMG_CODE/.module/scripts"
  printf '#!/bin/sh\n# module-agent\n' >"$IMG_CODE/.module/scripts/agent.50.extra.sh"
  # act
  cm "$BIN" build-image core agent
  # assert
  rc_ok
  order=$(cd "$IMG_CTX/scripts" && ls agent.*.sh | tr '\n' ' ')
  case "$order" in
    "agent.00.noop.sh agent.10."*" agent.50.extra.sh agent.90.permissions.sh ") ;;
    *) diag "ordem inesperada: $order" ;;
  esac
  grep -q 'module-agent' "$IMG_CTX/scripts/agent.50.extra.sh" 2>/dev/null || diag "agent.50 do módulo não entrou"
}

t_img_agent_script_name_outside_pattern() {
  # arrange
  img_fake_docker
  img_module
  mkdir -p "$IMG_CODE/.module/scripts"
  printf '#!/bin/sh\n' >"$IMG_CODE/.module/scripts/agent.extra.sh"
  # act
  cm "$BIN" build-image core agent
  # assert
  rc_fail
  err_has "script agent.extra.sh fora do padrão <etapa>.<NN>.<nome>.sh"
  log_lacks "docker build"
}

t_img_agent_env_and_user() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core agent
  # assert
  rc_ok
  img_agent_stage_has '^ENV (.* )?WARD_OPTIONAL="?1"?( |$)'
  user=$(img_agent_stage | awk '/^USER /{u=$2} END{print u}')
  case "$user" in
    "" | root | root:* | 0 | 0:*) diag "etapa agent roda como root (USER='$user')" ;;
  esac
}

img_agent_real_build() {
  img_real_setup
  mkdir -p "$IMG_CODE/.module/scripts"
  printf '#!/bin/sh\nprintf "module-agent\\n" >/tmp/agent50.out\n' >"$IMG_CODE/.module/scripts/agent.50.probe.sh"
  img_real_build agent
  rc_ok
}

img_agent_real_cleanup() {
  PATH="$ORIG_PATH" docker rmi -f "$IMG_REAL_TAG:agent" >/dev/null 2>&1
}

img_agent_sh() {
  PATH="$ORIG_PATH" docker run --rm --entrypoint sh "$IMG_REAL_TAG:agent" -c "$1" >"$C/out" 2>"$C/err"
  RC=$?
}

t_img_real_agent_tools() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_agent_real_build
  for tool in "npm --version" "gh --version" "git --version"; do
    # act
    img_agent_sh "$tool"
    # assert
    rc_ok
  done
  # act
  img_agent_sh 'node --version'
  # assert
  rc_ok
  grep -q '^v24\.' "$C/out" || diag "node não é 24: $(cat "$C/out")"
  img_agent_real_cleanup
}

t_img_real_agent_chromium() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_agent_real_build
  # act
  img_agent_sh 'chromium --headless --no-sandbox --disable-gpu --dump-dom about:blank'
  # assert
  rc_ok
  grep -qF '<html>' "$C/out" || diag "chromium sem DOM: $(tr '\n' '|' <"$C/out")"
  img_agent_real_cleanup
}

t_img_real_agent_writable_non_root() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_agent_real_build
  # act
  img_agent_sh 'id -u'
  # assert
  rc_ok
  uid=$(cat "$C/out")
  [ -n "$uid" ] && [ "$uid" != 0 ] || diag "agent roda como root (uid='$uid')"
  for dir in '$HOME' /opt/kandev /run/kandev/home /workspace /var/lib/kandev; do
    # act
    img_agent_sh "test -d \"$dir\" && touch \"$dir/.probe\""
    # assert
    [ "$RC" -eq 0 ] || diag "$dir sem escrita: $(tr '\n' '|' <"$C/err")"
  done
  img_agent_real_cleanup
}

t_img_real_agent_env_and_module_script() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_agent_real_build
  # act
  img_agent_sh 'printf "%s\n" "${WARD_OPTIONAL-unset}"; cat /tmp/agent50.out'
  # assert
  rc_ok
  out_has "1"
  out_has "module-agent"
  img_agent_real_cleanup
}

run_case "image: scripts mesclados em ordem de nome" t_img_scripts_ordered_by_name
run_case "image: script do módulo vence nome igual" t_img_module_overrides_same_name
run_case "image: noop nas 5 etapas" t_img_noop_for_all_stages
run_case "image: script fora do padrão falha" t_img_script_name_outside_pattern
run_case "image: alvo inválido" t_img_invalid_target
run_case "image: build.env ausente" t_img_missing_build_env
run_case "image: STACK desconhecida" t_img_unknown_stack
run_case "image: manifests só os existentes" t_img_manifests_only_existing
run_case "image: nenhum manifesto falha" t_img_no_manifests_fails
run_case "image: tag padrão projeto-módulo:alvo" t_img_default_tag
run_case "image: --tag substitui a padrão" t_img_custom_tag_replaces_default
run_case "image real: build dev e release" t_img_real_build_dev_and_release
run_case "image real: camada de deps cacheada" t_img_real_deps_layer_cached
run_case "image real: script que falha aborta" t_img_real_failing_script_aborts
run_case "image real: release não-root" t_img_real_release_non_root
run_case "image: alvo agent usa DEPS_ENV de dev" t_img_agent_target
run_case "image: etapa agent parte da dev e roda hooks agent" t_img_agent_from_dev_runs_hooks
run_case "image: scripts agent do commons e do módulo" t_img_agent_scripts_commons_and_module
run_case "image: script agent fora do padrão falha" t_img_agent_script_name_outside_pattern
run_case "image: etapa agent não-root com WARD_OPTIONAL" t_img_agent_env_and_user
run_case "image real: agent com node 24, npm, gh e git" t_img_real_agent_tools
run_case "image real: agent com chromium headless" t_img_real_agent_chromium
run_case "image real: agent não-root com diretórios graváveis" t_img_real_agent_writable_non_root
run_case "image real: agent com WARD_OPTIONAL e script do módulo" t_img_real_agent_env_and_module_script

node_module() {
  IMG_CODE="$P/modules/core/code"
  mkdir -p "$IMG_CODE/.module"
  printf 'STACK=node\nSTACK_VERSION=24\n' >"$IMG_CODE/.module/build.env"
  printf '{"name":"site","version":"1.0.0","private":true}\n' >"$IMG_CODE/package.json"
  printf '{"name":"site","version":"1.0.0","lockfileVersion":3,"requires":true,"packages":{"":{"name":"site","version":"1.0.0"}}}\n' >"$IMG_CODE/package-lock.json"
}

t_img_node_build_targets() {
  # arrange
  img_fake_docker
  node_module
  for target in dev agent release; do
    rm -rf "$IMG_CTX"
    mkdir -p "$IMG_CTX"
    : >"$FAKE_LOG"
    # act
    cm "$BIN" build-image core "$target"
    # assert
    rc_ok
    log_has "--target $target"
    log_has "--build-arg BASE_IMAGE=node:24-slim"
    log_has "--build-arg DEPS_PATHS=/source/node_modules"
    [ -f "$IMG_CTX/manifests/package.json" ] || diag "$target: package.json fora do contexto"
    [ -f "$IMG_CTX/manifests/package-lock.json" ] || diag "$target: package-lock.json fora do contexto"
    grep -rqE 'npm (ci|install)( |$)' "$IMG_CTX/scripts" "$IMG_CTX/Dockerfile" || diag "$target: build não instala as dependências npm: $(img_ctx_scripts)"
  done
}

t_img_node_agent_env_and_user() {
  # arrange
  img_fake_docker
  node_module
  # act
  cm "$BIN" build-image core agent
  # assert
  rc_ok
  img_agent_stage_has '^ENV (.* )?WARD_OPTIONAL="?1"?( |$)'
  user=$(img_agent_stage | awk '/^USER /{u=$2} END{print u}')
  case "$user" in
    "" | root | root:* | 0 | 0:*) diag "etapa agent roda como root (USER='$user')" ;;
  esac
}

node_real_app() {
  IMG_CODE="$P/modules/core/code"
  mkdir -p "$IMG_CODE/.module"
  printf 'STACK=node\nSTACK_VERSION=24\n' >"$IMG_CODE/.module/build.env"
  cat >"$IMG_CODE/package.json" <<'JSON'
{
  "name": "site",
  "version": "1.0.0",
  "private": true,
  "type": "module",
  "scripts": {
    "start": "node server.js",
    "dev": "node server.js",
    "check": "node esm.mjs && node cjs.cjs && semver 1.2.3"
  },
  "dependencies": {
    "is-number": "7.0.0",
    "semver": "7.6.3"
  }
}
JSON
  cat >"$IMG_CODE/package-lock.json" <<'JSON'
{
  "name": "site",
  "version": "1.0.0",
  "lockfileVersion": 3,
  "requires": true,
  "packages": {
    "": {
      "name": "site",
      "version": "1.0.0",
      "dependencies": {
        "is-number": "7.0.0",
        "semver": "7.6.3"
      }
    },
    "node_modules/is-number": {
      "version": "7.0.0",
      "resolved": "https://registry.npmjs.org/is-number/-/is-number-7.0.0.tgz",
      "integrity": "sha512-41Cifkg6e8TylSpdtTpeLVMqvSBEVzTttHvERD741+pnZ8ANv0004MRL43QKPDlK9cGvNp6NZWZUBlbGXYxxng==",
      "license": "MIT",
      "engines": {
        "node": ">=0.12.0"
      }
    },
    "node_modules/semver": {
      "version": "7.6.3",
      "resolved": "https://registry.npmjs.org/semver/-/semver-7.6.3.tgz",
      "integrity": "sha512-oVekP1cKtI+CTDvHWYFUcMtsK/00wmAEfyqKfNdARm8u1wNVhSgaX7A8d4UuIlUI5e84iEwOhs7ZPYRmzU9U6A==",
      "license": "ISC",
      "bin": {
        "semver": "bin/semver.js"
      },
      "engines": {
        "node": ">=10"
      }
    }
  }
}
JSON
  cat >"$IMG_CODE/esm.mjs" <<'JS'
import isNumber from "is-number";
console.log(`esm ${isNumber(5)}`);
JS
  cat >"$IMG_CODE/cjs.cjs" <<'JS'
const isNumber = require("is-number");
console.log(`cjs ${isNumber(5)}`);
JS
  cat >"$IMG_CODE/server.js" <<'JS'
import isNumber from "is-number";
console.log(`start uid=${process.getuid()} dep=${isNumber(5)}`);
JS
  IMG_REAL_TAG="commons-imgtest-$$-$N"
}

node_real_cleanup() {
  PATH="$ORIG_PATH" docker rmi -f "$IMG_REAL_TAG:dev" "$IMG_REAL_TAG:agent" "$IMG_REAL_TAG:release" >/dev/null 2>&1
}

node_clone_run() {
  PATH="$ORIG_PATH" docker run --rm --network none -v "$IMG_CODE:/mnt/app:ro" --entrypoint sh "$IMG_REAL_TAG:agent" -c "
    set -e
    mkdir /workspace/x
    cd /mnt/app
    cp -R package.json package-lock.json esm.mjs cjs.cjs server.js /workspace/x/
    cd /workspace/x
    test ! -e node_modules
    $1" >"$C/out" 2>"$C/err"
  RC=$?
}

t_img_real_node_agent_clone_runs_script() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  node_real_app
  img_real_build agent
  rc_ok
  # act
  node_clone_run 'npm run check'
  # assert
  rc_ok
  out_has "esm true"
  out_has "cjs true"
  out_has "1.2.3"
  node_real_cleanup
}

t_img_real_node_agent_version() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  node_real_app
  img_real_build agent
  rc_ok
  # act
  node_clone_run 'id -u; node --version'
  # assert
  rc_ok
  grep -q '^v24\.' "$C/out" || diag "node não é 24: $(tr '\n' '|' <"$C/out")"
  uid=$(head -n 1 "$C/out")
  [ -n "$uid" ] && [ "$uid" != 0 ] || diag "agent roda como root (uid='$uid')"
  node_real_cleanup
}

t_img_real_node_release_start_non_root() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  node_real_app
  img_real_build release
  rc_ok
  # act
  PATH="$ORIG_PATH" docker run --rm --network none "$IMG_REAL_TAG:release" >"$C/out" 2>"$C/err"
  RC=$?
  # assert
  rc_ok
  grep -qE '^start uid=[1-9][0-9]* dep=true$' "$C/out" || diag "start da release não rodou como não-root: $(tr '\n' '|' <"$C/out")"
  node_real_cleanup
}

run_case "image: STACK=node constrói dev, agent e release" t_img_node_build_targets
run_case "image: node agent não-root com WARD_OPTIONAL" t_img_node_agent_env_and_user
run_case "image real: node agent roda script em clone sem node_modules" t_img_real_node_agent_clone_runs_script
run_case "image real: node agent não-root com node 24" t_img_real_node_agent_version
run_case "image real: node release roda start como não-root" t_img_real_node_release_start_non_root

cr_setup() {
  cat >"$C/fakebin/docker" <<'SH'
#!/bin/sh
if [ "$1" = compose ] && [ "$2" = version ]; then
  printf '2.27.0\n'
  exit 0
fi
if [ "$1" = compose ] && [ "$2" = --profile ]; then
  printf '%s\n' "${FAKE_COMPOSE_SERVICES-core}" | tr ',' '\n'
  exit 0
fi
if [ "$1" = compose ] && [ "$2" = config ]; then
  if [ -n "${FAKE_COMPOSE_PLAIN_SERVICES-}" ]; then printf '%s\n' "$FAKE_COMPOSE_PLAIN_SERVICES" | tr ',' '\n'; fi
  exit 0
fi
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
if [ "$1" = build ] && [ -n "${FAKE_BUILD_FAIL:-}" ]; then exit 1; fi
if [ "$1" = compose ] && [ "$2" = run ] && [ -n "${FAKE_RUN_FAIL:-}" ]; then exit 3; fi
exit 0
SH
  chmod +x "$C/fakebin/docker"
  printf 'services: {}\n' >"$P/compose.yml"
  img_module
  printf '#!/bin/sh\nprintf "ran\\n" >"$HOOK_OUT"\n' >"$IMG_CODE/run/console" 2>/dev/null || {
    mkdir -p "$IMG_CODE/run"
    printf '#!/bin/sh\nprintf "ran\\n" >"$HOOK_OUT"\n' >"$IMG_CODE/run/console"
  }
  chmod +x "$IMG_CODE/run/console"
}

cr_line() {
  grep -n "$1" "$FAKE_LOG" | head -1 | cut -d: -f1
}

t_cr_service_runs_in_compose() {
  # arrange
  cr_setup
  # act
  cm "$BIN" run core console --flag value
  # assert
  rc_ok
  log_has "docker compose run --rm core ./run/console --flag value"
  log_lacks "--service-ports"
  hook_not_ran
}

t_cr_profile_only_service_detected() {
  # arrange
  cr_setup
  # act
  cm FAKE_COMPOSE_SERVICES=core "$BIN" run core console
  # assert
  rc_ok
  log_has "docker compose run --rm core ./run/console"
  log_lacks "--service-ports"
  hook_not_ran
}

t_cr_compose_without_module_service_runs_on_host() {
  # arrange
  cr_setup
  # act
  cm FAKE_COMPOSE_SERVICES=database "$BIN" run core console
  # assert
  rc_ok
  hook_ran
  log_lacks "docker compose run"
}

t_cr_without_compose_file_runs_on_host() {
  # arrange
  cr_setup
  rm "$P/compose.yml"
  # act
  cm "$BIN" run core console
  # assert
  rc_ok
  hook_ran
  log_lacks "docker compose run"
}

t_cr_missing_script_fails() {
  # arrange
  cr_setup
  # act
  cm "$BIN" run core nope
  # assert
  rc_fail
  err_has "$IMG_CODE/run/nope não existe"
  log_lacks "docker compose run"
  log_lacks "docker build"
}

t_cr_build_failure_aborts() {
  # arrange
  cr_setup
  # act
  cm FAKE_BUILD_FAIL=1 "$BIN" run core console
  # assert
  rc_fail
  err_has "falhou ao construir a imagem de core"
  log_lacks "docker compose run"
  hook_not_ran
}

t_cr_build_before_run() {
  # arrange
  cr_setup
  # act
  cm "$BIN" run core console
  # assert
  rc_ok
  build=$(cr_line "docker build")
  run=$(cr_line "docker compose run")
  [ -n "$build" ] || diag "build não chamado"
  [ -n "$run" ] || diag "run não chamado"
  [ "${build:-99}" -lt "${run:-0}" ] || diag "build ($build) não veio antes do run ($run)"
  log_has "-t demo-core:dev"
}

cr_env_hook() {
  printf '#!/bin/sh\nprintf "ENVIRONMENT=%%s\\n" "$ENVIRONMENT" >"$HOOK_OUT"\n' >"$IMG_CODE/run/console"
  chmod +x "$IMG_CODE/run/console"
}

t_cr_service_without_env_goes_to_compose() {
  # arrange
  cr_setup
  cr_env_hook
  # act
  cm "$BIN" run core console
  # assert
  rc_ok
  log_has "docker compose run --rm core ./run/console"
  hook_not_ran
}

t_cr_service_with_non_local_env_runs_in_compose() {
  # arrange
  cr_setup
  cr_env_hook
  # act
  cm ENV=remote "$BIN" run core console
  # assert
  rc_ok
  log_has "docker compose run --rm --no-deps -e ENVIRONMENT=remote -e WARD_CONTEXT=secrets.core.code.remote core ./run/console"
  hook_not_ran
}

t_cr_restricted_env_guard_before_docker() {
  # arrange
  cr_setup
  # act
  cm ENV=prod "$BIN" run core console
  # assert
  rc_fail
  err_has "ambiente prod exige CONFIRM=demo"
  log_lacks "docker"
  hook_not_ran
}

t_cr_restricted_env_confirm_runs_in_compose() {
  # arrange
  cr_setup
  # act
  cm ENV=prod CONFIRM=demo "$BIN" run core console
  # assert
  rc_ok
  log_has "docker compose run --rm --no-deps -e ENVIRONMENT=prod -e WARD_CONTEXT=secrets.core.code.prod core ./run/console"
  hook_not_ran
}

t_cr_local_env_keeps_deps() {
  # arrange
  cr_setup
  # act
  cm ENV=dev "$BIN" run core console
  # assert
  rc_ok
  log_has "docker compose run --rm core ./run/console"
  log_lacks "--no-deps"
  log_lacks "-e ENVIRONMENT"
  log_lacks "WARD_CONTEXT"
}

t_cr_without_service_any_env_runs_on_host() {
  # arrange
  cr_setup
  cr_env_hook
  # act
  cm FAKE_COMPOSE_SERVICES=database ENV=remote "$BIN" run core console
  # assert
  rc_ok
  log_lacks "docker compose run"
  hook_has "ENVIRONMENT=remote"
  # arrange
  rm -f "$HOOK_OUT"
  # act
  cm FAKE_COMPOSE_SERVICES=database ENV=dev "$BIN" run core console
  # assert
  rc_ok
  log_lacks "docker compose run"
  hook_has "ENVIRONMENT=dev"
}

run_case "run: serviço no compose sem ENV vai para o compose" t_cr_service_without_env_goes_to_compose
run_case "run: serviço no compose com ENV não local roda no compose sem deps" t_cr_service_with_non_local_env_runs_in_compose
run_case "run: ambiente restrito sem CONFIRM falha antes do docker" t_cr_restricted_env_guard_before_docker
run_case "run: ambiente restrito com CONFIRM roda no compose sem deps" t_cr_restricted_env_confirm_runs_in_compose
run_case "run: ENV local mantém deps e argv sem -e" t_cr_local_env_keeps_deps
run_case "run: sem serviço no compose roda no host com qualquer ENV" t_cr_without_service_any_env_runs_on_host
run_case "run: serviço do módulo no compose roda via compose run" t_cr_service_runs_in_compose
run_case "run: serviço só em profile é detectado" t_cr_profile_only_service_detected
run_case "run: compose sem serviço do módulo roda no host" t_cr_compose_without_module_service_runs_on_host
run_case "run: sem compose.yml roda no host" t_cr_without_compose_file_runs_on_host
run_case "run: script inexistente com serviço falha" t_cr_missing_script_fails
run_case "run: falha do build-image aborta" t_cr_build_failure_aborts
run_case "run: build-image antes do compose run" t_cr_build_before_run


hs_setup() {
  cr_setup
  for step in lint audit test; do
    printf '#!/bin/sh\nprintf "RUN_%s\\n" >"$HOOK_OUT"\nprintf "ARGS=%%s\\n" "$*" >>"$HOOK_OUT"\n' "$step" >"$IMG_CODE/run/$step"
    chmod +x "$IMG_CODE/run/$step"
  done
  mkdir -p "$IMG_CODE/ci/checks"
  for step in lint audit test build; do
    printf '#!/bin/sh\nprintf "CHECK_%s\\n" >"$HOOK_OUT"\n' "$step" >"$IMG_CODE/ci/checks/$step.sh"
    chmod +x "$IMG_CODE/ci/checks/$step.sh"
  done
}

t_hs_compose_service_runs_step() {
  # arrange
  hs_setup
  for step in lint audit test; do
    : >"$FAKE_LOG"
    rm -f "$HOOK_OUT"
    # act
    cm "$BIN" hook core "$step" --opt x
    # assert
    rc_ok
    log_has "docker compose run --rm core ./run/$step --opt x"
    log_lacks "--service-ports"
    log_has "docker build"
    build=$(cr_line "docker build")
    run=$(cr_line "docker compose run")
    [ "${build:-99}" -lt "${run:-0}" ] || diag "$step: build não veio antes do run"
    hook_not_ran
  done
}

t_hs_check_env_keeps_deps() {
  # arrange
  hs_setup
  # act
  cm ENV=check "$BIN" hook core test --opt x
  # assert
  rc_ok
  log_has "docker compose run --rm core ./run/test --opt x"
  log_lacks "--no-deps"
  log_lacks "-e ENVIRONMENT"
  hook_not_ran
}

t_hs_staging_env_runs_in_compose_no_deps() {
  # arrange
  hs_setup
  # act
  cm ENV=remote "$BIN" hook core test --opt x
  # assert
  rc_ok
  log_has "docker compose run --rm --no-deps -e ENVIRONMENT=remote -e WARD_CONTEXT=secrets.core.code.remote core ./run/test --opt x"
  hook_not_ran
}

t_mode_host_remote_env_stays_on_host_without_docker() {
  # arrange
  hs_setup
  cr_env_hook
  # act
  cm DEV_MODE=host ENV=remote "$BIN" run core console
  # assert
  rc_ok
  log_lacks "docker"
  hook_has "ENVIRONMENT=remote"
}

t_hs_host_without_service_runs_step() {
  # arrange
  hs_setup
  # act
  cm FAKE_COMPOSE_SERVICES=database "$BIN" hook core test
  # assert
  rc_ok
  hook_has "RUN_test"
  log_lacks "docker compose run"
}

t_hs_host_without_compose_file_runs_step() {
  # arrange
  hs_setup
  rm "$P/compose.yml"
  # act
  cm "$BIN" hook core lint
  # assert
  rc_ok
  hook_has "RUN_lint"
  log_lacks "docker compose run"
  log_has "ward exec demo:secrets.core.code.check"
}

t_hs_without_run_script_uses_checks_with_service() {
  # arrange
  hs_setup
  for step in lint audit test; do
    rm -f "$IMG_CODE/run/$step" "$HOOK_OUT"
    : >"$FAKE_LOG"
    # act
    cm "$BIN" hook core "$step"
    # assert
    rc_ok
    hook_has "CHECK_$step"
    log_lacks "docker compose run"
    log_lacks "docker build"
  done
}

t_hs_without_run_script_uses_checks_without_compose() {
  # arrange
  hs_setup
  rm "$P/compose.yml" "$IMG_CODE/run/lint"
  # act
  cm "$BIN" hook core lint
  # assert
  rc_ok
  hook_has "CHECK_lint"
}

t_hs_build_ignores_run_build() {
  # arrange
  hs_setup
  printf '#!/bin/sh\nprintf "RUN_build\\n" >"$HOOK_OUT"\n' >"$IMG_CODE/run/build"
  chmod +x "$IMG_CODE/run/build"
  # act
  cm "$BIN" hook core build
  # assert
  rc_ok
  hook_has "CHECK_build"
  log_lacks "docker compose run"
}

run_case "hook: lint, audit e test rodam run/<passo> no compose" t_hs_compose_service_runs_step
run_case "hook: ENV de check mantém deps e argv sem -e" t_hs_check_env_keeps_deps
run_case "hook: ENV remoto vai ao compose com --no-deps" t_hs_staging_env_runs_in_compose_no_deps
run_case "DEV_MODE=host com ENV remoto fica no host sem docker" t_mode_host_remote_env_stays_on_host_without_docker
run_case "hook: sem serviço no compose roda run/test no host" t_hs_host_without_service_runs_step
run_case "hook: sem compose.yml roda run/lint no host" t_hs_host_without_compose_file_runs_step
run_case "hook: sem run/<passo> usa ci/checks mesmo com serviço" t_hs_without_run_script_uses_checks_with_service
run_case "hook: sem run/<passo> e sem compose usa ci/checks" t_hs_without_run_script_uses_checks_without_compose
run_case "hook: build ignora run/build" t_hs_build_ignores_run_build


t_cr_service_ports_only_for_start_and_server() {
  # arrange
  cr_setup
  for name in start server; do
    printf '#!/bin/sh\n' >"$IMG_CODE/run/$name"
    chmod +x "$IMG_CODE/run/$name"
    : >"$FAKE_LOG"
    # act
    cm "$BIN" run core "$name" --port 1
    # assert
    rc_ok
    log_has "docker compose run --rm --service-ports core ./run/$name --port 1"
  done
}

t_cr_no_service_ports_for_other_scripts() {
  # arrange
  cr_setup
  for name in console migrate seed; do
    printf '#!/bin/sh\n' >"$IMG_CODE/run/$name"
    chmod +x "$IMG_CODE/run/$name"
    : >"$FAKE_LOG"
    # act
    cm "$BIN" run core "$name"
    # assert
    rc_ok
    log_has "docker compose run --rm core ./run/$name"
    log_lacks "--service-ports"
  done
}

t_sh_run_shell_overrides() {
  # arrange
  cr_setup
  printf '#!/bin/sh\nprintf "RUN_SHELL\\n" >"$HOOK_OUT"\n' >"$IMG_CODE/run/shell"
  chmod +x "$IMG_CODE/run/shell"
  # act
  cm "$BIN" shell core
  # assert
  hook_has "RUN_SHELL"
  log_lacks "docker compose run"
  log_lacks "docker build"
}

t_sh_service_without_run_shell_uses_compose() {
  # arrange
  cr_setup
  # act
  cm "$BIN" shell core
  # assert
  rc_ok
  log_has "docker compose run --rm core zsh"
  log_lacks "--service-ports"
  build=$(cr_line "docker build")
  run=$(cr_line "docker compose run")
  [ "${build:-99}" -lt "${run:-0}" ] || diag "build ($build) não veio antes do run ($run)"
}

t_sh_commons_shell_overrides_zsh() {
  # arrange
  cr_setup
  # act
  cm COMMONS_SHELL=bash "$BIN" shell core
  # assert
  rc_ok
  log_has "docker compose run --rm core bash"
}

t_sh_exit_zero_when_container_fails() {
  # arrange
  cr_setup
  # act
  cm FAKE_RUN_FAIL=1 "$BIN" shell core
  # assert
  rc_ok
  log_has "docker compose run --rm core zsh"
}

t_sh_build_failure_fails() {
  # arrange
  cr_setup
  # act
  cm FAKE_BUILD_FAIL=1 "$BIN" shell core
  # assert
  rc_fail
  err_has "falhou ao construir a imagem de core"
  log_lacks "docker compose run"
}

t_sh_without_service_uses_host() {
  # arrange
  cr_setup
  # act
  cm FAKE_COMPOSE_SERVICES=database SHELL="$C/fakebin/recshell" "$BIN" shell core
  # assert
  rc_ok
  hook_ran
  log_lacks "docker compose run"
}

t_img_precompile_context_with_file() {
  # arrange
  img_fake_docker
  img_module
  printf '# comment\n\nFOO=bar\nBAZ=qux\n' >"$IMG_CODE/.module/precompile.env"
  # act
  cm "$BIN" build-image core release
  # assert
  rc_ok
  log_has "--build-context precompile="
  [ -f "$IMG_CTX/precompile/precompile.env" ] || diag "precompile.env ausente no contexto"
  cmp -s "$IMG_CTX/precompile/precompile.env" "$IMG_CODE/.module/precompile.env" || diag "conteúdo do precompile.env difere"
}

t_img_precompile_context_empty_without_file() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core release
  # assert
  rc_ok
  log_has "--build-context precompile="
  [ -d "$IMG_CTX/precompile" ] || diag "contexto precompile ausente"
  [ -z "$(ls -A "$IMG_CTX/precompile")" ] || diag "contexto precompile devia ser vazio: $(ls -A "$IMG_CTX/precompile")"
}

t_img_precompile_copied_only_in_release() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_ok
  awk '/^FROM .* AS release/{r=1} r&&/COPY --from=precompile \. \/hooks\/precompile\//{f=1} END{exit !f}' "$IMG_CTX/Dockerfile" || diag "release sem COPY do precompile"
  awk '/^FROM .* AS release/{exit} /precompile/{f=1} END{exit f}' "$IMG_CTX/Dockerfile" || diag "precompile referenciado antes da etapa release"
}

BOOTSNAP_SCRIPT="$REPO/docker/stacks/ruby/release.05.bootsnap.sh"

ruby_bootsnap_app() {
  APP="$C/app"
  mkdir -p "$APP" "$C/rubybin"
  cat >"$C/rubybin/bundle" <<'SH'
#!/bin/sh
printf 'bundle %s\n' "$*" >>"$FAKE_LOG"
if [ "$*" = "exec bootsnap --version" ]; then
  exit "${BOOTSNAP_VERSION_RC:-0}"
fi
exit 0
SH
  chmod +x "$C/rubybin/bundle"
  PATH="$C/rubybin:$PATH"
  export PATH
}

ruby_bootsnap_run() {
  ( cd "$APP" && sh "$BOOTSNAP_SCRIPT" ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?
}

t_ruby_bootsnap_precompiles() {
  # arrange
  ruby_bootsnap_app
  mkdir -p "$APP/bin"
  printf '#!/bin/sh\n' >"$APP/bin/rails"
  # act
  ruby_bootsnap_run
  # assert
  rc_ok
  log_has "bundle exec bootsnap precompile --gemfile app/ lib/"
}

t_ruby_bootsnap_gem_missing() {
  # arrange
  ruby_bootsnap_app
  mkdir -p "$APP/bin"
  printf '#!/bin/sh\n' >"$APP/bin/rails"
  BOOTSNAP_VERSION_RC=1
  export BOOTSNAP_VERSION_RC
  # act
  ruby_bootsnap_run
  unset BOOTSNAP_VERSION_RC
  # assert
  rc_ok
  log_lacks "precompile"
}

t_ruby_bootsnap_without_rails() {
  # arrange
  ruby_bootsnap_app
  # act
  ruby_bootsnap_run
  # assert
  rc_ok
  log_lacks "bundle"
}

t_ruby_bootsnap_script_order() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core release
  # assert
  rc_ok
  script_name=$(basename "$BOOTSNAP_SCRIPT")
  case "$script_name" in
    [a-z]*.[0-9][0-9].*.sh) ;;
    *) diag "nome fora do padrão <etapa>.<NN>.<nome>.sh" ;;
  esac
  [ -f "$IMG_CTX/scripts/$script_name" ] || diag "sem $script_name no contexto: $(img_ctx_scripts)"
  order=$(cd "$IMG_CTX/scripts" && ls release.*.sh | tr '\n' ' ')
  case "$order" in
    *release.05.bootsnap.sh*release.10.assets.sh*release.20.ward.sh*) ;;
    *) diag "ordem inesperada: $order" ;;
  esac
}

img_real_precompile_setup() {
  img_real_setup
  mkdir -p "$IMG_CODE/bin" "$IMG_CODE/.module/scripts"
  printf '#!/bin/sh\n' >"$IMG_CODE/bin/rails"
  cat >"$IMG_CODE/.module/scripts/release.05.fakebundle.sh" <<'SH'
#!/bin/sh
cat >/usr/local/bin/bundle <<'INNER'
#!/bin/sh
printf '%s\n' "${PRECOMPILE_PROBE-unset}" >/precompile.out
INNER
chmod +x /usr/local/bin/bundle
SH
}

t_img_real_precompile_env_visible() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_real_precompile_setup
  printf '# comment\n\nPRECOMPILE_PROBE=probe-value\n' >"$IMG_CODE/.module/precompile.env"
  img_real_build release
  rc_ok
  # act
  seen=$(PATH="$ORIG_PATH" docker run --rm --entrypoint cat "$IMG_REAL_TAG:release" /precompile.out 2>/dev/null)
  # assert
  [ "$seen" = "probe-value" ] || diag "variável não visível no precompile (veio '$seen')"
  img_real_cleanup
}

t_img_real_precompile_env_keeps_deps_cache() {
  # arrange
  if ! have_daemon; then printf 'ok - skip: sem docker daemon\n'; return; fi
  img_real_precompile_setup
  printf 'PRECOMPILE_PROBE=one-%s\n' "$$-$N-$(date +%s)" >"$IMG_CODE/.module/precompile.env"
  img_real_build release
  rc_ok
  printf 'PRECOMPILE_PROBE=two-%s\n' "$$-$N-$(date +%s)" >"$IMG_CODE/.module/precompile.env"
  # act
  img_real_build release
  # assert
  rc_ok
  cat "$C/out" "$C/err" >"$C/all"
  step_cached "deps" "RUN" || diag "camada de deps foi invalidada pelo precompile.env"
  img_real_cleanup
}

t_mod_compose_project() {
  MP="$C/modproj"
  mkdir -p "$MP/modules/core/code" "$MP/.ward"
  ln -s "$REPO" "$MP/.commons"
  cat >"$MP/.env" <<'ENV'
DATABASE_USERNAME=u
DATABASE_PASSWORD=p
DATABASE_PORT=5432
SOME_ROOT_VAR=from-root-env
ENV
  cat >"$MP/compose.yml" <<'YML'
include:
  - .commons/compose/database.yml
services:
  core:
    extends:
      file: .commons/compose/module.yml
      service: module
    image: demo-core:dev
    environment:
      WARD_CONTEXT: secrets.core.code.development
    volumes:
      - ./modules/core/code:/source
YML
}

t_mod_compose_full_service() {
  # arrange
  if ! have_docker; then printf 'ok - skip: sem docker compose\n'; return; fi
  t_mod_compose_project
  printf 'WEB_PORT=3456\n' >>"$MP/.env"
  # act
  ( cd "$MP" && PATH="$ORIG_PATH" docker compose --profile tools config ) >"$C/out" 2>"$C/err"
  RC=$?
  # assert
  rc_ok
  grep -qF "SOME_ROOT_VAR: from-root-env" "$C/out" || diag "env_file da raiz não aplicado: $(tr '\n' '|' <"$C/out")"
  grep -qF "WARD_CONTEXT: secrets.core.code.development" "$C/out" || diag "WARD_CONTEXT ausente"
  grep -qF "WARD_DIR: /repo" "$C/out" || diag "WARD_DIR ausente"
  grep -qF "DATABASE_HOST: database" "$C/out" || diag "DATABASE_HOST ausente"
  grep -qE "condition: service_healthy" "$C/out" || diag "depends_on database healthy ausente"
  grep -qE "published: \"?3456\"?" "$C/out" || diag "porta WEB_PORT ausente"
  grep -qF "target: /repo/.ward" "$C/out" || diag "volume .ward ausente"
  grep -qF "target: /source" "$C/out" || diag "volume do código ausente"
  grep -qF "working_dir: /source" "$C/out" || diag "working_dir ausente"
}

t_mod_compose_requires_web_port() {
  # arrange
  if ! have_docker; then printf 'ok - skip: sem docker compose\n'; return; fi
  t_mod_compose_project
  # act
  ( cd "$MP" && env -u WEB_PORT PATH="$ORIG_PATH" docker compose --profile tools config ) >"$C/out" 2>"$C/err"
  RC=$?
  # assert
  rc_fail
  err_has "set WEB_PORT in .env"
}

run_case "run: --service-ports só em start e server" t_cr_service_ports_only_for_start_and_server
run_case "run: sem --service-ports nos demais scripts" t_cr_no_service_ports_for_other_scripts
run_case "shell: run/shell sobrepõe o compose" t_sh_run_shell_overrides
run_case "shell: serviço sem run/shell usa compose run zsh" t_sh_service_without_run_shell_uses_compose
run_case "shell: COMMONS_SHELL troca o shell" t_sh_commons_shell_overrides_zsh
run_case "shell: sai 0 mesmo se o container falhar" t_sh_exit_zero_when_container_fails
run_case "shell: falha do build-image falha" t_sh_build_failure_fails
run_case "shell: sem serviço usa o host" t_sh_without_service_uses_host
run_case "image: contexto precompile com o arquivo" t_img_precompile_context_with_file
run_case "image: contexto precompile vazio sem arquivo" t_img_precompile_context_empty_without_file
run_case "image: precompile só na etapa release" t_img_precompile_copied_only_in_release
run_case "ruby release: bootsnap precompila quando disponível" t_ruby_bootsnap_precompiles
run_case "ruby release: bootsnap ausente não quebra" t_ruby_bootsnap_gem_missing
run_case "ruby release: sem bin/rails não chama bundle" t_ruby_bootsnap_without_rails
run_case "ruby release: bootsnap ordena antes de assets e ward" t_ruby_bootsnap_script_order
run_case "image real: precompile.env visível no precompile" t_img_real_precompile_env_visible
run_case "image real: precompile.env preserva cache de deps" t_img_real_precompile_env_keeps_deps_cache
run_case "compose: module.yml expande o serviço completo" t_mod_compose_full_service
run_case "compose: module.yml exige WEB_PORT" t_mod_compose_requires_web_port

CACHE_REF="R/web:buildcache"
CACHE_TAG="R/web:T"

cache_line() {
  grep -n -- "$1" "$FAKE_LOG" | head -1 | cut -d: -f1
}

t_img_cache_registry_build() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref "$CACHE_REF"
  # assert
  rc_ok
  log_has "docker buildx build"
  log_has "--builder commons"
  log_has "--cache-from type=registry,ref=$CACHE_REF"
  log_has "--cache-to type=registry,ref=$CACHE_REF,mode=max,image-manifest=true,oci-mediatypes=true"
  log_has "--push"
  log_has "-t $CACHE_TAG"
  log_has "--target release"
}

t_img_cache_builder_created_on_demand() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm FAKE_BUILDER_EXISTS=0 "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref "$CACHE_REF"
  # assert
  rc_ok
  log_has "docker buildx inspect commons"
  log_has "docker buildx create --name commons --driver docker-container"
  create=$(cache_line "docker buildx create")
  build=$(cache_line "docker buildx build")
  [ -n "$create" ] || diag "create não chamado"
  [ -n "$build" ] || diag "build não chamado"
  [ "${create:-99}" -lt "${build:-0}" ] || diag "create ($create) não veio antes do build ($build)"
}

t_img_cache_existing_builder_reused() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm FAKE_BUILDER_EXISTS=1 "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref "$CACHE_REF"
  # assert
  rc_ok
  log_has "docker buildx inspect commons"
  log_lacks "docker buildx create"
  log_has "docker buildx build"
}

t_img_cache_without_push_fails() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core release --tag "$CACHE_TAG" --cache-ref "$CACHE_REF"
  # assert
  rc_fail
  err_has "--cache-ref exige --push"
  log_lacks "docker build"
}

t_img_cache_ref_without_value_fails() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref
  # assert
  rc_fail
  err_has "--cache-ref exige valor"
  log_lacks "docker build"
}

t_img_without_cache_ref_unchanged() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core dev
  # assert
  rc_ok
  log_has "docker build "
  log_has "--target dev"
  log_has "-t demo-core:dev"
  log_lacks "buildx"
  log_lacks "--cache-from"
  log_lacks "--cache-to"
  log_lacks "--builder"
}

t_img_cache_first_build_missing_ref_only_command() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref "$CACHE_REF"
  # assert
  rc_ok
  log_has "--cache-from type=registry,ref=$CACHE_REF"
  log_has "--cache-to type=registry,ref=$CACHE_REF,mode=max"
  log_lacks "docker pull"
  log_lacks "docker manifest"
  log_lacks "imagetools"
  log_lacks "docker push"
}

run_case "image cache: build com cache no registry" t_img_cache_registry_build
run_case "image cache: builder criado sob demanda" t_img_cache_builder_created_on_demand
run_case "image cache: builder existente é reaproveitado" t_img_cache_existing_builder_reused
run_case "image cache: --cache-ref sem --push falha" t_img_cache_without_push_fails
run_case "image cache: --cache-ref sem valor falha" t_img_cache_ref_without_value_fails
run_case "image cache: sem --cache-ref nada muda" t_img_without_cache_ref_unchanged
run_case "image cache: primeiro build com ref inexistente só pelo comando" t_img_cache_first_build_missing_ref_only_command

t_img_remote_builder_used() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm BUILDKIT_HOST=tcp://bk:1234 FAKE_REMOTE_INSPECT=ok "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref "$CACHE_REF"
  # assert
  rc_ok
  log_has "buildx create --name commons-remote --driver remote tcp://bk:1234"
  log_has "--builder commons-remote"
  log_has "docker buildx build"
  log_lacks "--cache-from"
  log_lacks "--cache-to"
  log_lacks "--name commons --driver docker-container"
}

t_img_remote_builder_down_falls_back() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm BUILDKIT_HOST=tcp://bk:1234 FAKE_REMOTE_INSPECT=fail "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref "$CACHE_REF"
  # assert
  rc_ok
  err_has "[commons] buildkitd indisponível em tcp://bk:1234; usando builder local"
  log_has "--builder commons "
  log_lacks "--builder commons-remote"
  log_has "--cache-from type=registry,ref=$CACHE_REF"
  log_has "--cache-to type=registry,ref=$CACHE_REF,mode=max"
}

t_img_remote_builder_hang_falls_back() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm BUILDKIT_HOST=tcp://bk:1234 FAKE_REMOTE_INSPECT=hang COMMONS_REMOTE_TIMEOUT=1 "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref "$CACHE_REF"
  # assert
  rc_ok
  err_has "[commons] buildkitd indisponível em tcp://bk:1234; usando builder local"
  log_has "--builder commons "
  log_lacks "--builder commons-remote"
  log_has "--cache-from type=registry,ref=$CACHE_REF"
}

t_img_remote_builder_empty_host_unchanged() {
  # arrange
  img_fake_docker
  img_module
  # act
  cm BUILDKIT_HOST= "$BIN" build-image core release --tag "$CACHE_TAG" --push --cache-ref "$CACHE_REF"
  # assert
  rc_ok
  log_lacks "commons-remote"
  log_has "--builder commons "
  log_has "--cache-from type=registry,ref=$CACHE_REF"
  log_has "--cache-to type=registry,ref=$CACHE_REF,mode=max"
}

run_case "image remote: buildkitd persistente sem cache de registry" t_img_remote_builder_used
run_case "image remote: buildkitd fora do ar cai no builder local" t_img_remote_builder_down_falls_back
run_case "image remote: buildkitd lento cai no builder local" t_img_remote_builder_hang_falls_back
run_case "image remote: BUILDKIT_HOST vazio não muda nada" t_img_remote_builder_empty_host_unchanged

md_setup() {
  cr_setup
  hs_setup
  printf '#!/bin/sh\n{\n  printf "SCRIPT_RAN\\n"\n  printf "ENVIRONMENT=%%s\\n" "$ENVIRONMENT"\n  printf "DB_HOST=%%s\\n" "${DB_HOST-unset}"\n  printf "DB_PORT=%%s\\n" "${DB_PORT-unset}"\n} >"$HOOK_OUT"\nprintf "script-ran\\n" >>"$FAKE_LOG"\n' >"$IMG_CODE/run/console"
  for step in lint audit test; do
    printf '#!/bin/sh\n{\n  printf "RUN_%s\\n"\n  printf "ENVIRONMENT=%%s\\n" "$ENVIRONMENT"\n} >"$HOOK_OUT"\nprintf "script-ran\\n" >>"$FAKE_LOG"\n' "$step" >"$IMG_CODE/run/$step"
  done
  chmod +x "$IMG_CODE"/run/*
}

md_reset() {
  : >"$FAKE_LOG"
  rm -f "$HOOK_OUT"
}

md_is_container() {
  log_has "docker compose run --rm core ./run/console"
  log_lacks "docker compose up"
  hook_not_ran
}

md_is_host() {
  log_has "docker compose up -d --wait"
  log_lacks "docker compose run"
  hook_has "SCRIPT_RAN"
}

t_mode_default_container() {
  # arrange
  md_setup
  # act
  cm "$BIN" run core console
  # assert
  rc_ok
  md_is_container
}

t_mode_from_dotenv() {
  # arrange
  md_setup
  printf 'DEV_MODE=host\n' >"$P/.env"
  # act
  cm "$BIN" run core console
  # assert
  rc_ok
  md_is_host
  md_reset
  # arrange
  printf 'DEV_MODE=native\n' >"$P/.env"
  # act
  cm "$BIN" run core console
  # assert
  rc_ok
  hook_has "SCRIPT_RAN"
  log_lacks "docker"
}

t_mode_cli_overrides_dotenv() {
  # arrange
  md_setup
  printf 'DEV_MODE=host\n' >"$P/.env"
  # act
  cm DEV_MODE=container "$BIN" run core console
  # assert
  rc_ok
  md_is_container
  md_reset
  # arrange
  printf 'DEV_MODE=container\n' >"$P/.env"
  # act
  cm DEV_MODE=host "$BIN" run core console
  # assert
  rc_ok
  md_is_host
}

t_mode_invalid_fails_before_docker() {
  # arrange
  md_setup
  # act
  cm DEV_MODE=local "$BIN" run core console
  # assert
  rc_fail
  err_has "commons: DEV_MODE local inválido (container|host|native)"
  log_lacks "docker"
  log_lacks "ward"
  hook_not_ran
  md_reset
  # act
  cm DEV_MODE=local "$BIN" hook core test
  # assert
  rc_fail
  err_has "commons: DEV_MODE local inválido (container|host|native)"
  log_lacks "docker"
  log_lacks "ward"
  hook_not_ran
  md_reset
  # act
  cm DEV_MODE=local SHELL="$C/fakebin/recshell" "$BIN" shell core
  # assert
  rc_fail
  err_has "commons: DEV_MODE local inválido (container|host|native)"
  log_lacks "docker"
  log_lacks "ward"
  hook_not_ran
  md_reset
  # arrange
  printf 'DEV_MODE=bogus\n' >"$P/.env"
  # act
  cm "$BIN" run core console
  # assert
  rc_fail
  err_has "commons: DEV_MODE bogus inválido (container|host|native)"
  log_lacks "docker"
  log_lacks "ward"
  hook_not_ran
}

t_mode_host_runs_deps_up_then_host() {
  # arrange
  md_setup
  # act
  cm DEV_MODE=host "$BIN" run core console
  # assert
  rc_ok
  md_is_host
  hook_has "ENVIRONMENT=dev"
  up=$(cr_line "docker compose up -d --wait")
  ran=$(cr_line "script-ran")
  [ -n "$up" ] || diag "up não chamado"
  [ -n "$ran" ] || diag "script não rodou"
  [ "${up:-99}" -lt "${ran:-0}" ] || diag "up ($up) não veio antes do script ($ran)"
  log_lacks "--profile"
  log_has "mise exec"
  log_has "ward exec demo:secrets.core.code.dev"
}

t_mode_host_remote_env_no_deps() {
  # arrange
  md_setup
  # act
  cm DEV_MODE=host ENV=remote "$BIN" run core console
  # assert
  rc_ok
  hook_has "SCRIPT_RAN"
  hook_has "ENVIRONMENT=remote"
  log_lacks "docker compose up"
  log_lacks "docker compose run"
}

t_mode_host_hook_runs_on_host() {
  # arrange
  md_setup
  for step in lint audit test; do
    md_reset
    # act
    cm DEV_MODE=host "$BIN" hook core "$step"
    # assert
    rc_ok
    hook_has "RUN_$step"
    hook_has "ENVIRONMENT=check"
    log_has "docker compose up -d --wait"
    log_lacks "docker compose run"
    up=$(cr_line "docker compose up -d --wait")
    ran=$(cr_line "script-ran")
    [ "${up:-99}" -lt "${ran:-0}" ] || diag "$step: up ($up) não veio antes do script ($ran)"
    log_has "ward exec demo:secrets.core.code.check"
  done
}

t_mode_host_shell_on_host() {
  # arrange
  md_setup
  rm "$IMG_CODE/run/shell" 2>/dev/null
  # act
  cm DEV_MODE=host DB_HOST=nohost.invalid SHELL="$C/fakebin/recshell" "$BIN" shell core
  # assert
  rc_ok
  hook_ran
  hook_has "PWD=$(phys "$IMG_CODE")"
  log_lacks "docker compose run"
  err_has "commons: aviso: o host nohost.invalid não resolve"
}

t_mode_native_never_calls_docker() {
  # arrange
  md_setup
  # act
  cm DEV_MODE=native "$BIN" run core console
  # assert
  rc_ok
  hook_has "SCRIPT_RAN"
  log_lacks "docker"
  md_reset
  # act
  cm DEV_MODE=native "$BIN" hook core test
  # assert
  rc_ok
  hook_has "RUN_test"
  hook_has "ENVIRONMENT=check"
  log_lacks "docker"
  md_reset
  # act
  cm DEV_MODE=native SHELL="$C/fakebin/recshell" "$BIN" shell core
  # assert
  rc_ok
  hook_ran
  log_lacks "docker"
}

t_mode_native_dbcheck_warns() {
  # arrange
  md_setup
  printf 'DATABASE_HOST=nohost.invalid\nDATABASE_PORT=5432\n' >"$P/.env"
  # act
  cm DEV_MODE=native "$BIN" run core console
  # assert
  rc_ok
  err_has "commons: aviso:"
  err_has "nohost.invalid"
  hook_has "SCRIPT_RAN"
  log_lacks "docker"
  md_reset
  # arrange
  printf 'WEB_PORT=3000\n' >"$P/.env"
  # act
  cm DEV_MODE=native "$BIN" run core console
  # assert
  rc_ok
  if grep -q "aviso" "$C/err"; then diag "avisou sem DATABASE_HOST/DATABASE_PORT no .env"; fi
  hook_has "SCRIPT_RAN"
}

t_mode_host_aimode_runs() {
  # arrange
  md_setup
  # act
  cm FAKE_WARD_AIMODE=1 DEV_MODE=host "$BIN" run core console
  # assert
  rc_ok
  md_is_host
  log_has "ward exec demo:secrets.core.code.dev"
  never_leaks
  md_reset
  # act
  cm FAKE_WARD_AIMODE=1 DEV_MODE=host "$BIN" hook core test
  # assert
  rc_ok
  hook_has "RUN_test"
  log_has "ward exec demo:secrets.core.code.check"
  log_lacks "docker compose run"
  never_leaks
}

t_mode_make_passes_dev_mode() {
  # arrange
  md_setup
  # act
  cm make --no-print-directory core.console DEV_MODE=host
  # assert
  rc_ok
  md_is_host
  md_reset
  # act
  cm make --no-print-directory core.console DEV_MODE=container
  # assert
  rc_ok
  md_is_container
}

dotenv_probe() {
  md_reset
  printf '%b' "$1" >"$P/.env"
  cm "$BIN" run core console
}

t_dotenv_get_parsing() {
  # arrange
  md_setup
  # act
  dotenv_probe '# DEV_MODE=native\n\nDEV_MODE=host\n'
  # assert
  rc_ok
  md_is_host
  # act
  dotenv_probe 'DEV_MODE="host"\n'
  # assert
  rc_ok
  md_is_host
  # act
  dotenv_probe "DEV_MODE='host'\n"
  # assert
  rc_ok
  md_is_host
  # act
  dotenv_probe 'DEV_MODE=  host  \n'
  # assert
  rc_ok
  md_is_host
  # act
  dotenv_probe 'DEV_MODE="host" # x\n'
  # assert
  rc_ok
  md_is_host
  # act
  dotenv_probe "DEV_MODE='native' # x\n"
  # assert
  rc_ok
  hook_has "SCRIPT_RAN"
  log_lacks "docker"
  # act
  dotenv_probe 'DEV_MODE=native\nDEV_MODE=host\n'
  # assert
  rc_ok
  md_is_host
  # act
  dotenv_probe 'DEV_MODE=host\nDEV_MODE=container\n'
  # assert
  rc_ok
  md_is_container
  # act
  dotenv_probe '# DEV_MODE=host\nOTHER_DEV_MODE=host\nWEB_PORT=3000\n'
  # assert
  rc_ok
  md_is_container
  # act
  dotenv_probe ''
  # assert
  rc_ok
  md_is_container
  # arrange
  md_reset
  rm -f "$P/.env"
  # act
  cm "$BIN" run core console
  # assert
  rc_ok
  md_is_container
  # act
  dotenv_probe 'DEV_MODE="bogus"\n'
  # assert
  rc_fail
  err_has "commons: DEV_MODE bogus inválido (container|host|native)"
  log_lacks "docker"
}

t_mode_invalid_fails_other_commands() {
  # arrange
  md_setup
  for cmd in keys remote secrets db; do
    md_reset
    # act
    cm DEV_MODE=local "$BIN" "$cmd" core
    # assert
    rc_fail
    err_has "commons: DEV_MODE local inválido (container|host|native)"
    hook_not_ran
    log_lacks "docker"
  done
}

t_mode_native_shell_dbcheck_warns() {
  # arrange
  md_setup
  printf 'DATABASE_HOST=nohost.invalid\nDATABASE_PORT=5432\n' >"$P/.env"
  # act
  cm DEV_MODE=native SHELL="$C/fakebin/recshell" "$BIN" shell core
  # assert
  rc_ok
  err_has "commons: aviso:"
  hook_ran
  log_lacks "docker"
}

run_case "dev mode: default container sem DEV_MODE" t_mode_default_container
run_case "dev mode: DEV_MODE do .env" t_mode_from_dotenv
run_case "dev mode: ambiente vence o .env" t_mode_cli_overrides_dotenv
run_case "dev mode: valor inválido falha antes do docker" t_mode_invalid_fails_before_docker
run_case "dev mode: host sobe deps e roda no host" t_mode_host_runs_deps_up_then_host
run_case "dev mode: host com ENV remoto não sobe deps" t_mode_host_remote_env_no_deps
run_case "dev mode: host roda hooks no host" t_mode_host_hook_runs_on_host
run_case "dev mode: host abre shell no host" t_mode_host_shell_on_host
run_case "dev mode: native nunca chama docker" t_mode_native_never_calls_docker
run_case "dev mode: native avisa se o banco não responde" t_mode_native_dbcheck_warns
run_case "dev mode: host sob modo de agente roda" t_mode_host_aimode_runs
run_case "dev mode: make repassa DEV_MODE" t_mode_make_passes_dev_mode
run_case "dev mode: parser do .env" t_dotenv_get_parsing
run_case "dev mode: inválido falha em keys, remote, secrets e db" t_mode_invalid_fails_other_commands
run_case "dev mode: native shell avisa se o banco não responde" t_mode_native_shell_dbcheck_warns

up_app_setup() {
  cr_setup
  printf '#!/bin/sh\nexit 0\n' >"$IMG_CODE/run/start"
  chmod +x "$IMG_CODE/run/start"
}

t_up_container_deps_and_app() {
  # arrange
  up_app_setup
  # act
  cm "$BIN" up
  # assert
  rc_ok
  log_has "docker compose up -d --wait"
  log_has "docker build"
  log_has "docker compose up -d --wait core"
  deps=$(cr_line "docker compose up -d --wait$")
  build=$(cr_line "docker build")
  app=$(cr_line "docker compose up -d --wait core")
  [ -n "$deps" ] || diag "up das deps não chamado"
  [ "${deps:-99}" -lt "${build:-0}" ] || diag "deps ($deps) não vieram antes do build ($build)"
  [ "${build:-99}" -lt "${app:-0}" ] || diag "build ($build) não veio antes do up do app ($app)"
}

t_up_container_with_args_only_those_services() {
  # arrange
  up_app_setup
  # act
  cm "$BIN" up database
  # assert
  rc_ok
  log_has "docker compose up -d --wait database"
  log_lacks "docker build"
  log_lacks "docker compose up -d --wait core"
}

t_up_container_skips_module_without_start() {
  # arrange
  cr_setup
  # act
  cm env FAKE_COMPOSE_SERVICES=core,plain "$BIN" up
  # assert
  rc_ok
  log_has "docker compose up -d --wait"
  log_lacks "docker build"
  log_lacks "docker compose up -d --wait core"
  log_lacks "docker compose up -d --wait plain"
}

t_up_host_deps_only() {
  # arrange
  up_app_setup
  # act
  cm DEV_MODE=host "$BIN" up
  # assert
  rc_ok
  log_has "docker compose up -d --wait"
  log_lacks "docker build"
  log_lacks "docker compose up -d --wait core"
}

t_up_native_noop() {
  # arrange
  up_app_setup
  # act
  cm DEV_MODE=native "$BIN" up
  # assert
  rc_ok
  grep -qF "commons: DEV_MODE=native, nada a subir" "$C/out" "$C/err" || diag "sem a mensagem de native"
  log_lacks "docker"
}

t_down_all_profiles() {
  # arrange
  install_docker
  # act
  cm "$BIN" down
  # assert
  rc_ok
  log_has "docker compose --profile * down --remove-orphans"
  log_lacks "--volumes"
}

run_case "up: container sobe deps e depois o app" t_up_container_deps_and_app
run_case "up: container com args sobe só os serviços pedidos" t_up_container_with_args_only_those_services
run_case "up: container ignora módulo sem run/start" t_up_container_skips_module_without_start
run_case "up: host só sobe deps" t_up_host_deps_only
run_case "up: native não faz nada" t_up_native_noop
run_case "down: derruba todos os profiles" t_down_all_profiles

wt_git() {
  git -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

wt_root_setup() {
  R="$C/root"
  mkdir -p "$R"
  cp -R "$P/." "$R/"
  {
    printf 'DATABASE_PORT=4005\n'
    printf 'SMTP_PORT=1025\n'
    printf 'MAIL_PORT=8025\n'
    printf 'DATABASE_URL=postgres://u:p@localhost:4005/db\n'
    printf 'SMTP_URL=smtp://localhost:1025\n'
    printf 'APP_NAME=demo\n'
    printf 'OTHER=localhost:9999\n'
  } >"$R/.env"
  (
    cd "$R" || exit 1
    wt_git init -q -b main .
    printf '.env\n.ward\n.worktrees/\n' >.gitignore
    wt_git add -A >/dev/null
    wt_git commit -q -m init
  ) >/dev/null 2>&1
  WT="$R/.worktrees/x-1-red"
  (cd "$R" && wt_git worktree add -q -b x-1-red "$WT") >/dev/null 2>&1
  WT=$(phys "$WT")
}

cmw() {
  ( cd "$WT" && env "$@" ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?
}

cmr() {
  ( cd "$R" && env "$@" ) </dev/null >"$C/out" 2>"$C/err"
  RC=$?
}

env_has() {
  grep -qxF -- "$2" "$1/.env" || diag "$1/.env sem a linha '$2'; .env: $(tr '\n' '|' <"$1/.env" 2>/dev/null)"
}

wt_snapshot() {
  (cd "$1" && find . -path ./.git -prune -o -type f -print | LC_ALL=C sort | while read -r f; do printf '%s %s\n' "$f" "$(cksum <"$f")"; done)
}

t_worktree_setup_ports_and_env() {
  # arrange
  wt_root_setup
  # act
  cmw "$BIN" worktree-setup 2
  # assert
  rc_ok
  env_has "$WT" "DATABASE_PORT=4205"
  env_has "$WT" "SMTP_PORT=1225"
  env_has "$WT" "MAIL_PORT=8225"
  env_has "$WT" "DATABASE_URL=postgres://u:p@localhost:4205/db"
  env_has "$WT" "SMTP_URL=smtp://localhost:1225"
  env_has "$WT" "APP_NAME=demo"
  env_has "$WT" "OTHER=localhost:9999"
}

t_worktree_setup_root_untouched() {
  # arrange
  wt_root_setup
  # act
  cmw "$BIN" worktree-setup 2
  # assert
  rc_ok
  env_has "$R" "DATABASE_PORT=4005"
  env_has "$R" "SMTP_PORT=1025"
  env_has "$R" "DATABASE_URL=postgres://u:p@localhost:4005/db"
  [ ! -e "$R/.commons-worktree" ] || diag "raiz ganhou .commons-worktree"
}

t_worktree_setup_writes_marker() {
  # arrange
  wt_root_setup
  # act
  cmw "$BIN" worktree-setup 2
  # assert
  rc_ok
  grep -qxF "COMMONS_WORKTREE=x-1-red" "$WT/.commons-worktree" 2>/dev/null || diag "marker sem COMMONS_WORKTREE=x-1-red"
  grep -qxF "COMMONS_WORKTREE_SLOT=2" "$WT/.commons-worktree" 2>/dev/null || diag "marker sem COMMONS_WORKTREE_SLOT=2"
}

t_worktree_setup_copies_ward() {
  # arrange
  wt_root_setup
  mkdir -p "$R/.ward"
  printf 'cfg\n' >"$R/.ward/config.yaml"
  # act
  cmw "$BIN" worktree-setup 2
  # assert
  rc_ok
  [ -f "$WT/.ward/config.yaml" ] || diag ".ward não foi copiado"
}

t_worktree_setup_without_ward() {
  # arrange
  wt_root_setup
  # act
  cmw "$BIN" worktree-setup 2
  # assert
  rc_ok
  [ ! -e "$WT/.ward" ] || diag ".ward apareceu sem existir na raiz"
}

t_worktree_setup_inits_submodules() {
  # arrange
  wt_root_setup
  cat >"$C/fakebin/git" <<'SH'
#!/bin/sh
case "$*" in
  *submodule*) printf 'git %s\n' "$*" >>"$FAKE_LOG"; exit 0 ;;
esac
PATH="$FAKE_ORIG_PATH" exec git "$@"
SH
  chmod +x "$C/fakebin/git"
  # act
  cmw FAKE_ORIG_PATH="$ORIG_PATH" "$BIN" worktree-setup 2
  # assert
  rc_ok
  log_has "git submodule update --init --recursive"
}

t_worktree_setup_compose_project() {
  # arrange
  wt_root_setup
  install_docker
  # act
  cmw "$BIN" worktree-setup 2
  rc_ok
  : >"$FAKE_LOG"
  cmw "$BIN" up
  # assert
  rc_ok
  log_has "COMPOSE_PROJECT_NAME=demo-x-1-red"
  : >"$FAKE_LOG"
  cmr "$BIN" up
  rc_ok
  log_has "COMPOSE_PROJECT_NAME=demo"
  log_lacks "demo-x-1-red"
}

t_worktree_setup_hooks_order() {
  # arrange
  wt_root_setup
  mkdir -p "$R/.project/worktree" "$R/modules/core/code/run"
  for n in b a; do
    printf '#!/bin/sh\nprintf "project-%s %%s %%s\\n" "$COMMONS_WORKTREE" "$COMMONS_WORKTREE_SLOT" >>"$HOOK_OUT"\n' "$n" >"$R/.project/worktree/$n.sh"
  done
  printf '#!/bin/sh\nprintf "module %%s %%s\\n" "$COMMONS_WORKTREE" "$COMMONS_WORKTREE_SLOT" >>"$HOOK_OUT"\n' >"$R/modules/core/code/run/worktree.setup"
  chmod +x "$R/.project/worktree/"*.sh "$R/modules/core/code/run/worktree.setup"
  (cd "$R" && wt_git add -A >/dev/null && wt_git commit -q -m hooks && cd "$WT" && wt_git merge -q main) >/dev/null 2>&1
  # act
  cmw "$BIN" worktree-setup 2
  # assert
  rc_ok
  hook_has "project-a x-1-red 2"
  hook_has "project-b x-1-red 2"
  hook_has "module x-1-red 2"
  order=$(tr '\n' '|' <"$HOOK_OUT" 2>/dev/null)
  [ "$order" = "project-a x-1-red 2|project-b x-1-red 2|module x-1-red 2|" ] || diag "ordem dos hooks errada: $order"
}

t_worktree_setup_missing_slot() {
  # arrange
  wt_root_setup
  before=$(wt_snapshot "$WT")
  # act
  cmw "$BIN" worktree-setup
  # assert
  rc_fail
  err_has "commons: worktree-setup exige SLOT=<1..10>"
  [ "$before" = "$(wt_snapshot "$WT")" ] || diag "worktree foi alterada"
}

t_worktree_setup_slot_zero() {
  # arrange
  wt_root_setup
  before=$(wt_snapshot "$WT")
  # act
  cmw "$BIN" worktree-setup 0
  # assert
  rc_fail
  err_has "commons: SLOT fora de 1..10"
  [ "$before" = "$(wt_snapshot "$WT")" ] || diag "worktree foi alterada"
}

t_worktree_setup_slot_eleven() {
  # arrange
  wt_root_setup
  before=$(wt_snapshot "$WT")
  # act
  cmw "$BIN" worktree-setup 11
  # assert
  rc_fail
  err_has "commons: SLOT fora de 1..10"
  [ "$before" = "$(wt_snapshot "$WT")" ] || diag "worktree foi alterada"
}

t_worktree_setup_slot_not_number() {
  # arrange
  wt_root_setup
  before=$(wt_snapshot "$WT")
  # act
  cmw "$BIN" worktree-setup abc
  # assert
  rc_fail
  err_has "commons: SLOT fora de 1..10"
  [ "$before" = "$(wt_snapshot "$WT")" ] || diag "worktree foi alterada"
}

t_worktree_setup_on_root() {
  # arrange
  wt_root_setup
  before=$(wt_snapshot "$R")
  # act
  cmr "$BIN" worktree-setup 2
  # assert
  rc_fail
  err_has "commons: worktree-setup só roda dentro de uma worktree"
  [ "$before" = "$(wt_snapshot "$R")" ] || diag "raiz foi alterada"
}

t_worktree_setup_port_overflow() {
  # arrange
  wt_root_setup
  printf 'DATABASE_PORT=65000\n' >"$R/.env"
  before=$(wt_snapshot "$WT")
  # act
  cmw "$BIN" worktree-setup 10
  # assert
  rc_fail
  err_has "commons: porta DATABASE_PORT=66000 passa de 65535"
  [ "$before" = "$(wt_snapshot "$WT")" ] || diag "worktree foi alterada"
}

t_worktree_teardown_removes_project() {
  # arrange
  wt_root_setup
  install_docker
  printf 'services: {}\n' >"$WT/compose.yml"
  printf 'COMMONS_WORKTREE=x-1-red\nCOMMONS_WORKTREE_SLOT=2\n' >"$WT/.commons-worktree"
  # act
  cmw "$BIN" worktree-teardown
  # assert
  rc_ok
  log_has "down"
  log_has "--volumes"
  log_has "--remove-orphans"
  log_has "COMPOSE_PROJECT_NAME=demo-x-1-red"
}

t_worktree_teardown_on_root() {
  # arrange
  wt_root_setup
  install_docker
  # act
  cmr "$BIN" worktree-teardown
  # assert
  rc_fail
  err_has "commons: worktree-teardown só roda dentro de uma worktree"
  log_lacks "docker compose"
}

t_worktree_teardown_empty_name() {
  # arrange
  wt_root_setup
  install_docker
  printf 'services: {}\n' >"$WT/compose.yml"
  printf 'COMMONS_WORKTREE_SLOT=2\n' >"$WT/.commons-worktree"
  # act
  cmw "$BIN" worktree-teardown
  # assert
  rc_fail
  err_has "commons: worktree-teardown: .commons-worktree sem COMMONS_WORKTREE"
  log_lacks "docker compose"
}

t_worktree_teardown_without_compose() {
  # arrange
  wt_root_setup
  install_docker
  printf 'COMMONS_WORKTREE=x-1-red\nCOMMONS_WORKTREE_SLOT=2\n' >"$WT/.commons-worktree"
  # act
  cmw "$BIN" worktree-teardown
  # assert
  rc_ok
  err_has "aviso"
  [ ! -e "$WT/.commons-worktree" ] || diag ".commons-worktree não foi removido"
  log_lacks "down"
}

t_worktree_teardown_docker_unavailable() {
  # arrange
  wt_root_setup
  cat >"$C/fakebin/docker" <<'SH'
#!/bin/sh
printf 'docker %s\n' "$*" >>"$FAKE_LOG"
[ "$1" = info ] && exit 1
exit 0
SH
  chmod +x "$C/fakebin/docker"
  printf 'services: {}\n' >"$WT/compose.yml"
  printf 'COMMONS_WORKTREE=x-1-red\nCOMMONS_WORKTREE_SLOT=2\n' >"$WT/.commons-worktree"
  # act
  cmw "$BIN" worktree-teardown
  # assert
  rc_ok
  err_has "aviso"
  [ ! -e "$WT/.commons-worktree" ] || diag ".commons-worktree não foi removido"
  log_lacks "down"
}

t_worktree_setup_invalid_name() {
  # arrange
  wt_root_setup
  BAD="$R/.worktrees/Bad.Name"
  (cd "$R" && wt_git worktree add -q -b bad-name "$BAD") >/dev/null 2>&1
  WT=$(phys "$BAD")
  before=$(wt_snapshot "$WT")
  # act
  cmw "$BIN" worktree-setup 2
  # assert
  rc_fail
  err_has "commons: nome da worktree inválido: Bad.Name"
  [ "$before" = "$(wt_snapshot "$WT")" ] || diag "worktree foi alterada"
}

t_worktree_setup_url_no_cascade() {
  # arrange
  wt_root_setup
  {
    printf 'DATABASE_PORT=4005\n'
    printf 'X_PORT=4205\n'
    printf 'DATABASE_URL=postgres://u:p@localhost:4005/db\n'
    printf 'X_URL=http://h:4205\n'
  } >"$R/.env"
  # act
  cmw "$BIN" worktree-setup 2
  # assert
  rc_ok
  env_has "$WT" "DATABASE_PORT=4205"
  env_has "$WT" "X_PORT=4405"
  env_has "$WT" "DATABASE_URL=postgres://u:p@localhost:4205/db"
  env_has "$WT" "X_URL=http://h:4405"
}

t_worktree_setup_submodule_failure_warns() {
  # arrange
  wt_root_setup
  cat >"$C/fakebin/git" <<'SH'
#!/bin/sh
case "$*" in
  *submodule*) exit 1 ;;
esac
PATH="$FAKE_ORIG_PATH" exec git "$@"
SH
  chmod +x "$C/fakebin/git"
  # act
  cmw FAKE_ORIG_PATH="$ORIG_PATH" "$BIN" worktree-setup 2
  # assert
  rc_ok
  err_has "aviso"
}

run_case "worktree-setup: portas e URLs com base + SLOT*100" t_worktree_setup_ports_and_env
run_case "worktree-setup: raiz não muda" t_worktree_setup_root_untouched
run_case "worktree-setup: grava .commons-worktree" t_worktree_setup_writes_marker
run_case "worktree-setup: copia .ward quando existe" t_worktree_setup_copies_ward
run_case "worktree-setup: sem .ward não falha" t_worktree_setup_without_ward
run_case "worktree-setup: inicializa submódulos" t_worktree_setup_inits_submodules
run_case "worktree-setup: compose isolado por worktree" t_worktree_setup_compose_project
run_case "worktree-setup: hooks em ordem de nome" t_worktree_setup_hooks_order
run_case "worktree-setup: SLOT ausente" t_worktree_setup_missing_slot
run_case "worktree-setup: SLOT 0" t_worktree_setup_slot_zero
run_case "worktree-setup: SLOT 11" t_worktree_setup_slot_eleven
run_case "worktree-setup: SLOT não numérico" t_worktree_setup_slot_not_number
run_case "worktree-setup: checkout raiz" t_worktree_setup_on_root
run_case "worktree-setup: porta acima de 65535" t_worktree_setup_port_overflow
run_case "worktree-teardown: derruba projeto da worktree com volumes" t_worktree_teardown_removes_project
run_case "worktree-teardown: checkout raiz" t_worktree_teardown_on_root
run_case "worktree-teardown: marker sem COMMONS_WORKTREE" t_worktree_teardown_empty_name
run_case "worktree-teardown: sem compose.yml avisa e limpa" t_worktree_teardown_without_compose
run_case "worktree-teardown: docker indisponível avisa e limpa" t_worktree_teardown_docker_unavailable
run_case "worktree-setup: nome de worktree inválido" t_worktree_setup_invalid_name
run_case "worktree-setup: URL sem troca em cascata" t_worktree_setup_url_no_cascade
run_case "worktree-setup: falha de submódulo avisa" t_worktree_setup_submodule_failure_warns

printf '1..%s\n' "$N"
printf '# passed %s, failed %s\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
