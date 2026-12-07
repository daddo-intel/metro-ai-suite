#!/bin/bash -e

generate_reid_certificates() (
    set -e
    local secrets_dir cert_dir temp_dir file
    secrets_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/src/secrets"
    cert_dir="$secrets_dir/reid"
    mkdir -p "$secrets_dir"
    if [ -e "$cert_dir" ]; then
        for file in ca.crt client.crt client.key server.crt server.key; do
            if [ ! -f "$cert_dir/$file" ]; then
                echo "Incomplete ReID certificates in $cert_dir; restore the missing files before continuing." >&2
                return 1
            fi
        done
        return 0
    fi

    umask 077
    temp_dir=$(mktemp -d "$secrets_dir/.reid.XXXXXXXX")
    trap 'rm -rf "$temp_dir"' EXIT
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "$temp_dir/ca.key" -out "$temp_dir/ca.crt" \
        -subj "/CN=Smart Intersection ReID CA" \
        -addext "basicConstraints=critical,CA:TRUE" \
        -addext "keyUsage=critical,keyCertSign,cRLSign"
    openssl req -new -newkey rsa:2048 -nodes \
        -keyout "$temp_dir/server.key" -out "$temp_dir/server.csr" \
        -subj "/CN=reid.scenescape.intel.com"
    openssl x509 -req -days 825 -in "$temp_dir/server.csr" \
        -CA "$temp_dir/ca.crt" -CAkey "$temp_dir/ca.key" -CAcreateserial \
        -out "$temp_dir/server.crt" -extfile <(printf '%s\n' \
            'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature,keyEncipherment' \
            'extendedKeyUsage=serverAuth' 'subjectAltName=DNS:reid.scenescape.intel.com')
    openssl req -new -newkey rsa:2048 -nodes \
        -keyout "$temp_dir/client.key" -out "$temp_dir/client.csr" \
        -subj "/CN=smart-intersection-reid-client"
    openssl x509 -req -days 825 -in "$temp_dir/client.csr" \
        -CA "$temp_dir/ca.crt" -CAkey "$temp_dir/ca.key" -CAcreateserial \
        -out "$temp_dir/client.crt" -extfile <(printf '%s\n' \
            'basicConstraints=critical,CA:FALSE' 'keyUsage=critical,digitalSignature,keyEncipherment' \
            'extendedKeyUsage=clientAuth')
    rm -f "$temp_dir/ca.key" "$temp_dir/ca.srl" "$temp_dir/server.csr" "$temp_dir/client.csr"
    chmod 644 "$temp_dir/ca.crt" "$temp_dir/client.crt" "$temp_dir/client.key" \
        "$temp_dir/server.crt" "$temp_dir/server.key"
    mv -T "$temp_dir" "$cert_dir"
)

if [ "${1:-}" = "--reid-certs-only" ]; then
    generate_reid_certificates
    exit
fi

docker run --rm -t \
    -e http_proxy -e https_proxy -e no_proxy \
    -v $(pwd)/init.sh:/init.sh \
    -v $(pwd)/src:/src \
    docker.io/library/python:3.12 bash init.sh

# if ENABLE_TC=true is set, configure TC network settings and create resolv.conf for DNS relay
if [ "${ENABLE_TC}" = "true" ]; then
    ./tc-setup.sh
    TC_DEVICE_OVERLAYS=""
    if [ "${TC_SI_TARGET_DEVICE}" = "GPU" ]; then
        TC_DEVICE_OVERLAYS="-f ../tc-gpu-overlay.yml"
    elif [ "${TC_SI_TARGET_DEVICE}" = "NPU" ]; then
        TC_DEVICE_OVERLAYS="-f ../tc-gpu-overlay.yml -f ../tc-npu-overlay.yml"
    fi
    docker compose -f ../compose-scenescape.yml -f ../tc-overlay-deps.yml ${TC_DEVICE_OVERLAYS} config \
        --no-interpolate --no-normalize --no-path-resolution --no-env-resolution \
        > ../docker-compose.yml
fi

sudo chown -R $USER:$USER src/secrets

generate_reid_certificates

mkdir -p src/nginx/ssl
cd src/nginx/ssl
if [ ! -f server.key ] || [ ! -f server.crt ]; then
    echo "Generate self-signed certificate..."
    openssl req -x509 -nodes -days 365 -newkey rsa:2048 -keyout server.key -out server.crt -subj "/C=US/ST=CA/L=San Francisco/O=Intel/OU=Edge AI/CN=localhost"
    chown -R "$(id -u):$(id -g)" server.key server.crt 2>/dev/null || true
fi
