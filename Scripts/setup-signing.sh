#!/bin/bash
# Creates a self-signed code signing identity for local builds.
# TCC grants are anchored to the code signature; ad-hoc signatures change cdhash
# on every build and silently invalidate the accessibility permission, while a
# fixed certificate keeps the designated requirement stable across rebuilds.
set -euo pipefail

NAME="QuickReply Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
if [[ "${1:-}" == "--ui-keychain" ]]; then
    [[ "$(/usr/sbin/sysctl -n hw.model)" =~ ^VirtualMac[0-9]+,[0-9]+$ ]] &&
        [[ "$(pwd -P)" =~ ^/private/tmp/macos-tests\.cacrquickreply\.[a-zA-Z0-9]+$ ]] || exit 2
    KEYCHAIN="$PWD/ui-signing.keychain-db"
    [[ -f "$KEYCHAIN" ]] || exit 2
elif [[ "$#" != 0 && "$1" != --check-only ]]; then
    exit 2
fi

# codesign needs an identity (certificate *and* private key), not just a
# certificate; a certificate left without its key must not count as ready.
# A self-signed identity reports CSSMERR_TP_NOT_TRUSTED, so the valid-only
# (-v) list is always empty; match every code signing identity instead.
has_identity() {
    security find-identity -p codesigning | grep -F "\"$NAME\"" >/dev/null
}

if [[ "${1:-}" == --check-only ]]; then
    if has_identity; then
        echo "$NAME"
        exit 0
    fi
    echo "错误：缺少签名身份 $NAME，请先运行 Scripts/setup-signing.sh。" >&2
    exit 1
fi
if has_identity; then
    echo "签名身份已存在: $NAME"
    exit 0
fi
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "检测到同名证书但缺少可用私钥，将重新创建签名身份: $NAME" >&2
fi

# Only the imported keychain identity should outlive this invocation.
umask 077
DIR="$(mktemp -d "${TMPDIR:-/tmp}/quickreply-signing.XXXXXX")"
cleanup() {
    rm -f "$DIR/identity.p12" "$DIR/signing.key" "$DIR/signing.crt"
    rmdir "$DIR"
}
trap cleanup EXIT
P12_PASSWORD="$(openssl rand -base64 24)"
export P12_PASSWORD
# A guest uses its own stable test identity. Local signing material is temporary.
KEY_DIR="$DIR"
if [[ "${1:-}" == --ui-keychain ]]; then
    KEY_DIR="$HOME/Library/Application Support/CaCrQuickReply-UI/Signing"
    mkdir -p "$KEY_DIR"
fi
if [[ ! -s "$KEY_DIR/signing.key" || ! -s "$KEY_DIR/signing.crt" ]]; then
    openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
        -keyout "$KEY_DIR/signing.key" -out "$KEY_DIR/signing.crt" \
        -subj "/CN=$NAME/O=QuickReply" \
        -addext "basicConstraints=critical,CA:false" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
fi
chmod 600 "$KEY_DIR/signing.key"
# OpenSSL 3 defaults to PBES2/AES, which macOS `security import` rejects unless
# the legacy algorithms are enabled; LibreSSL (the system openssl) has no
# -legacy flag and already writes RC2/3DES, so probe instead of guessing.
LEGACY_FLAG=""
if openssl pkcs12 -export -legacy -help >/dev/null 2>&1; then
    LEGACY_FLAG="-legacy"
fi
# Unquoted on purpose: empty on LibreSSL, a single flag on OpenSSL 3.
openssl pkcs12 -export $LEGACY_FLAG -out "$DIR/identity.p12" \
    -inkey "$KEY_DIR/signing.key" -in "$KEY_DIR/signing.crt" \
    -passout env:P12_PASSWORD -name "$NAME"
security import "$DIR/identity.p12" -k "$KEYCHAIN" \
    -P "$P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
unset P12_PASSWORD
if ! has_identity; then
    echo "签名身份创建后仍不可用，请检查钥匙串中的私钥与信任设置: $NAME" >&2
    exit 1
fi
echo "已将签名身份导入指定钥匙串：${NAME}"
