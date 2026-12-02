#!/usr/bin/env bash
# MILCA CEMV kernels on one GPU: the CUDA benchmark and, with JAX_PYTHON set
# to a Python with jax[cuda13] (scripts/requirements-jax-cuda.txt), JAX on
# the GPU in float64 and float32, over batches of 1e4 to 1e7 points.
#
# usage: scripts/run_milca_cemv_gpu.sh TAG
# Needs build/milca_cemv/fortsym_reference.bin from build/milca_cemv/bench.
# Writes results/milca_cemv_cuda_TAG*.csv and results/milca_cemv_jax_gpu_TAG*.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"
tag=${1:?usage: run_milca_cemv_gpu.sh TAG}
sizes="1e4 3e4 1e5 3e5 1e6 3e6 1e7"
reference=build/milca_cemv/fortsym_reference.bin

scripts/build_milca_cemv_cuda.sh
mkdir -p results
nvidia-smi --query-gpu=name,driver_version,utilization.gpu,memory.used --format=csv
build/milca_cemv_cuda/bench "$reference" "results/milca_cemv_cuda_$tag" $sizes
if [ -n "${JAX_PYTHON:-}" ]; then
    for dtype in float64 float32; do
        "$JAX_PYTHON" scripts/bench_milca_cemv_jax.py --reference "$reference" \
            --dtype "$dtype" --trials 11 --sizes $sizes --tag "_gpu_${tag}_$dtype"
    done
fi
