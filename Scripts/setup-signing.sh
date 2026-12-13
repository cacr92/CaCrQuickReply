#!/bin/bash
# Creates a self-signed code signing identity for local builds.
# TCC grants are anchored to the code signature; ad-hoc signatures change cdhash
# on every build and silently invalidate the accessibility permission, while a
# fixed certificate keeps the designated requirement stable across rebuilds.
set -euo pipefail

NAME="QuickReply Self-Signed"
DIR="$HOME/Library/Application Support/QuickReplySigning"

# codesign needs an identity (certificate *and* private key), not just a
# certificate; a certificate left without its key must not count as ready.
# A self-signed identity reports CSSMERR_TP_NOT_TRUSTED, so the valid-only
# (-v) list is always empty; match every code signing identity instead.
if security find-identity -p codesigning | grep -qF "$NAME"; then
    echo "签名身份已存在: $NAME"
    exit 0
fi
if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "检测到同名证书但缺少可用私钥，将重新创建签名身份: $NAME" >&2
fi

mkdir -p "$DIR"
# The p12 only lives for this import; a per-run random password avoids a
# hardcoded secret in the script, shell history and process arguments.
P12_PASSWORD="$(openssl rand -base64 24)"
export P12_PASSWORD
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -keyout "$DIR/signing.key" -out "$DIR/signing.crt" \
    -subj "/CN=$NAME/O=QuickReply" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
chmod 600 "$DIR/signing.key"
# OpenSSL 3 defaults to PBES2/AES, which macOS `security import` rejects unless
# the legacy algorithms are enabled; LibreSSL (the system openssl) has no
# -legacy flag and already writes RC2/3DES, so probe instead of guessing.
LEGACY_FLAG=""
if openssl pkcs12 -export -legacy -help >/dev/null 2>&1; then
    LEGACY_FLAG="-legacy"
fi
# Unquoted on purpose: empty on LibreSSL, a single flag on OpenSSL 3.
openssl pkcs12 -export $LEGACY_FLAG -out "$DIR/identity.p12" \
    -inkey "$DIR/signing.key" -in "$DIR/signing.crt" \
    -passout env:P12_PASSWORD -name "$NAME"
security import "$DIR/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
    -P "$P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
rm -f "$DIR/identity.p12"
unset P12_PASSWORD
if ! security find-identity -p codesigning | grep -qF "$NAME"; then
    echo "签名身份创建后仍不可用，请检查钥匙串中的私钥与信任设置: $NAME" >&2
    exit 1
fi
echo "已创建签名证书: ${NAME}（私钥位于 ${DIR}，请勿提交到仓库）"
