#!/bin/bash
# Mirror ONT pipeline images from Docker Hub to Huawei SWR
# Uses crane for reliable registry-to-registry copy (no Docker daemon quirks).
#
# The image list comes from base.config: every SWR container line of the k8s
# profile, with its tag resolved from params.wf. So the mirror always matches
# what the k8s profile will pull, and a tag bump (e.g. an upstream merge that
# moves e2l_snp_tag) needs no edit here. Run it before an ont_service build
# picks up such a change, or the task pods cannot pull the new image.
#
# Prerequisites:
#   docker login swr.tr-west-1.myhuaweicloud.com -u <org>@<ak> -p <login_key>
#   (crane reads credentials from ~/.docker/config.json)
#   In CI: ont_service's "Mirror wf-human-variation images to SWR" workflow.
#
# Usage:
#   bash mirror_images_to_swr.sh             # mirror every image
#   DRY_RUN=1 bash mirror_images_to_swr.sh   # list source -> target, copy nothing

set -euo pipefail

SWR_REGISTRY="swr.tr-west-1.myhuaweicloud.com/lidyagenomics"
SOURCE_REGISTRY="docker.io/ontresearch"
CRANE_VERSION="v0.22.1"
CONFIG="$(cd "$(dirname "$0")" && pwd)/base.config"

# "<image> <params.wf key>" for each SWR container line, e.g.
#   container = "swr.../lidyagenomics/wf-human-variation-snp:${params.wf.e2l_snp_tag}"
PAIRS="$(grep -F "\"${SWR_REGISTRY}/" "${CONFIG}" \
    | sed -nE 's#.*"'"${SWR_REGISTRY//./\\.}"'/([A-Za-z0-9._-]+):\$\{params\.wf\.([A-Za-z0-9_]+)\}".*#\1 \2#p' \
    | sort -u)"

if [ -z "${PAIRS}" ]; then
    echo "No SWR container lines found in ${CONFIG}" >&2
    exit 1
fi

# Resolve every tag before copying anything, so a missing key fails fast
IMAGES=""
while read -r IMAGE_NAME KEY; do
    TAG="$(sed -nE "s/^[[:space:]]*${KEY}[[:space:]]*=[[:space:]]*\"([^\"]+)\".*/\1/p" "${CONFIG}" | head -n 1)"
    if [ -z "${TAG}" ]; then
        echo "params.wf.${KEY} (used by ${IMAGE_NAME}) has no value in ${CONFIG}" >&2
        exit 1
    fi
    IMAGES="${IMAGES}${IMAGE_NAME} ${TAG}"$'\n'
done <<EOF
${PAIRS}
EOF

if [ -n "${DRY_RUN:-}" ]; then
    CRANE=""
elif command -v crane >/dev/null 2>&1; then
    CRANE="crane"
else
    OS="$(uname -s)"
    ARCH="$(uname -m)"
    [ "${ARCH}" = "aarch64" ] && ARCH="arm64"
    CRANE_DIR="$(mktemp -d)"
    echo "Installing crane ${CRANE_VERSION} (${OS}_${ARCH})..."
    curl -fsSL "https://github.com/google/go-containerregistry/releases/download/${CRANE_VERSION}/go-containerregistry_${OS}_${ARCH}.tar.gz" \
        | tar -xz -C "${CRANE_DIR}" crane
    CRANE="${CRANE_DIR}/crane"
fi

while read -r IMAGE_NAME TAG; do
    [ -n "${IMAGE_NAME}" ] || continue

    SOURCE="${SOURCE_REGISTRY}/${IMAGE_NAME}:${TAG}"
    TARGET="${SWR_REGISTRY}/${IMAGE_NAME}:${TAG}"

    echo "============================================"
    echo "Mirroring: ${SOURCE}"
    echo "       To: ${TARGET}"
    echo "============================================"

    if [ -z "${CRANE}" ]; then
        echo "DRY_RUN: nothing copied"
        echo ""
        continue
    fi

    # crane copies directly between registries, no local Docker daemon involved
    "${CRANE}" copy --platform linux/amd64 "${SOURCE}" "${TARGET}" </dev/null

    echo "Done: ${IMAGE_NAME}"
    echo ""
done <<EOF
${IMAGES}
EOF

if [ -n "${CRANE}" ]; then
    echo "All images mirrored successfully!"
fi
