#!/bin/sh

commons_dotenv_get() {
  file="$COMMONS_ROOT/.env"
  [ -f "$file" ] || return 0
  sed -n -e "s/^[[:space:]]*\\(export[[:space:]]\\{1,\\}\\)\\{0,1\\}$1[[:space:]]*=[[:space:]]*//p" "$file" \
    | tail -n 1 \
    | sed -e 's/^"\([^"]*\)".*$/\1/' \
      -e "s/^'\\([^']*\\)'.*\$/\\1/" \
      -e '/^["'"'"']/!s/[[:space:]]\{1,\}#.*$//' \
      -e 's/[[:space:]]*$//'
}
