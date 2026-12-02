#!/usr/bin/env bash
# Build MILCA's CEMV kernels for FortSym, fortad and Enzyme, and the driver.
#
# All three engines and the primal are compiled by the same flang with
# CEMV_FLAGS, -O3 by default. x86-64 needs -march=native for AVX2, which
# arm64 targets enable by default.
# fortad and Enzyme emit one loop per product with no calls left in it. The
# FortSym leaves are separate procedures with up to 178 by-reference
# arguments, which flang does not inline at its default threshold even in the
# same source file, so the FortSym loops are compiled with the leaves in one
# file and a raised inlining threshold. A second copy, compiled as separate
# objects as MILCA builds them, measures what the call boundary costs. The
# batch kernels FortSym now emits hold the loop over points themselves, so
# they are compiled at plain -O3; the build records flang's inlining and
# vectorisation remarks for them and stops if a loop calls a leaf.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$root"

flang=${FLANG:-flang}
clang=${CLANG:-clang}
opt=${OPT:-opt}
llvm_link=${LLVM_LINK:-llvm-link}
objdump=${OBJDUMP:-objdump}
read -r -a flags <<< "${CEMV_FLAGS:--O3}"
plugin=${ENZYME_PLUGIN:-$HOME/code/enzyme/install-llvm22/lib/LLVMEnzyme-22.so}
fortad_repo=${FORTAD_REPO:-"$root/../fortad"}
fortad_bin=$(find "$fortad_repo/build" -name fortad -type f -perm -u+x | head -1)
test -f "$plugin" || { echo "no Enzyme plugin at $plugin" >&2; exit 1; }
test -n "$fortad_bin" || { echo "no fortad binary under $fortad_repo/build" >&2; exit 1; }

case_dir=cases/milca-cemv
out=build/milca_cemv
rm -rf "$out"
mkdir -p "$out" results
KERNELS="cemv_energy_3d cemv_energy_chart"

echo "== Enzyme"
for k in $KERNELS; do
    "$flang" "${flags[@]}" -fPIC -S -emit-llvm "$case_dir/kernels/$k.f90" -o "$out/$k.ll"
done
"$clang" "${flags[@]}" -fPIC -S -emit-llvm engines/milca_cemv.c -o "$out/wrapper.ll"
"$llvm_link" -S "$out/cemv_energy_3d.ll" "$out/cemv_energy_chart.ll" \
    "$out/wrapper.ll" -o "$out/linked.ll"
"$opt" -load-pass-plugin="$plugin" -passes=enzyme "$out/linked.ll" -S \
    -o "$out/enzyme.ll"
# The primal copies inside this object would clash with the primal objects.
public=cemv_energy_3d_vjp_enzyme,cemv_energy_chart_vjp_enzyme
public=$public,cemv_energy_3d_hvp_enzyme,cemv_energy_chart_hvp_enzyme
"$opt" -passes='internalize,default<O3>' -internalize-public-api-list="$public" \
    "$out/enzyme.ll" -S -o "$out/enzyme_opt.ll"
"$clang" "${flags[@]}" -fPIC -c "$out/enzyme_opt.ll" -o "$out/enzyme.o"

echo "== fortad"
for k in $KERNELS; do
    "$fortad_bin" --mode reverse --indep z --name "${k}_vjp" \
        --output "$out/${k}_vjp.f90" "$case_dir/kernels/$k.f90"
    # fortad --mode hessian stops at the OpenMP and OpenACC directives its own
    # reverse pass emits, so the same forward-over-reverse composition is done
    # here on the adjoint without them.
    grep -v '^ *!\$\(omp\|acc\)' "$out/${k}_vjp.f90" > "$out/${k}_vjp_serial.f90"
    "$fortad_bin" --indep z --name "${k}_hvp" \
        --output "$out/${k}_hvp.f90" "$out/${k}_vjp_serial.f90"
    "$flang" "${flags[@]}" -c "$out/${k}_vjp.f90" -o "$out/${k}_vjp.o"
    "$flang" "${flags[@]}" -c "$out/${k}_hvp.f90" -o "$out/${k}_hvp.o"
    "$flang" "${flags[@]}" -c "$case_dir/kernels/$k.f90" -o "$out/${k}_primal.o"
done

echo "== FortSym"
cat "$case_dir/fortsym/milca_flux_map_kernels.f90" "$case_dir/fortsym/cemv_fortsym.f90" \
    > "$out/cemv_fortsym_unit.f90"
"$flang" "${flags[@]}" -mllvm -inline-threshold=100000 -c "$out/cemv_fortsym_unit.f90" \
    -o "$out/cemv_fortsym_unit.o" -module-dir "$out"
calls=$("$objdump" -dr "$out/cemv_fortsym_unit.o" \
    | grep -c -E '(BRANCH26|CALL26|PLT32).*milca_flux_map_kernelsP' || true)
if [ "$calls" != 0 ]; then
    echo "$calls FortSym leaf calls were not inlined" >&2
    exit 1
fi
sed 's/milca_flux_map_kernels/milca_flux_map_kernels_separate/' \
    "$case_dir/fortsym/milca_flux_map_kernels.f90" > "$out/kernels_separate.f90"
sed 's/milca_flux_map_kernels/milca_flux_map_kernels_separate/; s/cemv_fortsym$/cemv_fortsym_separate/' \
    "$case_dir/fortsym/cemv_fortsym.f90" > "$out/cemv_fortsym_separate.f90"
"$flang" "${flags[@]}" -c "$out/kernels_separate.f90" -o "$out/kernels_separate.o" -module-dir "$out"
"$flang" "${flags[@]}" -c "$out/cemv_fortsym_separate.f90" -o "$out/cemv_fortsym_separate.o" \
    -module-dir "$out"

echo "== FortSym batch"
"$flang" -O3 -c "$case_dir/fortsym/milca_flux_map_batch.f90" -o "$out/flux_map_batch.o" \
    -module-dir "$out" -Rpass=loop-vectorize -Rpass-missed=inline \
    2> "$out/fortsym_batch_remarks.txt"
"$flang" -O3 -c "$case_dir/fortsym/cemv_fortsym_batch.f90" -o "$out/cemv_fortsym_batch.o" \
    -module-dir "$out"
grep -o 'remark: .*' "$out/fortsym_batch_remarks.txt" | sort | uniq -c
# Calls left inside the column procedures, which hold the loops; memset and
# memcpy of whole columns are not leaf calls.
calls=$("$objdump" -dr "$out/flux_map_batch.o" | awk '/^[0-9a-f]+ <.*columns.*>:/{f=1; next}
    /^[0-9a-f]+ </{f=0} f && /(BRANCH26|CALL26|PLT32)/' | grep -v -c -E '_?(bzero|memset|memcpy)' || true)
if [ "$calls" != 0 ]; then
    echo "$calls calls left in the FortSym batch loops" >&2
    exit 1
fi

echo "== driver"
"$flang" "${flags[@]}" -o "$out/bench" harness/bench_milca_cemv.f90 \
    "$out/cemv_fortsym_unit.o" "$out/kernels_separate.o" "$out/cemv_fortsym_separate.o" \
    "$out/flux_map_batch.o" "$out/cemv_fortsym_batch.o" \
    $(for k in $KERNELS; do echo "$out/${k}_vjp.o" "$out/${k}_hvp.o" "$out/${k}_primal.o"; done) \
    "$out/enzyme.o" -module-dir "$out"

echo "built $out/bench"
