#!/usr/bin/env bash
# Build the CUDA benchmark of MILCA's CEMV kernels.
#
# cases/milca-cemv/cuda holds FortSym's leaves as emitted by
# `fortgen-codegen cuda` from cases/milca-cemv/fgir; with FORTGEN_CODEGEN set
# they are emitted again first. The single-precision copies are the same
# leaves with float arithmetic and float literals, made here by sed.
# CUDA_ARCH defaults to the GPU of the build host.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"

nvcc=${NVCC:-nvcc}
arch=${CUDA_ARCH:-native}
case_dir=cases/milca-cemv
out=build/milca_cemv_cuda
mkdir -p "$out"
LEAVES="flux_map_energy_3d flux_map_energy_3d_gradient flux_map_energy_chart"

if [ -n "${FORTGEN_CODEGEN:-}" ]; then
    for k in $LEAVES; do
        "$FORTGEN_CODEGEN" cuda "$case_dir/fgir/$k.fgir" "$case_dir/cuda/$k.cu"
    done
fi
for k in $LEAVES; do
    sed -e 's/double/float/g' \
        -e 's/\([0-9]E[+-][0-9][0-9][0-9]\)/\1f/g' \
        -e "s/\\b$k(/${k}_f32(/" \
        "$case_dir/cuda/$k.cu" > "$out/${k}_f32.cu"
done
"$nvcc" -O3 -std=c++17 -arch="$arch" -DMILCA_CEMV_FLOAT \
    -I"$case_dir/cuda" -I"$out" harness/bench_milca_cemv_cuda.cu -o "$out/bench"
echo "built $out/bench"
