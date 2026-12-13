#!/bin/bash
NGINX_DEFAULT_CONF="/etc/nginx/conf.d/default.conf"

die() {
  echo "entrypoint: $*" >&2
  exit 1
}

# The JSON templates use http_clients / default_http_client, which need
# 1.14.0 or newer.
MIN_VER="1.14.0"

# version_at_least VERSION: true when VERSION >= MIN_VER.
version_at_least() {
  local v="${1%%-*}" major minor patch min_major min_minor min_patch
  IFS=. read -r major minor patch <<< "$v"
  IFS=. read -r min_major min_minor min_patch <<< "$MIN_VER"
  major=${major:-0}; minor=${minor:-0}; patch=${patch:-0}
  [ "$major" -gt "$min_major" ] && return 0
  [ "$major" -lt "$min_major" ] && return 1
  [ "$minor" -gt "$min_minor" ] && return 0
  [ "$minor" -lt "$min_minor" ] && return 1
  [ "$patch" -ge "$min_patch" ]
}

# Random process name, so the core does not show up as "sing-box".
XPID=$(tr -dc 'A-Za-z0-9' </dev/urandom | head -c 8)
[ -n "$XPID" ] || die "could not generate a random name"

WORK_DIR=$(mktemp -d) || die "could not create a temporary directory"
ARCHIVE="$WORK_DIR/core.tar.gz"

# Exactly one download happens:
# - CORE_URL set: download from CORE_URL only (e.g. a local/internal mirror
#   when the server cannot reach GitHub). VER is not used at all.
# - CORE_URL empty: download exactly the version in VER (the latest release
#   when VER is empty) from the official GitHub releases. The base image is
#   Alpine (musl), so this is the musl build.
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
  version_at_least "$VER" \
    || die "VER=$VER is too old: the config requires sing-box $MIN_VER or newer; set VER to $MIN_VER or newer"

  case "$(uname -m)" in
    x86_64|amd64)   ARCH="amd64" ;;
    aarch64|arm64)  ARCH="arm64" ;;
    armv7l|armv7)   ARCH="armv7" ;;
    *) die "unsupported architecture: $(uname -m); set CORE_URL manually" ;;
  esac

  DOWNLOAD_URL="https://github.com/SagerNet/sing-box/releases/download/v${VER}/sing-box-${VER}-linux-${ARCH}-musl.tar.gz"
fi

echo "Downloading core from: $DOWNLOAD_URL"
wget -O "$ARCHIVE" "$DOWNLOAD_URL" --no-check-certificate \
  || die "could not download the sing-box core from: $DOWNLOAD_URL"

mkdir -p "$WORK_DIR/extracted" || die "could not create the extraction directory"
tar -xf "$ARCHIVE" -C "$WORK_DIR/extracted" || die "could not extract the sing-box core archive"

# The archive layout depends on the variant (and on CORE_URL), so locate
# the binary instead of assuming a directory name.
CORE_BIN=$(find "$WORK_DIR/extracted" -type f -name sing-box | head -n 1)
[ -n "$CORE_BIN" ] || die "sing-box binary not found in the downloaded archive"

cp "$CORE_BIN" "./$XPID" || die "could not install the sing-box core"
chmod a+x "./$XPID"

# Keep libcronet.so next to the binary when the archive ships it.
CORE_DIR=$(dirname "$CORE_BIN")
if [ -f "$CORE_DIR/libcronet.so" ]; then
  cp "$CORE_DIR/libcronet.so" ./libcronet.so
fi

rm -rf "$WORK_DIR"

# Fail here with a clear message instead of crash-looping on exec, and
# enforce the minimum version on the downloaded core itself, which also
# covers CORE_URL (where VER is unknown before the download).
CORE_VERSION_OUTPUT=$("./$XPID" version 2>&1) \
  || die "the downloaded core cannot run on this system (wrong libc/architecture?); check VER/CORE_URL"
CORE_VER=$(printf '%s\n' "$CORE_VERSION_OUTPUT" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n 1)
[ -n "$CORE_VER" ] || die "could not determine the downloaded core version; check VER/CORE_URL"
version_at_least "$CORE_VER" \
  || die "the downloaded core is sing-box $CORE_VER, which is too old: the config requires $MIN_VER or newer; provide a newer core via VER or CORE_URL"
echo "Using sing-box core $CORE_VER"

if [ "$IRAN_ACCESS" = "true" ]; then
  cp ./config.template.iran-access.json config.json
else
  cp ./config.template.json config.json
fi
cp ./nginx.template.conf "$NGINX_DEFAULT_CONF"

if [ -z "$IRAN_DNS_ALL" ]; then
  IRAN_DNS_ALL="217.218.127.127"
fi

if [ -z "$IRAN_DNS_RESOLVER" ]; then
  IRAN_DNS_RESOLVER="217.218.155.155"
fi

sed -i "s/UUID/$UUID/g" config.json
sed -i "s~IRAN_DNS_ALL~$IRAN_DNS_ALL~g" config.json
sed -i "s~IRAN_DNS_RESOLVER~$IRAN_DNS_RESOLVER~g" config.json
sed -i "s/UUID/$UUID/g" "$NGINX_DEFAULT_CONF"

if [ -z "$JDOMAIN" ]; then
  JDOMAIN=$(curl -s4m6 ip.sb -k)
fi

vless_ws="vless://${UUID}@${JDOMAIN}:443?encryption=none&security=tls&sni=$JDOMAIN&type=ws&host=${JDOMAIN}&path=/$UUID-vl#vless-ws-${JDOMAIN}"
vless_hu="vless://${UUID}@${JDOMAIN}:443?encryption=none&security=tls&sni=$JDOMAIN&type=httpupgrade&host=${JDOMAIN}&path=%2F$UUID-vl-hu#vless-httpupgrade-${JDOMAIN}"
vless_grpc="vless://${UUID}@${JDOMAIN}:443?encryption=none&security=tls&sni=$JDOMAIN&type=grpc&serviceName=$UUID-vl-grpc&mode=gun&alpn=h2#vless-grpc-${JDOMAIN}"
trojan_ws="trojan://${UUID}@${JDOMAIN}:443?security=tls&type=ws&host=${JDOMAIN}&path=/$UUID-tr&sni=$JDOMAIN#trojan-ws-${JDOMAIN}"
trojan_hu="trojan://${UUID}@${JDOMAIN}:443?security=tls&type=httpupgrade&host=${JDOMAIN}&path=%2F$UUID-tr-hu&sni=$JDOMAIN#trojan-httpupgrade-${JDOMAIN}"
trojan_grpc="trojan://${UUID}@${JDOMAIN}:443?security=tls&type=grpc&serviceName=$UUID-tr-grpc&mode=gun&alpn=h2&sni=$JDOMAIN#trojan-grpc-${JDOMAIN}"

cat > log << EOF
Normal configs:
----------------------------------------------------------------
Vless+ws+tls
${vless_ws}

----------------------------------------------------------------
Vless+httpupgrade+tls
${vless_hu}

----------------------------------------------------------------
Vless+grpc+tls
${vless_grpc}

----------------------------------------------------------------
Trojan+ws+tls
${trojan_ws}

----------------------------------------------------------------
Trojan+httpupgrade+tls
${trojan_hu}

----------------------------------------------------------------
Trojan+grpc+tls
${trojan_grpc}

----------------------------------------------------------------
use cat log to print configs

EOF

cat log to print configs

EOF

cat log

nginx
exec "./$XPID" run -c ./config.json
