#!/usr/bin/env bash
# Windows runner (Git Bash). Downloads the toolchain image's layer by digest, verifies it,
# and copies the Wine prefix's C:\ folders it needs onto the runner's real C:\.
set -euo pipefail

: "${IMAGE_REPO:?}" "${SDK_LAYER:?}"
TAR=/c/sdk-layer.tar.gz

token=$(curl -fsS "https://auth.docker.io/token?service=registry.docker.io&scope=repository:${IMAGE_REPO}:pull" \
        | sed -E 's/.*"token":"([^"]+)".*/\1/')
echo "==> downloading layer ${SDK_LAYER}"
curl -fL --retry 3 -o "$TAR" -H "Authorization: Bearer ${token}" \
     "https://registry-1.docker.io/v2/${IMAGE_REPO}/blobs/${SDK_LAYER}"
ls -l "$TAR"

echo "==> verifying sha256"
got="sha256:$(sha256sum "$TAR" | cut -d' ' -f1)"
[ "$got" = "$SDK_LAYER" ] || { echo "::error::layer digest mismatch: $got"; exit 1; }

# Only C:\QtSDK (it carries its own Perl, Python, sbs, GCCE) and the image's .bat stages.
# The layer is pinned by the sha256 above; its extracted part was checked once and holds
# no symlinks, hardlinks or ".." paths (GNU tar also refuses those by default). The check
# after extraction keeps that true if the pin ever changes.
echo "==> extracting"
mkdir -p /c/img
tar -xzf "$TAR" -C /c/img --no-same-owner --no-same-permissions \
    --wildcards 'opt/wine/drive_c/QtSDK/*' 'opt/toolchain/*'
links=$(find /c/img -type l | head -5)
[ -z "$links" ] || { echo "::error::layer contains links: $links"; exit 1; }
rm -f "$TAR"
mv /c/img/opt/wine/drive_c/QtSDK /c/QtSDK
du -sh /c/QtSDK
ls /c/QtSDK/Symbian/tools /c/QtSDK/Symbian/sis /c/img/opt/toolchain
