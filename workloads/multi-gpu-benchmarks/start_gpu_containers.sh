#!/bin/bash
# SPDX-FileCopyrightText: (C) 2026 Intel Corporation
# SPDX-License-Identifier: Apache-2.0

# Start one DL Streamer container per GPU. Inside every container the GPU is
# exposed as card0/renderD128, so each container sees exactly one GPU ("GPU.0").

set -euo pipefail

IMAGE="intel/dlstreamer:2026.2.0-ubuntu24"
MOUNT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
PREFIX="edge-workloads-benchmarks-GPU"
NUM_GPUS=""
REMOVE=false

usage() {
    cat <<USAGE
Usage: $0 [-n <num_gpus>] [-i <image>] [-m <mount_dir>] [-p <name_prefix>] [-r]

  -n  Number of GPUs to use (default: all render nodes found)
  -i  Container image (default: ${IMAGE})
  -m  Host directory mounted at /home/dlstreamer/work (default: repository root)
  -p  Container name prefix (default: ${PREFIX}); containers are <prefix>0, <prefix>1, ...
  -r  Remove the containers instead of starting them
USAGE
}

while getopts "n:i:m:p:rh" opt; do
    case "${opt}" in
        n) NUM_GPUS="${OPTARG}" ;;
        i) IMAGE="${OPTARG}" ;;
        m) MOUNT_DIR="${OPTARG}" ;;
        p) PREFIX="${OPTARG}" ;;
        r) REMOVE=true ;;
        h) usage; exit 0 ;;
        *) usage; exit 1 ;;
    esac
done

mapfile -t RENDER_NODES < <(ls /dev/dri/renderD* 2>/dev/null | sort -V)
[[ ${#RENDER_NODES[@]} -gt 0 ]] || { echo "[ERROR] No /dev/dri/renderD* found"; exit 1; }

NUM_GPUS="${NUM_GPUS:-${#RENDER_NODES[@]}}"
if ! [[ "${NUM_GPUS}" =~ ^[1-9][0-9]*$ ]] || (( NUM_GPUS > ${#RENDER_NODES[@]} )); then
    echo "[ERROR] -n must be 1-${#RENDER_NODES[@]} (render nodes: ${RENDER_NODES[*]})"
    exit 1
fi

for ((i = 0; i < NUM_GPUS; i++)); do
    NAME="${PREFIX}${i}"
    if [[ "${REMOVE}" == true ]]; then
        docker rm -f "${NAME}" >/dev/null 2>&1 && echo "Removed ${NAME}"
        continue
    fi

    RENDER="${RENDER_NODES[i]}"
    CARD="$(ls "/sys/class/drm/$(basename "${RENDER}")/device/drm/" | grep '^card' | head -1)"
    [[ -n "${CARD}" ]] || { echo "[ERROR] No card node found for ${RENDER}"; exit 1; }

    docker rm -f "${NAME}" >/dev/null 2>&1 || true
    docker run -idt --name "${NAME}" \
        --device="/dev/dri/${CARD}:/dev/dri/card0" \
        --device="${RENDER}:/dev/dri/renderD128" \
        --net=host -u root \
        -v "${MOUNT_DIR}":/home/dlstreamer/work \
        "${IMAGE}" /bin/bash >/dev/null
    echo "Started ${NAME}: ${CARD} + $(basename "${RENDER}") -> card0 + renderD128"
done
