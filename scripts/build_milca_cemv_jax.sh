#!/usr/bin/env bash
# Regenerate the JAX form of MILCA's FortSym CEMV leaves.
#
# gen_cemv_fgir rebuilds the leaves' FortSym expressions and writes them as
# FortGen kernel IR (cases/milca-cemv/fgir); `fortgen-codegen jax` emits each
# as a jax.numpy function (cases/milca-cemv/jax). FORTSYM_BUILD is a FortSym
# build tree at the revision named in cases/milca-cemv/fortsym, with its
# FortGen dependency under _deps; FORTGEN_CODEGEN needs the jax backend.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"

fc=${FC:-gfortran}
fortsym_build=${FORTSYM_BUILD:?set FORTSYM_BUILD to a FortSym build tree}
codegen=${FORTGEN_CODEGEN:-fortgen-codegen}
case_dir=cases/milca-cemv
out=build/milca_cemv_jax
mkdir -p "$out" "$case_dir/fgir" "$case_dir/jax"

"$fc" -O1 -I"$fortsym_build/include" -I"$fortsym_build/_deps/fortgen-build/include" \
    "$case_dir/fortsym/gen_cemv_fgir.f90" -L"$fortsym_build/lib" -lfortsym -lfortgen \
    -Wl,-rpath,"$fortsym_build/lib" -o "$out/gen_cemv_fgir"
"$out/gen_cemv_fgir" "$case_dir/fgir"
for k in flux_map_energy_3d flux_map_energy_3d_gradient flux_map_energy_chart; do
    "$codegen" jax "$case_dir/fgir/$k.fgir" "$case_dir/jax/$k.py"
done
echo "wrote $case_dir/fgir and $case_dir/jax"
