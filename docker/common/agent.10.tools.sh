#!/bin/sh
set -eu
NODESOURCE_FINGERPRINTS="6F71F525282841EEDAF851B42F59B5F99B1BE0B4"
GITHUBCLI_FINGERPRINTS="2C6106201985B60E6C7AC87323F3D4EA75716059 7F38BBB59D064DBCB3D84D725612B36462313325"

verify_key() {
  file="$1"
  allowed=" $2 "
  home=$(mktemp -d)
  found=$(GNUPGHOME="$home" gpg --batch --show-keys --with-colons "$file" \
    | awk -F: '$1 == "pub" { primary = 1 } $1 == "sub" { primary = 0 } $1 == "fpr" && primary { print $10; primary = 0 }')
  rm -rf "$home"
  [ -n "$found" ] || { echo "[commons] nenhuma chave em $file" >&2; exit 1; }
  for fingerprint in $found; do
    case "$allowed" in
      *" $fingerprint "*) ;;
      *) echo "[commons] impressão digital inesperada em $file: $fingerprint" >&2; exit 1 ;;
    esac
  done
}

nodejs=nodejs
case "$(node --version 2>/dev/null || true)" in
  v24.*) nodejs="" ;;
esac

apt-get update -qq
apt-get install --no-install-recommends -y ca-certificates curl git gnupg
install -d -m 0755 /etc/apt/keyrings
curl -fsSL -o /etc/apt/keyrings/githubcli.gpg https://cli.github.com/packages/githubcli-archive-keyring.gpg
verify_key /etc/apt/keyrings/githubcli.gpg "$GITHUBCLI_FINGERPRINTS"
chmod 0644 /etc/apt/keyrings/githubcli.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
  >/etc/apt/sources.list.d/github-cli.list
if [ -n "$nodejs" ]; then
  curl -fsSL -o /etc/apt/keyrings/nodesource.asc https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key
  verify_key /etc/apt/keyrings/nodesource.asc "$NODESOURCE_FINGERPRINTS"
  chmod 0644 /etc/apt/keyrings/nodesource.asc
  echo "deb [signed-by=/etc/apt/keyrings/nodesource.asc] https://deb.nodesource.com/node_24.x nodistro main" \
    >/etc/apt/sources.list.d/nodesource.list
  printf 'Package: nodejs\nPin: origin deb.nodesource.com\nPin-Priority: 600\n' >/etc/apt/preferences.d/nodesource
fi
apt-get update -qq
apt-get install --no-install-recommends -y ${nodejs:+"$nodejs"} gh chromium fonts-liberation
rm -rf /var/lib/apt/lists /var/cache/apt/archives
install -d /etc/chromium.d
echo 'export CHROMIUM_FLAGS="$CHROMIUM_FLAGS --no-sandbox --disable-dev-shm-usage"' >/etc/chromium.d/commons-agent
node --version
npm --version
gh --version
chromium --version
