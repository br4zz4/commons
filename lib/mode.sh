#!/bin/sh

COMMONS_DEV_MODES="container host native"

commons_resolve_mode() {
  mode="${DEV_MODE:-$(commons_dotenv_get DEV_MODE)}"
  mode="${mode:-container}"
  case " $COMMONS_DEV_MODES " in
    *" $mode "*) ;;
    *) commons_die "DEV_MODE $mode inválido (container|host|native)" ;;
  esac
  COMMONS_DEV_MODE="$mode"
  export COMMONS_DEV_MODE
}

commons_deps_up() {
  [ -f "$COMMONS_ROOT/compose.yml" ] || return 0
  compose_check
  (cd "$COMMONS_ROOT" && docker compose up -d --wait) || commons_die "falhou ao subir as dependências"
}

commons_native_check() {
  db_host="${DB_HOST:-$(commons_dotenv_get DATABASE_HOST)}"
  db_port="${DB_PORT:-$(commons_dotenv_get DATABASE_PORT)}"
  [ -n "$db_host" ] || return 0
  DB_HOST="$db_host" DB_PORT="$db_port" sh "$COMMONS_HOME/lib/dbcheck.sh" warn
}

commons_host_prepare() {
  case "$COMMONS_DEV_MODE" in
    host)
      if [ "$COMMONS_CURRENT_ENV" = "$COMMONS_ENV_LOCAL" ] || [ "$COMMONS_CURRENT_ENV" = "$COMMONS_ENV_CHECK" ]; then
        commons_deps_up
      fi
      ;;
    native) commons_native_check ;;
  esac
}
