#!/bin/sh

commons_worktree_state_file() {
  printf '%s/.commons-worktree' "$COMMONS_ROOT"
}

commons_worktree_dirs() {
  wt_gitdir=$(git -C "$COMMONS_ROOT" rev-parse --git-dir 2>/dev/null) || return 1
  wt_common=$(git -C "$COMMONS_ROOT" rev-parse --git-common-dir 2>/dev/null) || return 1
  wt_gitdir=$(cd "$COMMONS_ROOT" && cd "$wt_gitdir" && pwd -P) || return 1
  wt_common=$(cd "$COMMONS_ROOT" && cd "$wt_common" && pwd -P) || return 1
  [ "$wt_gitdir" != "$wt_common" ] || return 1
  wt_main=$(dirname "$wt_common")
}

commons_worktree_rewrite_env() {
  src="$1"
  dst="$2"
  slot="$3"
  tmp="$dst.tmp.$$"
  awk -v slot="$slot" '
    function bump(n) { return n + slot * 100 }
    {
      lines[NR] = $0
    }
    END {
      for (i = 1; i <= NR; i++) {
        line = lines[i]
        if (match(line, /^[ \t]*(export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*_PORT[ \t]*=/)) {
          head = substr(line, 1, RLENGTH)
          rest = substr(line, RLENGTH + 1)
          if (match(rest, /^[ \t]*["'"'"']?[0-9]+/)) {
            pre = substr(rest, 1, RLENGTH)
            tail = substr(rest, RLENGTH + 1)
            num = pre
            sub(/^[ \t]*["'"'"']?/, "", num)
            lead = substr(pre, 1, length(pre) - length(num))
            base[num] = 1
          }
        }
      }
      for (i = 1; i <= NR; i++) {
        line = lines[i]
        if (match(line, /^[ \t]*(export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*_PORT[ \t]*=/)) {
          head = substr(line, 1, RLENGTH)
          rest = substr(line, RLENGTH + 1)
          if (match(rest, /^[ \t]*["'"'"']?[0-9]+/)) {
            pre = substr(rest, 1, RLENGTH)
            tail = substr(rest, RLENGTH + 1)
            num = pre
            sub(/^[ \t]*["'"'"']?/, "", num)
            lead = substr(pre, 1, length(pre) - length(num))
            line = head lead bump(num) tail
          }
        } else if (line ~ /^[ \t]*(export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*_URL[ \t]*=/) {
          out = ""
          work = line
          while (match(work, /:[0-9]+/)) {
            num = substr(work, RSTART + 1, RLENGTH - 1)
            out = out substr(work, 1, RSTART) ((num in base) ? bump(num) : num)
            work = substr(work, RSTART + RLENGTH)
          }
          line = out work
        }
        print line
      }
    }
  ' "$src" >"$tmp" || {
    rm -f "$tmp"
    return 1
  }
  mv "$tmp" "$dst"
}

commons_worktree_check_ports() {
  [ -f "$1" ] || return 0
  awk -v slot="$2" '
    {
      if (match($0, /^[ \t]*(export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*_PORT[ \t]*=/)) {
        key = substr($0, 1, RLENGTH)
        rest = substr($0, RLENGTH + 1)
        sub(/^[ \t]*(export[ \t]+)?/, "", key)
        sub(/[ \t]*=$/, "", key)
        if (match(rest, /^[ \t]*["'"'"']?[0-9]+/)) {
          num = substr(rest, 1, RLENGTH)
          sub(/^[ \t]*["'"'"']?/, "", num)
          n = num + slot * 100
          if (n > 65535) { print key "=" n; exit 1 }
        }
      }
    }
  ' "$1"
}

commons_worktree_exclude() {
  exclude="$wt_common/info/exclude"
  mkdir -p "$wt_common/info"
  if [ -f "$exclude" ] && grep -qxF '.commons-worktree' "$exclude"; then
    return 0
  fi
  printf '.commons-worktree\n' >>"$exclude"
}

commons_worktree_hooks() {
  for hook in "$COMMONS_ROOT"/.project/worktree/*.sh; do
    [ -f "$hook" ] || continue
    (cd "$COMMONS_ROOT" && sh "$hook") || commons_die "hook $hook falhou"
  done
  [ -f "$COMMONS_ROOT/.github/modules.json" ] || return 0
  for module in $(python3 -I "$COMMONS_HOME/lib/modules.py" "$COMMONS_ROOT" list); do
    dir=$(commons_dir "$module" code)
    [ -x "$dir/run/worktree.setup" ] || continue
    (cd "$dir" && "$dir/run/worktree.setup") || commons_die "run/worktree.setup de $module falhou"
  done
}

commons_worktree_images() {
  [ -f "$COMMONS_ROOT/compose.yml" ] || return 0
  [ -f "$COMMONS_ROOT/.github/modules.json" ] || return 0
  docker info >/dev/null 2>&1 || return 0
  compose_check
  for module in $(python3 -I "$COMMONS_HOME/lib/modules.py" "$COMMONS_ROOT" list); do
    compose_has_service "$module" || continue
    commons_image_build "$module" dev >/dev/null || commons_die "falhou ao construir a imagem de $module"
  done
}

commons_worktree_setup() {
  slot="${1-}"
  [ -n "$slot" ] || commons_die "worktree-setup exige SLOT=<1..10>"
  case "$slot" in
    *[!0-9]* | 0?*) commons_die "SLOT fora de 1..10" ;;
  esac
  { [ "$slot" -ge 1 ] && [ "$slot" -le 10 ]; } || commons_die "SLOT fora de 1..10"
  commons_worktree_dirs || commons_die "worktree-setup só roda dentro de uma worktree"
  name=$(basename "$COMMONS_ROOT")
  case "$name" in
    [a-z0-9]*) ;;
    *) commons_die "nome da worktree inválido: $name" ;;
  esac
  case "$name" in
    *[!a-z0-9_-]*) commons_die "nome da worktree inválido: $name" ;;
  esac

  src_env="$wt_main/.env"
  if [ -f "$src_env" ]; then
    bad=$(commons_worktree_check_ports "$src_env" "$slot") || commons_die "porta $bad passa de 65535"
  fi

  if [ -f "$src_env" ]; then
    commons_worktree_rewrite_env "$src_env" "$COMMONS_ROOT/.env" "$slot" || commons_die "falhou ao gerar .env"
  fi
  if [ -e "$wt_main/.ward" ]; then
    rm -rf "$COMMONS_ROOT/.ward"
    cp -R "$wt_main/.ward" "$COMMONS_ROOT/.ward"
  fi
  (cd "$COMMONS_ROOT" && git submodule update --init --recursive) >/dev/null 2>&1 \
    || printf 'commons: aviso: submódulos não inicializados em %s\n' "$COMMONS_ROOT" >&2

  printf 'COMMONS_WORKTREE=%s\nCOMMONS_WORKTREE_SLOT=%s\n' "$name" "$slot" >"$(commons_worktree_state_file)"
  commons_worktree_exclude

  COMMONS_WORKTREE="$name"
  COMMONS_WORKTREE_SLOT="$slot"
  export COMMONS_WORKTREE COMMONS_WORKTREE_SLOT

  commons_worktree_images
  commons_worktree_hooks
}

commons_worktree_teardown() {
  commons_worktree_dirs || commons_die "worktree-teardown só roda dentro de uma worktree"
  state=$(commons_worktree_state_file)
  [ -f "$state" ] || commons_die "worktree-teardown sem .commons-worktree"
  wt_name=$(grep '^COMMONS_WORKTREE=' "$state" | head -n 1 | cut -d= -f2-)
  [ -n "$wt_name" ] || commons_die "worktree-teardown: .commons-worktree sem COMMONS_WORKTREE"
  if [ ! -f "$COMMONS_ROOT/compose.yml" ] || ! docker info >/dev/null 2>&1; then
    printf 'commons: aviso: sem compose.yml ou docker, nada a derrubar\n' >&2
    rm -f "$state"
    return 0
  fi
  compose_check
  [ "$COMPOSE_PROJECT_NAME" != "$COMMONS_PROJECT" ] || commons_die "worktree-teardown recusa o projeto da raiz"
  (cd "$COMMONS_ROOT" && docker compose --profile '*' down --volumes --remove-orphans) || exit 1
  rm -f "$state"
}
