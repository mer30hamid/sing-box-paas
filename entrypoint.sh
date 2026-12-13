#!/bin/bash
NGINX_DEFAULT_CONF="/etc/nginx/conf.d/default.conf"

die() {
  echo "entrypoint: $*" >&2
  exit 1
}

# The sing-box JSON templates use http_clients / default_http_client,
# which need 1.14.0 or newer. The Xray templates use XHTTP packet-up.
MIN_VER="1.14.0"
MIN_XVER="25.1.1"

# version_at_least VERSION MINIMUM: true when VERSION >= MINIMUM.
version_at_least() {
  local v="${1%%-*}" min="$2" major minor patch min_major min_minor min_patch
  IFS=. read -r major minor patch <<< "$v"
  IFS=. read -r min_major min_minor min_patch <<< "$min"
  major=${major:-0}; minor=${minor:-0}; patch=${patch:-0}
  [ "$major" -gt "$min_major" ] && return 0
  [ "$major" -lt "$min_major" ] && return 1
  [ "$minor" -gt "$min_minor" ] && return 0
  [ "$minor" -lt "$min_minor" ] && return 1
  [ "$patch" -ge "$min_patch" ]
}

random_name() {
  tr -dc 'A-Za-z0-9' </dev/urandom | head -c 8
}

# Random process names, so the cores do not show up as "sing-box"/"xray".
XPID=$(random_name)
XNAME=$(random_name)
[ -n "$XPID" ] && [ -n "$XNAME" ] && [ "$XPID" != "$XNAME" ] \
  || die "could not generate random names"

case "$(uname -m)" in
  x86_64|amd64)   ARCH="amd64"; XARCH="64" ;;
  aarch64|arm64)  ARCH="arm64"; XARCH="arm64-v8a" ;;
  armv7l|armv7)   ARCH="armv7"; XARCH="arm32-v7a" ;;
  *) die "unsupported architecture: $(uname -m); set CORE_URL/XRAY_URL manually" ;;
esac

WORK_DIR=$(mktemp -d) || die "could not create a temporary directory"
trap 'rm -rf "$WORK_DIR"' EXIT

# Exactly one download per core happens:
# - CORE_URL / XRAY_URL set: download from that URL only (e.g. a
#   local/internal mirror when the server cannot reach GitHub).
#   VER / XVER is not used at all.
# - Otherwise: download exactly the version in VER / XVER (the latest
#   release when empty) from the official GitHub releases. The base
#   image is Alpine (musl), so sing-box uses the musl build; Xray is
#   a static binary and runs as-is.

# --- sing-box core ---------------------------------------------------
if [ -n "$CORE_URL" ]; then
  DOWNLOAD_URL="$CORE_URL"
else
  if [ -z "$VER" ]; then
    VER=$(curl -Ls "https://api.github.com/repos/SagerNet/sing-box/releases/latest" \
      | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
    [ -n "$VER" ] || die "could not determine the latest sing-box version; set VER or CORE_URL"
  fi
  VER="${VER#v}"

  # Reject a too-old VER before downloading anything.
  case "$VER" in
    *[!0-9.-]*|*..*|.*|*.) die "invalid VER: $VER (expected a version like $MIN_VER or newer)" ;;
  esac
  version_at_least "$VER" "$MIN_VER" \
    || die "VER=$VER is too old: the config requires sing-box $MIN_VER or newer; set VER to $MIN_VER or newer"

  DOWNLOAD_URL="https://github.com/SagerNet/sing-box/releases/download/v${VER}/sing-box-${VER}-linux-${ARCH}-musl.tar.gz"
fi

echo "Downloading sing-box core from: $DOWNLOAD_URL"
wget -O "$WORK_DIR/core.tar.gz" "$DOWNLOAD_URL" --no-check-certificate \
  || die "could not download the sing-box core from: $DOWNLOAD_URL"

mkdir -p "$WORK_DIR/sing-box" || die "could not create the extraction directory"
tar -xf "$WORK_DIR/core.tar.gz" -C "$WORK_DIR/sing-box" \
  || die "could not extract the sing-box core archive"

# The archive layout depends on the variant (and on CORE_URL), so locate
# the binary instead of assuming a directory name.
CORE_BIN=$(find "$WORK_DIR/sing-box" -type f -name sing-box | head -n 1)
[ -n "$CORE_BIN" ] || die "sing-box binary not found in the downloaded archive"

cp "$CORE_BIN" "./$XPID" || die "could not install the sing-box core"
chmod a+x "./$XPID"

# Keep libcronet.so next to the binary when the archive ships it.
CORE_DIR=$(dirname "$CORE_BIN")
if [ -f "$CORE_DIR/libcronet.so" ]; then
  cp "$CORE_DIR/libcronet.so" ./libcronet.so
fi

# Fail here with a clear message instead of crash-looping on exec, and
# enforce the minimum version on the downloaded core itself, which also
# covers CORE_URL (where VER is unknown before the download).
CORE_VERSION_OUTPUT=$("./$XPID" version 2>&1) \
  || die "the downloaded sing-box core cannot run on this system (wrong libc/architecture?); check VER/CORE_URL"
CORE_VER=$(printf '%s\n' "$CORE_VERSION_OUTPUT" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
[ -n "$CORE_VER" ] || die "could not determine the downloaded sing-box version; check VER/CORE_URL"
version_at_least "$CORE_VER" "$MIN_VER" \
  || die "the downloaded core is sing-box $CORE_VER, which is too old: the config requires $MIN_VER or newer; provide a newer core via VER or CORE_URL"
echo "Using sing-box core $CORE_VER"

# --- Xray core (XHTTP) ------------------------------------------------
if [ -n "$XRAY_URL" ]; then
  XDOWNLOAD_URL="$XRAY_URL"
else
  if [ -z "$XVER" ]; then
    XVER=$(curl -Ls "https://api.github.com/repos/XTLS/Xray-core/releases/latest" \
      | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
    [ -n "$XVER" ] || die "could not determine the latest Xray version; set XVER or XRAY_URL"
  fi
  XVER="${XVER#v}"

  case "$XVER" in
    *[!0-9.-]*|*..*|.*|*.) die "invalid XVER: $XVER (expected a version like $MIN_XVER or newer)" ;;
  esac
  version_at_least "$XVER" "$MIN_XVER" \
    || die "XVER=$XVER is too old: the config requires Xray $MIN_XVER or newer; set XVER to $MIN_XVER or newer"

  XDOWNLOAD_URL="https://github.com/XTLS/Xray-core/releases/download/v${XVER}/Xray-linux-${XARCH}.zip"
fi

echo "Downloading Xray core from: $XDOWNLOAD_URL"
wget -O "$WORK_DIR/xray.zip" "$XDOWNLOAD_URL" --no-check-certificate \
  || die "could not download the Xray core from: $XDOWNLOAD_URL"

mkdir -p "$WORK_DIR/xray" || die "could not create the extraction directory"
unzip -o -q "$WORK_DIR/xray.zip" -d "$WORK_DIR/xray" \
  || die "could not extract the Xray core archive"

XRAY_BIN=$(find "$WORK_DIR/xray" -type f -name xray | head -n 1)
[ -n "$XRAY_BIN" ] || die "xray binary not found in the downloaded archive"

cp "$XRAY_BIN" "./$XNAME" || die "could not install the Xray core"
chmod a+x "./$XNAME"

# Routing data files shipped in the archive, kept next to the binary.
XRAY_DIR=$(dirname "$XRAY_BIN")
for dat in geoip.dat geosite.dat; do
  if [ -f "$XRAY_DIR/$dat" ]; then
    cp "$XRAY_DIR/$dat" "./$dat"
  fi
done

XRAY_VERSION_OUTPUT=$("./$XNAME" version 2>&1) \
  || die "the downloaded Xray core cannot run on this system (wrong architecture?); check XVER/XRAY_URL"
XRAY_VER=$(printf '%s\n' "$XRAY_VERSION_OUTPUT" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
[ -n "$XRAY_VER" ] || die "could not determine the downloaded Xray version; check XVER/XRAY_URL"
version_at_least "$XRAY_VER" "$MIN_XVER" \
  || die "the downloaded core is Xray $XRAY_VER, which is too old: the config requires $MIN_XVER or newer; provide a newer core via XVER or XRAY_URL"
echo "Using Xray core $XRAY_VER"

# --- configs ----------------------------------------------------------
if [ "$IRAN_ACCESS" = "true" ]; then
  cp ./config.template.iran-access.json config.json
  cp ./xray.template.iran-access.json xray.json
else
  cp ./config.template.json config.json
  cp ./xray.template.json xray.json
fi
cp ./nginx.template.conf "$NGINX_DEFAULT_CONF"

if [ -z "$IRAN_DNS_ALL" ]; then
  IRAN_DNS_ALL="217.218.127.127"
fi

if [ -z "$IRAN_DNS_RESOLVER" ]; then
  IRAN_DNS_RESOLVER="217.218.155.155"
fi

sed -i "s/UUID/$UUID/g" config.json xray.json
sed -i "s~IRAN_DNS_ALL~$IRAN_DNS_ALL~g" config.json xray.json
sed -i "s~IRAN_DNS_RESOLVER~$IRAN_DNS_RESOLVER~g" config.json xray.json
sed -i "s/UUID/$UUID/g" "$NGINX_DEFAULT_CONF"

if [ -z "$JDOMAIN" ]; then
  JDOMAIN=$(curl -s4m6 ip.sb -k)
fi

vless_xh="vless://${UUID}@${JDOMAIN}:443?encryption=none&security=tls&sni=$JDOMAIN&type=xhttp&host=${JDOMAIN}&path=%2F$UUID-vl-xh&mode=packet-up#vless-xhttp-${JDOMAIN}"
trojan_xh="trojan://${UUID}@${JDOMAIN}:443?security=tls&type=xhttp&host=${JDOMAIN}&path=%2F$UUID-tr-xh&mode=packet-up&sni=$JDOMAIN#trojan-xhttp-${JDOMAIN}"
vless_ws="vless://${UUID}@${JDOMAIN}:443?encryption=none&security=tls&sni=$JDOMAIN&type=ws&host=${JDOMAIN}&path=/$UUID-vl#vless-ws-${JDOMAIN}"
trojan_ws="trojan://${UUID}@${JDOMAIN}:443?security=tls&type=ws&host=${JDOMAIN}&path=/$UUID-tr&sni=$JDOMAIN#trojan-ws-${JDOMAIN}"

cat > log << EOF
Normal configs:
----------------------------------------------------------------
Vless+xhttp+tls
${vless_xh}

----------------------------------------------------------------
Trojan+xhttp+tls
${trojan_xh}

----------------------------------------------------------------
Vless+ws+tls
${vless_ws}

----------------------------------------------------------------
Trojan+ws+tls
${trojan_ws}

----------------------------------------------------------------
use cat log to print configs

EOF

cat log

nginx

# Both cores run under random names; if either exits, the container
# exits too so the restart policy brings everything back together.
XRAY_LOCATION_ASSET="$PWD" "./$XNAME" run -c ./xray.json &
"./$XPID" run -c ./config.json &
trap 'kill $(jobs -p) 2>/dev/null' TERM INT
wait -n
exit $?
