#!/bin/bash
# SPDX-FileCopyrightText: (C) 2026 Intel Corporation
# SPDX-License-Identifier: Apache-2.0

# Create one container per detected GPU, run the decode benchmark on all GPUs
# concurrently, and report per-GPU and total throughput.

set -euo pipefail

BASEDIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${BASEDIR}/../.." && pwd)"
PREFIX="edge-workloads-benchmarks-GPU"
MEDIA="bears_1080.h265"
STREAMS=8
DURATION=60
KEEP=false

usage() {
    cat <<USAGE
Usage: $0 [-m <media_file>] [-n <streams_per_gpu>] [-i <seconds>] [-k]

  -m  Media file under collateral/media/<codec>/ (default: ${MEDIA})
  -n  Decode streams per GPU (default: ${STREAMS})
  -i  Duration in seconds (default: ${DURATION})
  -k  Keep the containers after the run
USAGE
}

while getopts "m:n:i:kh" opt; do
    case "${opt}" in
        m) MEDIA="${OPTARG}" ;;
        n) STREAMS="${OPTARG}" ;;
        i) DURATION="${OPTARG}" ;;
        k) KEEP=true ;;
        h) usage; exit 0 ;;
        *) usage; exit 1 ;;
    esac
done

[[ "${STREAMS}" =~ ^[1-9][0-9]*$ && "${DURATION}" =~ ^[1-9][0-9]*$ ]] || { echo "[ERROR] -n and -i must be positive integers"; exit 1; }

case "${MEDIA##*.}" in
    h265) CODEC_DIR="hevc" ;;
    h264) CODEC_DIR="avc" ;;
    *) echo "[ERROR] Unsupported media extension: ${MEDIA}"; exit 1 ;;
esac
MEDIA_PATH="${REPO_ROOT}/collateral/media/${CODEC_DIR}/${MEDIA}"
[[ -f "${MEDIA_PATH}" ]] || { echo "[ERROR] Media file not found: ${MEDIA_PATH}"; exit 1; }
CONTAINER_MEDIA="/home/dlstreamer/work/collateral/media/${CODEC_DIR}/${MEDIA}"

NUM_GPUS=$(ls /dev/dri/renderD* 2>/dev/null | wc -l)
(( NUM_GPUS > 0 )) || { echo "[ERROR] No GPU render nodes found"; exit 1; }

TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
RESULTS_DIR="${REPO_ROOT}/collateral/results/multi-gpu-benchmarks/decode_${TIMESTAMP}"
mkdir -p "${RESULTS_DIR}"

cleanup() {
    [[ "${KEEP}" == true ]] || "${BASEDIR}/start_gpu_containers.sh" -n "${NUM_GPUS}" -p "${PREFIX}" -r >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "[ Info ] GPUs detected: ${NUM_GPUS}"
"${BASEDIR}/start_gpu_containers.sh" -n "${NUM_GPUS}" -p "${PREFIX}" -m "${REPO_ROOT}"

PIPELINE=""
for _ in $(seq 1 "${STREAMS}"); do
    PIPELINE="${PIPELINE} filesrc location=${CONTAINER_MEDIA} ! parsebin ! decodebin3 ! gvafpscounter starting-frame=100 ! fakesink sync=false async=false"
done

echo "[ Info ] Media: ${MEDIA} | Streams per GPU: ${STREAMS} | Duration: ${DURATION}s"
PIDS=()
for ((i = 0; i < NUM_GPUS; i++)); do
    # shellcheck disable=SC2086
    docker exec "${PREFIX}${i}" timeout --preserve-status "${DURATION}s" gst-launch-1.0 ${PIPELINE} \
        > "${RESULTS_DIR}/gpu${i}.log" 2>&1 &
    PIDS+=($!)
done
for pid in "${PIDS[@]}"; do wait "${pid}" || true; done

TOTAL=0
echo "GPU,Streams,Throughput (fps)" > "${RESULTS_DIR}/summary.csv"
echo ""
echo "================="
echo "=    Summary    ="
echo "================="
for ((i = 0; i < NUM_GPUS; i++)); do
    FPS=$(grep 'FpsCounter' "${RESULTS_DIR}/gpu${i}.log" | grep 'average' | tail -n1 | sed 's/.*total=//' | cut -d' ' -f1)
    if [[ "${FPS}" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
        TOTAL=$(awk -v a="${TOTAL}" -v b="${FPS}" 'BEGIN { printf("%.2f", a + b) }')
    else
        FPS="NA"
    fi
    echo "[ Info ] GPU.${i}: ${FPS} fps"
    echo "GPU.${i},${STREAMS},${FPS}" >> "${RESULTS_DIR}/summary.csv"
done
echo "[ Info ] Total throughput (${NUM_GPUS} GPUs): ${TOTAL} fps"
echo "TOTAL,$((STREAMS * NUM_GPUS)),${TOTAL}" >> "${RESULTS_DIR}/summary.csv"
echo "[ Info ] Results: ${RESULTS_DIR}"
