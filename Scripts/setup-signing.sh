#!/bin/bash
# Creates a self-signed code signing identity for local builds.
# TCC grants are anchored to the code signature; ad-hoc signatures change cdhash
# on every build and silently invalidate the accessibility permission, while a
# fixed certificate keeps the designated requirement stable across rebuilds.
set -euo pipefail

NAME="QuickReply Self-Signed"
DIR="$HOME/Library/Application Support/QuickReplySigning"

if security find-certificate -c "$NAME" >/dev/null 2>&1; then
    echo "签名证书已存在: $NAME"
    exit 0
fi

mkdir -p "$DIR"
openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -keyout "$DIR/quickreply-signing.key" -out "$DIR/quickreply-signing.crt" \
    -subj "/CN=$NAME/O=QuickReply" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
openssl pkcs12 -export -legacy -out "$DIR/identity.p12" \
    -inkey "$DIR/quickreply-signing.key" -in "$DIR/quickreply-signing.crt" \
    -passout pass:quickreply -name "$NAME"
security import "$DIR/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
    -P quickreply -T /usr/bin/codesign -T /usr/bin/security
rm -f "$DIR/identity.p12"
echo "已创建签名证书: $NAME（私钥位于 $DIR，请勿提交到仓库）"
