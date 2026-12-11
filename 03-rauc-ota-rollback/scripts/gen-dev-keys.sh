#!/usr/bin/env bash
# Development PKI for RAUC bundle signing:
#
#   ca.key.pem / ca.cert.pem            self-signed development CA (10 years).
#                                       ca.cert.pem is the device keyring
#                                       (/etc/rauc/ca.cert.pem).
#   signing.key.pem / signing.cert.pem  leaf certificate issued by the CA, used
#                                       by `rauc bundle` to sign updates.
#
# Private keys never leave pki/ (git-ignored). A production setup keeps the CA
# key offline/in an HSM and uses separate dev/release keyrings.
# Usage: gen-dev-keys.sh <pki-dir>     (does nothing if the keys already exist)
set -euo pipefail
dir=${1:?usage: gen-dev-keys.sh <pki-dir>}
mkdir -p "$dir"
cd "$dir"

if [[ -f ca.cert.pem && -f signing.cert.pem && -f signing.key.pem ]]; then
    echo "dev keys already exist in $dir (delete them to regenerate)"
    exit 0
fi

umask 077   # private keys readable by the owner only

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout ca.key.pem -out ca.cert.pem -days 3650 \
    -subj "/O=arm64-embedded-debian-ota/CN=Development RAUC CA" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "subjectKeyIdentifier=hash"

openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout signing.key.pem -out signing.csr.pem \
    -subj "/O=arm64-embedded-debian-ota/CN=Development bundle signing"

cat > signing.ext <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid
EOF
openssl x509 -req -in signing.csr.pem -CA ca.cert.pem -CAkey ca.key.pem \
    -CAcreateserial -days 1825 -extfile signing.ext -out signing.cert.pem
rm -f signing.csr.pem signing.ext

chmod 644 ca.cert.pem signing.cert.pem
openssl verify -CAfile ca.cert.pem signing.cert.pem
echo "dev PKI created in $dir"
