#!/bin/sh
# Instalador do Lastro para Linux e macOS.
#
#   curl -fsSL https://raw.githubusercontent.com/opoeta/lastro-releases/main/instalar.sh | sh
#   curl -fsSL .../instalar.sh | sh -s -- --versao 0.2.0
#   sh instalar.sh --desinstalar
#
# O que faz: descobre sistema, arquitetura e distribuicao; baixa SHA256SUMS e
# SHA256SUMS.minisig da release; confere a assinatura Ed25519 (minisign) com a
# chave publica embutida abaixo; escolhe o pacote certo (.deb, .rpm, tar.gz ou
# .dmg), confere o SHA-256 e instala. So' o passo de instalacao e os passos de
# pos-instalacao do Linux (regra udev, grupo "tape", hw.json) rodam como root,
# e o comando e' mostrado antes. Rodar de novo atualiza. Nunca apaga dados do
# usuario (~/.local/share/lastro, catalogos, relatorios).
#
# Variaveis para testes e espelhos:
#   LASTRO_RELEASES_URL  base das releases (padrao: GitHub). Aceita https://,
#                        file:// ou um caminho local. Os pacotes ficam em
#                        <base>/v<versao>/<arquivo> e a ultima versao em
#                        <base>/latest.txt.
#   LASTRO_CHAVE_PUB     outra chave publica minisign (so' para testes).

set -u

CHAVE_PUB_PADRAO='RWQ1qQNouTcGMygbgOiz4Aj/zyqbYsAAAJLXUE5M5afWrHOZhi+VUlrQ'
CHAVE_PUB=${LASTRO_CHAVE_PUB:-$CHAVE_PUB_PADRAO}
REPO=opoeta/lastro-releases
if [ -n "${LASTRO_RELEASES_URL:-}" ]; then
  BASE=${LASTRO_RELEASES_URL%/}
  URL_LATEST=$BASE/latest.txt
else
  BASE=https://github.com/$REPO/releases/download
  URL_LATEST=https://raw.githubusercontent.com/$REPO/main/latest.txt
fi
URL_API=https://api.github.com/repos/$REPO/releases/latest

# Tudo fica dentro de principal() para que "curl | sh" leia o script inteiro
# antes de rodar qualquer coisa (um download cortado nao executa pela metade,
# e nenhum comando come o resto do script pela entrada padrao).
principal() {

VERSAO=
SIM=0
DESINSTALAR=0
SEM_ASSINATURA=0
SEM_POS=0
FORMATO=
TMP=

msg() { printf '%s\n' "lastro: $*"; }
aviso() { printf '%s\n' "lastro: AVISO: $*" >&2; }
morrer() { printf '%s\n' "lastro: ERRO: $*" >&2; exit 1; }

uso() {
  cat <<'EOT'
Instalador do Lastro (Linux e macOS)

uso: instalar.sh [opcoes]
  --versao X        instala a versao X (padrao: a mais recente)
  --desinstalar     remove o programa (dados e catalogos ficam)
  --sim             so' mostra o que faria (baixa e confere, nao instala)
  --formato F       forca o pacote: deb, rpm, tar, dmg
  --sem-pos         nao faz os passos de root do Linux (udev, grupo, hw.json)
  --sem-assinatura  instala sem conferir a assinatura (NAO recomendado)
  --ajuda           esta ajuda

Com curl | sh, passe opcoes assim: curl -fsSL URL | sh -s -- --versao 0.2.0
EOT
}

while [ $# -gt 0 ]; do
  case $1 in
    --versao) [ $# -ge 2 ] || morrer "--versao pede um valor"; VERSAO=$2; shift ;;
    --versao=*) VERSAO=${1#--versao=} ;;
    --formato) [ $# -ge 2 ] || morrer "--formato pede um valor"; FORMATO=$2; shift ;;
    --formato=*) FORMATO=${1#--formato=} ;;
    --sim) SIM=1 ;;
    --desinstalar) DESINSTALAR=1 ;;
    --sem-assinatura) SEM_ASSINATURA=1 ;;
    --sem-pos) SEM_POS=1 ;;
    -h|--ajuda|--help) uso; exit 0 ;;
    *) uso >&2; morrer "opcao desconhecida: $1" ;;
  esac
  shift
done

case $FORMATO in ''|deb|rpm|tar|dmg) ;; *) morrer "formato invalido: $FORMATO (use deb, rpm, tar ou dmg)" ;; esac

limpar() { [ -n "$TMP" ] && rm -rf "$TMP"; }
trap limpar EXIT
trap 'exit 130' INT TERM

tem() { command -v "$1" >/dev/null 2>&1; }

# --- root --------------------------------------------------------------------

EU=$(id -u)
if [ "$EU" = 0 ]; then
  USUARIO=${SUDO_USER:-}
  [ "$USUARIO" = root ] && USUARIO=
else
  USUARIO=$(id -un)
fi

# Mostra o comando e o roda como root (sudo ou doas), ou so' mostra em --sim.
como_root() {
  if [ "$SIM" = 1 ]; then
    msg "[sim] rodaria como root: $*"
    return 0
  fi
  if [ "$EU" = 0 ]; then
    msg "rodando: $*"
    "$@"
  elif tem sudo; then
    msg "rodando com sudo: $*"
    sudo "$@"
  elif tem doas; then
    msg "rodando com doas: $*"
    doas "$@"
  else
    morrer "este passo precisa de root e nao ha sudo nem doas: $*"
  fi
}

# Roda como o proprio usuario (ou so' mostra em --sim).
rodar() {
  if [ "$SIM" = 1 ]; then
    msg "[sim] rodaria: $*"
    return 0
  fi
  msg "rodando: $*"
  "$@"
}

# --- download ----------------------------------------------------------------

baixar() { # url destino
  case $1 in
    /*) cp "$1" "$2" ;;
    file://*) if tem curl; then curl -fsSL "$1" -o "$2"; else cp "${1#file://}" "$2"; fi ;;
    *)
      if tem curl; then
        curl -fsSL --retry 3 "$1" -o "$2"
      elif tem wget; then
        wget -q -O "$2" "$1"
      else
        morrer "preciso de curl ou wget para baixar"
      fi ;;
  esac
}

sha256() {
  if tem sha256sum; then sha256sum "$1" | awk '{print tolower($1)}'
  elif tem shasum; then shasum -a 256 "$1" | awk '{print tolower($1)}'
  elif tem openssl; then openssl dgst -sha256 -r "$1" | awk '{print tolower($1)}'
  else morrer "sem sha256sum, shasum ou openssl para conferir o pacote"; fi
}

# --- sistema -----------------------------------------------------------------

SO=$(uname -s)
# so' para testes: simula outro sistema (junto com --sim)
[ -n "${LASTRO_TESTE_SO:-}" ] && [ "$SIM" = 1 ] && SO=$LASTRO_TESTE_SO
case $SO in
  Linux) SO=linux ;;
  Darwin) SO=macos ;;
  *) morrer "sistema nao suportado: $SO (no Windows use instalar.ps1)" ;;
esac
case $(uname -m) in
  x86_64|amd64) ARQ=x86_64 ;;
  aarch64|arm64) ARQ=aarch64 ;;
  *) morrer "arquitetura nao suportada: $(uname -m)" ;;
esac

DISTRO_ID=
DISTRO_LIKE=
if [ "$SO" = linux ] && [ -r /etc/os-release ]; then
  DISTRO_ID=$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"' | head -n1)
  DISTRO_LIKE=$(sed -n 's/^ID_LIKE=//p' /etc/os-release | tr -d '"' | head -n1)
fi

formato_padrao() {
  if [ "$SO" = macos ]; then echo dmg; return; fi
  for x in $DISTRO_ID $DISTRO_LIKE; do
    case $x in
      debian|ubuntu) tem dpkg && { echo deb; return; } ;;
      fedora|rhel|centos|rocky|almalinux|suse|opensuse|opensuse-leap|opensuse-tumbleweed|sles)
        tem rpm && { echo rpm; return; } ;;
    esac
  done
  echo tar
}
[ -n "$FORMATO" ] || FORMATO=$(formato_padrao)

# --- desinstalar -------------------------------------------------------------

remover_tar_de() { # prefixo dados
  p=$1; d=$2
  for f in "$p/bin/lastro" "$p/bin/lastroctl" "$d/applications/lastro.desktop" \
    "$d/icons/hicolor/scalable/apps/lastro.svg"; do
    [ -e "$f" ] || [ -L "$f" ] && echo "$f"
  done
  for t in 16 22 24 32 48 64 128 256 512; do
    f=$d/icons/hicolor/${t}x$t/apps/lastro.png
    [ -e "$f" ] && echo "$f"
  done
  # arquivos de programa (versoes novas: lib/lastro; antigas: share/lastro, so'
  # estes dois arquivos, porque share/lastro e' tambem a pasta de dados)
  for f in "$p/lib/lastro/60-lastro-fita.rules" "$p/lib/lastro/doc/AVISO-LICENCA.txt" \
    "$p/lib/lastro/doc/DEPENDENCIAS_E_LICENCAS.md" "$p/lib/lastro/doc/FFMPEG-LICENCA.txt" \
    "$p/lib/lastro/ffmpeg" "$p/lib/lastro/ffprobe" "$p/lib/lastro/FFMPEG-VERSAO.txt" \
    "$d/lastro/60-lastro-fita.rules" \
    "$d/lastro/doc/AVISO-LICENCA.txt" "$d/lastro/doc/DEPENDENCIAS_E_LICENCAS.md"; do
    [ -e "$f" ] && echo "$f"
  done
}

desinstalar() {
  msg "desinstalando o Lastro (os dados do usuario e os catalogos NAO sao apagados)"
  achou=0
  if [ "$SO" = macos ]; then
    if [ -L /usr/local/bin/lastroctl ]; then
      achou=1; como_root rm -f /usr/local/bin/lastroctl
    fi
    if [ -d /Applications/Lastro.app ]; then
      achou=1
      if [ -w /Applications ]; then rodar rm -rf /Applications/Lastro.app
      else como_root rm -rf /Applications/Lastro.app; fi
    fi
  else
    if tem dpkg-query && dpkg-query -W -f='${Status}' lastro 2>/dev/null | grep -q 'ok installed'; then
      achou=1
      if tem apt-get; then como_root apt-get remove -y lastro; else como_root dpkg -r lastro; fi
    elif tem rpm && rpm -q lastro >/dev/null 2>&1; then
      achou=1
      if tem dnf; then como_root dnf remove -y lastro
      elif tem yum; then como_root yum remove -y lastro
      elif tem zypper; then como_root zypper --non-interactive remove lastro
      else como_root rpm -e lastro; fi
    fi
    # instalacao pelo tarball: no usuario (~/.local) e, se feita como root, em /usr/local
    lista=$(remover_tar_de "$HOME/.local" "${XDG_DATA_HOME:-$HOME/.local/share}")
    if [ -n "$lista" ]; then
      achou=1
      # shellcheck disable=SC2086
      rodar rm -f $lista
    fi
    lista=$(remover_tar_de /usr/local /usr/local/share)
    if [ -n "$lista" ]; then
      achou=1
      # shellcheck disable=SC2086
      como_root rm -f $lista
    fi
    if [ -f /etc/udev/rules.d/60-lastro-fita.rules ]; then
      como_root rm -f /etc/udev/rules.d/60-lastro-fita.rules
    fi
  fi
  [ "$achou" = 1 ] || msg "o Lastro nao parece instalado; nada a remover"
  msg "ficaram: dados do usuario (~/.local/share/lastro ou equivalente), catalogos,"
  msg "relatorios, /var/lib/lastro e a participacao no grupo tape."
  exit 0
}

[ "$DESINSTALAR" = 1 ] && desinstalar

# --- versao ------------------------------------------------------------------

TMP=$(mktemp -d 2>/dev/null || mktemp -d -t lastro) || morrer "mktemp falhou"
chmod 755 "$TMP"

if [ -z "$VERSAO" ]; then
  if baixar "$URL_LATEST" "$TMP/latest.txt" 2>/dev/null; then
    VERSAO=$(tr -d ' \r\n' < "$TMP/latest.txt")
  elif [ -z "${LASTRO_RELEASES_URL:-}" ] && baixar "$URL_API" "$TMP/api.json" 2>/dev/null; then
    VERSAO=$(sed -n 's/.*"tag_name"[^"]*"v\{0,1\}\([^"]*\)".*/\1/p' "$TMP/api.json" | head -n1)
  fi
  [ -n "$VERSAO" ] || morrer "nao consegui descobrir a versao mais recente; use --versao"
fi
VERSAO=${VERSAO#v}
case $VERSAO in
  [0-9]*) ;;
  *) morrer "versao invalida: $VERSAO" ;;
esac
case $VERSAO in *[!0-9A-Za-z.+~-]*) morrer "versao invalida: $VERSAO" ;; esac
URL_REL=$BASE/v$VERSAO
msg "versao $VERSAO, sistema $SO/$ARQ${DISTRO_ID:+ ($DISTRO_ID)}, pacote $FORMATO"

# --- assinatura --------------------------------------------------------------

baixar "$URL_REL/SHA256SUMS" "$TMP/SHA256SUMS" || morrer "nao achei SHA256SUMS em $URL_REL (a versao existe?)"
TEM_SIG=1
baixar "$URL_REL/SHA256SUMS.minisig" "$TMP/SHA256SUMS.minisig" 2>/dev/null || TEM_SIG=0

openssl_serve() {
  tem openssl || return 1
  case $(openssl version 2>/dev/null) in
    "OpenSSL 0"*|"OpenSSL 1"*|LibreSSL*|"") return 1 ;;
    OpenSSL*) ;;
    *) return 1 ;;
  esac
  openssl pkeyutl -help 2>&1 | grep -q rawin || return 1
  printf x | openssl dgst -blake2b512 >/dev/null 2>&1 || return 1
}

hex() { od -An -v -tx1 "$@" | tr -d ' \n'; }

# Confere uma assinatura minisign ("ED" pre-hash BLAKE2b-512, ou "Ed" legado)
# so' com openssl 3: assinatura do arquivo e assinatura global do comentario.
verificar_openssl() { # arquivo assinatura
  w=$TMP/sig
  mkdir -p "$w"
  printf '%s' "$CHAVE_PUB" | openssl base64 -d -A > "$w/pk.bin" 2>/dev/null || return 1
  [ "$(wc -c < "$w/pk.bin" | tr -d ' ')" = 42 ] || { aviso "chave publica malformada"; return 1; }
  [ "$(head -c 2 "$w/pk.bin")" = Ed ] || { aviso "chave publica nao e' Ed25519"; return 1; }
  sed -n 2p "$2" | openssl base64 -d -A > "$w/s.bin" 2>/dev/null || return 1
  [ "$(wc -c < "$w/s.bin" | tr -d ' ')" = 74 ] || { aviso "assinatura malformada"; return 1; }
  tc=$(sed -n 3p "$2")
  case $tc in "trusted comment: "*) ;; *) aviso "assinatura sem comentario confiavel"; return 1 ;; esac
  sed -n 4p "$2" | openssl base64 -d -A > "$w/g.bin" 2>/dev/null || return 1
  [ "$(wc -c < "$w/g.bin" | tr -d ' ')" = 64 ] || { aviso "assinatura global malformada"; return 1; }
  if [ "$(hex -j2 -N8 "$w/pk.bin")" != "$(hex -j2 -N8 "$w/s.bin")" ]; then
    aviso "a assinatura foi feita com outra chave"; return 1
  fi
  # SubjectPublicKeyInfo DER de Ed25519: prefixo fixo + 32 bytes da chave
  printf '\060\052\060\005\006\003\053\145\160\003\041\000' > "$w/pk.der"
  tail -c 32 "$w/pk.bin" >> "$w/pk.der"
  tail -c 64 "$w/s.bin" > "$w/sig64"
  case $(head -c 2 "$w/s.bin") in
    ED) openssl dgst -blake2b512 -binary "$1" > "$w/msg" || return 1 ;;
    Ed) cp "$1" "$w/msg" ;;
    *) aviso "algoritmo de assinatura desconhecido"; return 1 ;;
  esac
  openssl pkeyutl -verify -pubin -keyform DER -inkey "$w/pk.der" -rawin \
    -in "$w/msg" -sigfile "$w/sig64" >/dev/null 2>&1 || return 1
  cp "$w/sig64" "$w/msg2"
  printf '%s' "${tc#trusted comment: }" >> "$w/msg2"
  openssl pkeyutl -verify -pubin -keyform DER -inkey "$w/pk.der" -rawin \
    -in "$w/msg2" -sigfile "$w/g.bin" >/dev/null 2>&1 || return 1
}

# macOS traz LibreSSL (sem Ed25519 utilizavel aqui) e nao traz minisign: baixa
# o minisign oficial (github.com/jedisct1/minisign) e so' o usa se o SHA-256
# bater com o fixado aqui (conferido com a chave do autor do minisign).
MINISIGN_MAC_URL=${LASTRO_MINISIGN_ZIP_URL:-https://github.com/jedisct1/minisign/releases/download/0.12/minisign-0.12-macos.zip}
MINISIGN_MAC_SHA=89000b19535765f9cffc65a65d64a820f433ef6db8020667f7570e06bf6aac63
obter_minisign_mac() {
  msg "baixando o minisign oficial para conferir a assinatura ($MINISIGN_MAC_URL)" >&2
  baixar "$MINISIGN_MAC_URL" "$TMP/minisign.zip" || return 1
  h=$(sha256 "$TMP/minisign.zip")
  if [ "$h" != "$MINISIGN_MAC_SHA" ]; then
    aviso "SHA-256 do minisign baixado NAO CONFERE (esperado $MINISIGN_MAC_SHA, obtido $h)"
    return 1
  fi
  mkdir -p "$TMP/ms" && unzip -q -o "$TMP/minisign.zip" minisign -d "$TMP/ms" >/dev/null || return 1
  chmod 755 "$TMP/ms/minisign"
  echo "$TMP/ms/minisign"
}

conferir_assinatura() {
  MS=$(command -v minisign 2>/dev/null || true)
  if [ -z "$MS" ] && [ "$TEM_SIG" = 1 ] && [ "$SO" = macos ] && ! openssl_serve; then
    MS=$(obter_minisign_mac) || morrer "nao consegui obter um minisign confiavel; instale com 'brew install minisign'"
  fi
  if [ "$TEM_SIG" = 0 ]; then
    [ "$SEM_ASSINATURA" = 1 ] || morrer "a release nao tem SHA256SUMS.minisig; recusando (use --sem-assinatura por sua conta e risco)"
  elif [ -n "$MS" ]; then
    if "$MS" -Vm "$TMP/SHA256SUMS" -x "$TMP/SHA256SUMS.minisig" -P "$CHAVE_PUB" -q >/dev/null 2>&1; then
      msg "assinatura conferida (minisign)"; return 0
    fi
    morrer "ASSINATURA INVALIDA de SHA256SUMS: o arquivo foi alterado ou nao veio do Lastro. Nada foi instalado."
  elif openssl_serve; then
    if verificar_openssl "$TMP/SHA256SUMS" "$TMP/SHA256SUMS.minisig"; then
      msg "assinatura conferida (openssl, Ed25519)"; return 0
    fi
    morrer "ASSINATURA INVALIDA de SHA256SUMS: o arquivo foi alterado ou nao veio do Lastro. Nada foi instalado."
  elif [ "$SEM_ASSINATURA" = 0 ]; then
    morrer "nao ha como conferir a assinatura: instale o minisign (apt/dnf/brew install minisign) ou OpenSSL 3, ou rode com --sem-assinatura por sua conta e risco"
  fi
  aviso "=================================================================="
  aviso "  ASSINATURA NAO CONFERIDA (--sem-assinatura)."
  aviso "  So' o SHA-256 sera conferido, e ele vem do mesmo servidor."
  aviso "  Quem controlar o download pode trocar o pacote."
  aviso "=================================================================="
}
conferir_assinatura

# --- escolher e baixar o pacote ----------------------------------------------

nomes() { awk '{n=$2; sub(/^\*/,"",n); print n}' "$TMP/SHA256SUMS"; }

case $ARQ in x86_64) DEBARQ=amd64 ;; aarch64) DEBARQ=arm64 ;; esac
case $FORMATO in
  deb) PADRAO="^lastro_${VERSAO}[^_]*_${DEBARQ}\\.deb\$" ;;
  rpm) PADRAO="^lastro-${VERSAO}-[^-]*\\.${ARQ}\\.rpm\$" ;;
  tar) if [ "$SO" = macos ]; then PADRAO="^lastro-${VERSAO}-macos-(universal|$ARQ)\\.tar\\.gz\$"
       else PADRAO="^lastro-${VERSAO}-linux-${ARQ}\\.tar\\.gz\$"; fi ;;
  dmg) PADRAO="^lastro-${VERSAO}-macos-(universal|$ARQ)\\.dmg\$" ;;
esac
ARQUIVO=$(nomes | grep -E "$PADRAO" | head -n1)
if [ -z "$ARQUIVO" ] && [ "$SO" = macos ] && [ "$FORMATO" = dmg ]; then
  FORMATO=tar
  ARQUIVO=$(nomes | grep -E "^lastro-${VERSAO}-macos-(universal|$ARQ)\\.tar\\.gz\$" | head -n1)
fi
[ -n "$ARQUIVO" ] || morrer "a versao $VERSAO nao tem pacote $FORMATO para $SO/$ARQ (veja $URL_REL)"
case $ARQUIVO in */*|.*) morrer "nome de arquivo suspeito em SHA256SUMS: $ARQUIVO" ;; esac

msg "baixando $ARQUIVO"
baixar "$URL_REL/$ARQUIVO" "$TMP/$ARQUIVO" || morrer "falha ao baixar $URL_REL/$ARQUIVO"
chmod 644 "$TMP/$ARQUIVO"

ESPERADO=$(awk -v f="$ARQUIVO" '{n=$2; sub(/^\*/,"",n); if (n==f) {print tolower($1); exit}}' "$TMP/SHA256SUMS")
OBTIDO=$(sha256 "$TMP/$ARQUIVO" | tr 'A-F' 'a-f')
if [ -z "$ESPERADO" ] || [ "$ESPERADO" != "$OBTIDO" ]; then
  morrer "SHA-256 NAO CONFERE para $ARQUIVO (esperado ${ESPERADO:-?}, obtido $OBTIDO). Nada foi instalado."
fi
msg "SHA-256 conferido"

# --- instalar ----------------------------------------------------------------

LASTROCTL=
REGRA_TAR=

instalar_deb() {
  if tem apt-get; then
    como_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --allow-downgrades "$TMP/$ARQUIVO"
  else
    como_root dpkg -i "$TMP/$ARQUIVO"
  fi
  LASTROCTL=/usr/bin/lastroctl
}

instalar_rpm() {
  # A integridade ja foi garantida pela assinatura minisign de SHA256SUMS;
  # os .rpm do Lastro nao tem assinatura GPG propria.
  if tem dnf; then como_root dnf install -y --nogpgcheck "$TMP/$ARQUIVO"
  elif tem yum; then como_root yum install -y --nogpgcheck "$TMP/$ARQUIVO"
  elif tem zypper; then como_root zypper --non-interactive install --allow-unsigned-rpm "$TMP/$ARQUIVO"
  else como_root rpm -Uvh --replacepkgs "$TMP/$ARQUIVO"; fi
  LASTROCTL=/usr/bin/lastroctl
}

instalar_tar_linux() {
  mkdir -p "$TMP/x"
  tar -xzf "$TMP/$ARQUIVO" -C "$TMP/x" || morrer "tarball corrompido"
  dir=$(find "$TMP/x" -mindepth 1 -maxdepth 1 -type d | head -n1)
  [ -f "$dir/install.sh" ] || morrer "tarball sem install.sh"
  if [ "$EU" = 0 ]; then
    rodar env PREFIXO=/usr/local XDG_DATA_HOME=/usr/local/share sh "$dir/install.sh"
    LASTROCTL=/usr/local/bin/lastroctl
  else
    rodar sh "$dir/install.sh"
    LASTROCTL=$HOME/.local/bin/lastroctl
  fi
  for r in "$dir/share/lastro/60-lastro-fita.rules" "$dir/lib/lastro/60-lastro-fita.rules"; do
    [ -f "$r" ] && REGRA_TAR=$r
  done
}

instalar_mac() {
  mkdir -p "$TMP/x"
  if [ "$FORMATO" = dmg ]; then
    [ "$SIM" = 1 ] || tem hdiutil || morrer "hdiutil nao encontrado"
    ponto=$TMP/montado
    mkdir -p "$ponto"
    rodar hdiutil attach "$TMP/$ARQUIVO" -nobrowse -readonly -mountpoint "$ponto" -quiet
    origem=$ponto
  else
    tar -xzf "$TMP/$ARQUIVO" -C "$TMP/x" || morrer "tarball corrompido"
    origem=$(dirname "$(find "$TMP/x" -maxdepth 3 -type d -name Lastro.app | head -n1)")
  fi
  if [ "$SIM" = 0 ]; then
    [ -d "$origem/Lastro.app" ] || morrer "o pacote nao tem Lastro.app"
  fi
  if [ -w /Applications ]; then exe=rodar; else exe=como_root; fi
  $exe rm -rf /Applications/Lastro.app
  $exe cp -R "$origem/Lastro.app" /Applications/
  if [ "$SIM" = 1 ] || [ -f "$origem/lastroctl" ]; then
    $exe cp "$origem/lastroctl" /Applications/Lastro.app/Contents/MacOS/lastroctl
    $exe chmod 755 /Applications/Lastro.app/Contents/MacOS/lastroctl
  fi
  $exe xattr -dr com.apple.quarantine /Applications/Lastro.app 2>/dev/null || true
  [ "$FORMATO" = dmg ] && rodar hdiutil detach "$ponto" -quiet
  if [ -d /usr/local/bin ] && [ -w /usr/local/bin ]; then
    rodar ln -sf /Applications/Lastro.app/Contents/MacOS/lastroctl /usr/local/bin/lastroctl
  else
    como_root mkdir -p /usr/local/bin
    como_root ln -sf /Applications/Lastro.app/Contents/MacOS/lastroctl /usr/local/bin/lastroctl
  fi
  LASTROCTL=/Applications/Lastro.app/Contents/MacOS/lastroctl
}

case $FORMATO in
  deb) instalar_deb ;;
  rpm) instalar_rpm ;;
  tar) if [ "$SO" = macos ]; then instalar_mac; else instalar_tar_linux; fi ;;
  dmg) instalar_mac ;;
esac

# --- pos-instalacao (Linux, root) --------------------------------------------

# Ferramentas de administracao ficam em sbin, que o PATH de usuario comum do
# Debian nao inclui.
sbin() {
  for d in $(printf '%s' "$PATH" | tr ':' ' ') /usr/sbin /sbin /usr/bin /bin; do
    [ -x "$d/$1" ] && { echo "$d/$1"; return 0; }
  done
  return 1
}

pos_linux() {
  msg "passos de root do Linux (acesso as unidades de fita e licenca)"
  if [ -n "$REGRA_TAR" ]; then
    como_root install -D -m 644 "$REGRA_TAR" /etc/udev/rules.d/60-lastro-fita.rules \
      || aviso "nao consegui instalar a regra udev"
  fi
  if u=$(sbin udevadm); then
    como_root "$u" control --reload-rules 2>/dev/null || aviso "udev nao recarregou (sem udev rodando?)"
    como_root "$u" trigger --subsystem-match=scsi_tape --subsystem-match=scsi_generic 2>/dev/null || true
  fi
  if ! getent group tape >/dev/null 2>&1; then
    if g=$(sbin groupadd); then como_root "$g" -r tape || aviso "nao consegui criar o grupo tape"
    else aviso "sem groupadd; crie o grupo tape a mao"; fi
  fi
  if [ -n "$USUARIO" ]; then
    if id -nG "$USUARIO" 2>/dev/null | tr ' ' '\n' | grep -qx tape; then
      msg "o usuario $USUARIO ja esta no grupo tape"
    elif um=$(sbin usermod); then
      if como_root "$um" -aG tape "$USUARIO"; then
        msg "usuario $USUARIO incluido no grupo tape: abra uma nova sessao para valer"
      else
        aviso "nao consegui incluir $USUARIO no grupo tape"
      fi
    else
      aviso "sem usermod; inclua $USUARIO no grupo tape a mao"
    fi
  else
    msg "rodando como root sem SUDO_USER: nenhum usuario incluido no grupo tape"
  fi
  if [ "$SIM" = 1 ] && [ ! -x "$LASTROCTL" ]; then
    msg "[sim] gravaria /var/lib/lastro/hw.json com 'lastroctl licenca gravar-hw', se a versao tiver esse comando"
  elif [ -x "$LASTROCTL" ] && "$LASTROCTL" ajuda 2>/dev/null | grep -Eq 'licenca|licença'; then
    como_root "$LASTROCTL" licenca gravar-hw || aviso "lastroctl licenca gravar-hw falhou; o assistente do aplicativo pode refazer"
  else
    msg "esta versao nao tem 'lastroctl licenca gravar-hw'; pulando hw.json"
  fi
}

if [ "$SO" = linux ] && [ "$SEM_POS" = 0 ]; then
  pos_linux
fi

if [ "$SIM" = 1 ]; then
  msg "fim da simulacao: nada foi instalado"
else
  msg "Lastro $VERSAO instalado. Abra \"Lastro\" no menu de aplicativos ou rode: lastroctl ajuda"
  if [ "$FORMATO" = tar ] && [ "$SO" = linux ] && [ "$EU" != 0 ]; then
    case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) aviso "$HOME/.local/bin nao esta no PATH" ;; esac
  fi
  if [ "$SO" = macos ]; then
    msg "o app nao e' assinado pela Apple: se o macOS recusar, clique com o botao direito > Abrir"
  fi
fi
}

principal "$@"
