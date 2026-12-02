# fortad-bench

Correctness and performance corpus for
**[fortad](https://github.com/lazy-fortran/fortad)**, benchmarked against every
automatic differentiation engine we can build.

fortad aims to be faster than competing engines at build time and runtime. This
repository records the workloads, engine adapters, measurement harness, and
the measured scope where that claim is demonstrated or refuted.

## Downstream port: fortnum and fortfem against Enzyme

The committed cross-engine corpus covers **59 downstream operators**: 17 from
fortnum and 42 from fortfem. A separate controlled Enzyme-inspired suite contributes five
additional operators, but is reported separately rather than folded into that
59-operator cross-engine total. The focused vector-Newton follow-up is recorded
separately because its recorded environment lacks a compatible Enzyme toolchain. It is not
included in a same-machine ratio.

The [downstream comparison protocol](downstream-comparison.md) adds per-case
Tapenade coverage, matched reverse-product contracts and retained process
samples for a fresh run. Its documentation states the checks and measurement
limits; the historical records below keep their original scope.

![fortad against Enzyme](../results/fortad_vs_enzyme.png)

![Absolute cost per input](../results/fortad_vs_enzyme_absolute.png)

| Suite | Operators | Worst ratio | Faster than Enzyme |
|---|---|---|---|
| Enzyme-inspired workloads | 5 (reverse, historical fixed size) | 0.87x lstm | 5 of 5 in that record |
| fortnum | 17 operators | 1.69x adaptive tangent | see caveat below |
| fortfem | 42 operators | 1.63x curved quadrilateral tangent | see caveat below |

Correctness is checked before timing using sampled-coordinate central
differences and forward/reverse contractions. The fortnum suite also compares
seven operators with FortSym-generated derivatives. A finite-difference mismatch
stops the run; the fortfem harness reports other disagreements as diagnostics
that require review. See [the exact oracle scope](../PROVENANCE.md#fortnum-and-fortfem-operators).
The committed records establish agreement only for the kernels and sizes they
actually run.

### FortSym kernels inlined into the batch loop

`scripts/build_fortnum_suite.sh` now compiles each FortSym kernel in one
source file with its batch loop, at `-O3 -mllvm -inline-threshold=100000`,
and stops if a kernel call is left in the object. fortad and Enzyme emit the
whole loop as one procedure, so before this change the FortSym rows timed a
call per element as well as the kernel. The FortSym rows of
[`results/fortnum_suite.csv`](../results/fortnum_suite.csv) predate the
change. Both builds on one machine (Apple M3 Ultra, flang 22.1.8),
reverse product in ns per input, best of the trials (three runs of seven
for the inlined build), from
[`results/fortnum_fortsym_inlining.csv`](../results/fortnum_fortsym_inlining.csv):

| Operator | primal | FortSym called | FortSym inlined |
|---|---|---|---|
| det2 | 0.20 | 0.63 | 0.18 |
| det3 | 0.14 | 0.84 | 0.34 |
| lagrange4 | 0.20 | 1.10 | 0.40 |
| multi_input_p2 | 2.02 | 5.86 | 1.89 |
| multi_input_p4 | 1.90 | 3.87 | 2.14 |
| multi_input_p8 | 1.58 | 3.93 | 1.82 |
| multi_input_p16 | 1.72 | 4.42 | 1.87 |

### MILCA CEMV energy kernels

[MILCA](https://github.com/itpplasma/milca) solves for the inverse map
`u = (x, y)` of a stellarator equilibrium by minimising
`W = int R [|B|^2/2 - p(s)]`, `s = x^2 + y^2`, with pointwise kernels that
FortSym generates. [`cases/milca-cemv`](../cases/milca-cemv) copies four of
them and times three products over 4096 quadrature points with
independent unknowns:

- gradient of the energy density in its 8 unknowns `(x, y)` and their
  `(R, phi, Z)` derivatives,
- the same with the 8x8 Hessian,
- the 16x16 Hessian on an unknown chart `(R, Z)(rho, theta, phi)`, the
  free-boundary form.

fortad and Enzyme differentiate the primal; their Hessian is one
forward-over-reverse product per unknown. `scripts/build_milca_cemv.sh`
builds all engines with flang 22.1.8 `-O3` (Enzyme 0.0.277 on LLVM 22.1.8),
and the FortSym leaves inlined as above. Before timing, all three
derivatives agree to 4e-15 and FortSym's agrees with central differences
to 3e-9 ([`results/milca_cemv_check.csv`](../results/milca_cemv_check.csv)).
ns per point, best and median of 31 trials, and best relative to the primal,
on an Apple M3 Ultra shared at load 6 on 28 cores
([`results/milca_cemv.csv`](../results/milca_cemv.csv)):

| Product | primal | FortSym | FortSym called | fortad | Enzyme |
|---|---|---|---|---|---|
| gradient, 8 unknowns | 1.8 / 3.1 | 7.8 / 9.7 (4x) | 47 / 56 (26x) | 14 / 15 (8x) | 10 / 20 (6x) |
| Hessian, 8 unknowns | 2.2 / 3.6 | 113 / 154 (52x) | 252 / 383 (115x) | 648 / 749 (296x) | 433 / 567 (197x) |
| Hessian, 16 unknowns | 4.3 / 6.6 | 548 / 886 (127x) | 1290 / 2111 (298x) | 4706 / 6074 (1087x) | 2371 / 3092 (548x) |

FortSym's batch kernels hold the loop over the points themselves, so they
need no inlining. MILCA's generator emits them with FortSym 88fdf608;
[`cases/milca-cemv/fortsym/milca_flux_map_batch.f90`](../cases/milca-cemv/fortsym/milca_flux_map_batch.f90)
copies them, and `scripts/build_milca_cemv.sh` compiles them at plain `-O3`.
It records flang's remarks: the three loops vectorise, and the only call that
is not inlined is the one per batch into the loop procedure. The build stops
if a loop calls a leaf. A rerun on 2 December 2026, with another user's jobs
on 20 of the 28 cores, gives these times in ns per point, best and median of
31 trials
([`results/milca_cemv_batch_rerun.csv`](../results/milca_cemv_batch_rerun.csv)):

| Product | FortSym inlined | FortSym called | FortSym batch |
|---|---|---|---|
| gradient, 8 unknowns | 15 / 20 | 56 / 57 | 38 / 39 |
| Hessian, 8 unknowns | 157 / 267 | 385 / 469 | 191 / 311 |
| Hessian, 16 unknowns | 1106 / 1209 | 2207 / 3596 | 1076 / 1130 |

The batch kernels agree with the inlined leaves to 3e-16. They are 1.5, 2.0
and 2.1 times faster than the leaves behind a call, which is how MILCA calls
them without the batch kernels. On the 16x16 Hessian they match the inlined
leaf. On the gradient the harness's two extra passes over the points cost
more than the kernel itself: one copies the inputs into the kernel's
groups, the other computes the profile values.

The medians move by up to 30% between runs on the loaded host, the minima by
up to 40%. The leaves take up to 178 arguments by reference and flang
does not inline them at its default threshold, also not from the same source
file; behind a call they cost 2 to 6 times more on this host ("FortSym
called"). The case needs fortad ab458ca or later, which corrects a silently
wrong gradient and Hessian on this kernel. `fortad --mode hessian` stops at
the offload directives of its own adjoint, so the build composes the forward
pass over the adjoint without them.

The same build with flang 23.1.5 (fortad 14a422e, Enzyme bd2b8d1 on
LLVM 23.1.5) on an AMD Ryzen 9 5950X, pinned with `taskset` to one core,
`amd-pstate-epp` with the powersave governor and boost on, load 3 to 4 from
background services on 32 logical CPUs
([`results/milca_cemv_5950x_host.txt`](../results/milca_cemv_5950x_host.txt)).
`-O3` alone targets baseline x86-64 without AVX2 and FMA, which arm64 has by
default, so the build sets `CEMV_FLAGS="-O3 -march=native"`
([`results/milca_cemv_5950x.csv`](../results/milca_cemv_5950x.csv)); the
`-O3` column is the run before it
([`results/milca_cemv_5950x_o3.csv`](../results/milca_cemv_5950x_o3.csv)).
Errors between engines stay below 3.2e-15
([`results/milca_cemv_5950x_check.csv`](../results/milca_cemv_5950x_check.csv)).
A second pass of both builds agrees to 2%. ns per point, best / median of 31
trials, and best relative to the primal:

| Product | engine | `-O3 -march=native` | `-O3` |
|---|---|---|---|
| gradient, 8 unknowns | primal | 5.1 / 5.1 | 5.8 / 5.9 |
| | FortSym | 24 / 24 (5x) | 27 / 28 (5x) |
| | FortSym called | 34 / 34 (7x) | 33 / 33 (6x) |
| | fortad | 14 / 14 (3x) | 17 / 17 (3x) |
| | Enzyme | 19 / 19 (4x) | 22 / 23 (4x) |
| Hessian, 8 unknowns | primal | 5.1 / 5.1 | 5.8 / 5.9 |
| | FortSym | 157 / 159 (31x) | 219 / 221 (38x) |
| | FortSym called | 196 / 197 (38x) | 209 / 211 (36x) |
| | fortad | 835 / 839 (164x) | 886 / 890 (152x) |
| | Enzyme | 834 / 836 (164x) | 792 / 797 (136x) |
| Hessian, 16 unknowns | primal | 19 / 19 | 21 / 21 |
| | FortSym | 2290 / 2296 (121x) | 2743 / 2773 (132x) |
| | FortSym called | 2519 / 2524 (133x) | 2564 / 2582 (123x) |
| | fortad | 3784 / 3811 (199x) | 4571 / 4593 (220x) |
| | Enzyme | 3844 / 3872 (203x) | 3747 / 3762 (180x) |

`-march=native` speeds up the primal by 1.10 to 1.15 times, inlined FortSym
by 1.13 to 1.39 times, fortad by 1.06 to 1.21 times and the Enzyme gradient
by 1.16 times. The Enzyme Hessians get up to 5% slower, and the called leaves
change by at most 7%. With
it, inlined FortSym is 5.3 and 1.65 times faster than the best AD on the
Hessians, and the FortSym gradient stays slower than both AD engines (24
against 14 ns).

JAX 0.12.1 runs the same products on the same points in binary64, compiled
with `jax.jit`, vmapped over the points and on one CPU thread
(`scripts/bench_milca_cemv_jax.py`). JAX AD differentiates the primal with
`jax.value_and_grad`, and for the Hessians with `jax.jacfwd` over it (forward
over reverse, as `jax.hessian`) or with `jax.jacfwd` over `jax.jacfwd`.
FortSym in JAX evaluates the same FortSym expressions, written as FortGen
kernel IR (`cases/milca-cemv/fgir`) and emitted by `fortgen-codegen jax`
(`cases/milca-cemv/jax`, `scripts/build_milca_cemv_jax.sh`). Both agree with
FortSym's Fortran leaves to 3e-15
([`results/milca_cemv_jax_check.csv`](../results/milca_cemv_jax_check.csv)).
`--chunks 0 64 128 256 512 1024 2048` times every engine also with
`jax.lax.map` over chunks of vmapped points and keeps the fastest chunk
([`results/milca_cemv_jax_sweep.csv`](../results/milca_cemv_jax_sweep.csv)).
ns per point on the M3, run right after the Fortran table above: one vmap
over all 4096 points, then best and median at the best chunk with its size,
and the best relative to the JAX primal
([`results/milca_cemv_jax.csv`](../results/milca_cemv_jax.csv), versions,
flags and host load in [`results/milca_cemv_jax.json`](../results/milca_cemv_jax.json)):

| Product | engine | one vmap | best chunk | best / median | vs primal |
|---|---|---|---|---|---|
| gradient, 8 unknowns | JAX primal | 14 | 256 | 2.6 / 5.0 | 1x |
| | JAX AD | 43 | 256 | 34 / 62 | 13x |
| | FortSym in JAX | 24 | 256 | 20 / 35 | 8x |
| Hessian, 8 unknowns | JAX primal | 14 | 1024 | 2.6 / 7.7 | 1x |
| | JAX AD, fwd over rev | 1250 | 1024 | 709 / 2201 | 270x |
| | JAX AD, fwd over fwd | 485 | 2048 | 466 / 829 | 177x |
| | FortSym in JAX | 107 | 128 | 107 / 288 | 41x |
| Hessian, 16 unknowns | JAX primal | 28 | 1024 | 6.6 / 13 | 1x |
| | JAX AD, fwd over rev | 10590 | 64 | 3397 / 6741 | 511x |
| | JAX AD, fwd over fwd | 6307 | 128 | 5689 / 9122 | 856x |
| | FortSym in JAX | 1132 | 64 | 1036 / 1834 | 156x |

Chunking brings the JAX primal from 14 to 2.6 ns, within 50% of the Fortran
primal, and the forward-over-reverse Hessians by 1.8 and 3.1 times. With the
best chunk for every engine, FortSym's expressions in JAX are 1.7 times
faster than JAX AD for the gradient and 4.4 and 3.3 times faster than the
faster AD composition for the Hessians. In JAX the 8x8 Hessian costs as
much as inlined FortSym in Fortran (107 against 113 ns); the 16x16 one costs
1.9 times more.

The same JAX run on one pinned core of the Ryzen 5950X, before the Fortran
runs above, where XLA compiles for the host CPU
([`results/milca_cemv_jax_5950x.csv`](../results/milca_cemv_jax_5950x.csv),
[`results/milca_cemv_jax_sweep_5950x.csv`](../results/milca_cemv_jax_sweep_5950x.csv),
host in [`results/milca_cemv_jax_5950x.json`](../results/milca_cemv_jax_5950x.json),
errors below 3.7e-15 in
[`results/milca_cemv_jax_check_5950x.csv`](../results/milca_cemv_jax_check_5950x.csv)):

| Product | engine | one vmap | best chunk | best / median | vs primal |
|---|---|---|---|---|---|
| gradient, 8 unknowns | JAX primal | 13 | 2048 | 4.1 / 4.2 | 1x |
| | JAX AD | 39 | 0 | 39 / 39 | 9x |
| | FortSym in JAX | 22 | 0 | 22 / 22 | 5x |
| Hessian, 8 unknowns | JAX primal | 14 | 128 | 4.5 / 4.8 | 1x |
| | JAX AD, fwd over rev | 1253 | 64 | 1235 / 1243 | 277x |
| | JAX AD, fwd over fwd | 491 | 0 | 491 / 495 | 110x |
| | FortSym in JAX | 148 | 64 | 115 / 116 | 26x |
| Hessian, 16 unknowns | JAX primal | 33 | 256 | 7.1 / 7.2 | 1x |
| | JAX AD, fwd over rev | 9411 | 64 | 5694 / 5736 | 803x |
| | JAX AD, fwd over fwd | 4683 | 64 | 4076 / 4136 | 575x |
| | FortSym in JAX | 3079 | 64 | 880 / 889 | 124x |

FortSym in JAX is 1.7, 4.3 and 4.6 times faster than the best JAX AD. On
this host the chunked JAX primal is faster than flang's `-march=native`
primal (4.1 against 5.1 ns, 7.1 against 19 ns), and FortSym in JAX beats
inlined FortSym in Fortran by 1.08, 1.37 and 2.6 times.

### MILCA CEMV kernels on the GPU

`harness/bench_milca_cemv_cuda.cu` runs the three products on an NVIDIA GPU
with one thread per point, in float64 and float32. FortSym's leaves are
emitted from the same kernel IR by `fortgen-codegen cuda` as `__device__`
functions (`cases/milca-cemv/cuda`); a `__global__` wrapper per product
evaluates the profiles and calls the leaf, and the primal is written by hand.
Inputs and outputs are stored unknown-major as in the Fortran harness. A
batch of `n` points repeats the 4096 reference points, so every output is
checked against FortSym's Fortran answer: float64 agrees to 3.3e-15, float32
to 1.1e-6 ([`results/milca_cemv_cuda_rtxpro6000_check.csv`](../results/milca_cemv_cuda_rtxpro6000_check.csv)).
`scripts/run_milca_cemv_gpu.sh` builds with `nvcc -O3 -arch=native`, sweeps
`n` from 1e4 to 1e7 and, with `JAX_PYTHON` set to a Python with
`scripts/requirements-jax-cuda.txt`, runs the JAX benchmark on the same GPU
in float64 and float32 without chunking. On sCluster
`scripts/install_jax_cuda.sbatch` makes that Python with uv, since JAX 0.12
needs Python 3.12 or later
([`results/milca_cemv_jax_gpu_rtxpro6000_freeze.txt`](../results/milca_cemv_jax_gpu_rtxpro6000_freeze.txt)).
CUDA kernel time from CUDA events, JAX time from `jax.block_until_ready`,
best of 11 trials. ns per point at the largest batch, where the time has
saturated: `n = 1e7` for CUDA, and for JAX the largest batch with calls
under 2 s that fits in device memory (1e7, or 3e6 and 1e6 for the
Hessians). JAX AD is the faster of the two Hessian compositions:

| GPU | product | CUDA primal | FortSym CUDA | JAX primal | JAX AD | FortSym in JAX |
|---|---|---|---|---|---|---|
| RTX PRO 6000 Blackwell Max-Q | gradient | 0.065 | 0.20 | 0.089 | 0.62 | 0.59 |
| | Hessian 8 | 0.065 | 0.84 | 0.089 | 3.7 | 40 |
| | Hessian 16 | 0.17 | 6.5 | 0.21 (3e6) | 154 (3e6) | 37 (3e6) |
| GeForce RTX 5060 Ti | gradient | 0.28 | 0.85 | 0.38 | 1.35 | 2.0 |
| | Hessian 8 | 0.28 | 3.7 | 0.40 (3e6) | 18 (3e6) | 168 (3e6) |
| | Hessian 16 | 0.73 | 28 | 0.94 (1e6) | 697 (1e6) | 146 (1e6) |

The RTX PRO 6000 is on sCluster node18, driver 610.57, nvcc 13.1 (Slurm job
4022452), the RTX 5060 Ti in a desktop host with driver 620.73 and nvcc 13.5.
CUDA and JAX ran in the same job on each GPU. An earlier CUDA run on another
node of sCluster was up to 6% slower. JAX agrees with FortSym's Fortran
answer to 3.8e-15
([`results/milca_cemv_jax_check_gpu_rtxpro6000_float64.csv`](../results/milca_cemv_jax_check_gpu_rtxpro6000_float64.csv)),
and the float32 rows and the whole sweeps are in
[`results/milca_cemv_cuda_rtxpro6000.csv`](../results/milca_cemv_cuda_rtxpro6000.csv),
[`results/milca_cemv_cuda_rtx5060ti.csv`](../results/milca_cemv_cuda_rtx5060ti.csv),
[`results/milca_cemv_jax_gpu_rtxpro6000_float64.csv`](../results/milca_cemv_jax_gpu_rtxpro6000_float64.csv),
[`results/milca_cemv_jax_gpu_rtx5060ti_float64.csv`](../results/milca_cemv_jax_gpu_rtx5060ti_float64.csv)
and their `float32` and `_sweep_` siblings. The 16-unknown CUDA leaf needs
254 registers per thread and 3.9 kB of local memory.

Emitted CUDA beats JAX AD by 3.1 and 1.6 times on the gradient, 4.4 and 4.9
times on the 8x8 Hessian and 24 and 25 times on the 16x16 Hessian. FortSym's
expressions through XLA lose to JAX AD on the 8x8 Hessian (11 and 9 times
slower) and win on the 16x16 one (4.2 and 4.8 times faster). One RTX PRO 6000
evaluates the 16x16 Hessian 85 times faster than inlined FortSym on one M3
core, and the GeForce card, whose float64 rate is a small fraction of its
float32 rate, 20 times faster.

### Enzyme suite size sweep

The reproducible three-engine sweep uses the same built executable for FortAD,
Enzyme, and Tapenade at `N=100,1000,10000,100000,1000000` where the toolchains
and memory permit. Each row in
[`results/enzyme_suite_sweep.csv`](../results/enzyme_suite_sweep.csv) reports the
median, minimum, and maximum of every timed trial. The sidecar JSON named by
each row records the FortAD and benchmark commits, compiler and tool versions,
flags, host and CPU, clock, repetitions, affinity, peak resident set size (RSS), and generated
source/object sizes.

Run it with:

```text
scripts/run_enzyme_suite_sweep.sh
```

Use `--dry-run` to record the requested protocol and unavailable toolchains
without creating measurements. The older
[`results/enzyme_suite.csv`](../results/enzyme_suite.csv) remains a historical
best-only fixed-size record and is not combined with the sweep.

The current committed run and its exact median table are documented in
[`docs/enzyme-suite-size-sweep.md`](../docs/enzyme-suite-size-sweep.md). Its timing
CSV has 95 rows and its gap CSV records the unavailable `lstm` derivative and
the `bruss` `N=1000000` process failure. The result is intentionally not a
whole-suite victory claim.

### adaptive_trace_integrand measures the compiler, not the engine

Its tangent is 1.69x Enzyme, the one fortnum measurement outside 30%,
and the reason is not the derivative. fortad emits the minimal form -
one `exp`, shared between the primal and the tangent - and compiles to
68 instructions, compared with 119 for Enzyme. fortad is nevertheless slower.

What differs is vectorisation across iterations. The kernel is one
`exp` call per element, and Enzyme's object comes out of clang while
fortad's comes out of flang. Whatever clang does with a libm call in a
loop, flang does not, and `-fveclib=libmvec` on the flang side does not
change it.

So the number compares two compilers as well as two differentiators. The
corpus keeps it with the compiler context.

### Read rk4 with care

rk4 reverse at 0.11x is the widest margin in the corpus and the least
representative. The kernel is a *linear* ODE, so its four stages collapse to
`state = a*state + b*z(i)` with `a` and `b` loop-invariant. fortad's affine
analysis proves that and reduces the adjoint to two fused multiply-adds per
step with no tape, where Enzyme differentiates the stages as written and
leaves around thirty-five flops per step. Both return the same gradient.

Make the same ODE nonlinear and the margin goes away: fortad then tapes the
state and recomputes all four stages in reverse, exactly as Enzyme does. The
number measures an advantage on affine recurrences, not on Runge-Kutta.

### TBR storage boundary

The Phase 1 to-be-recorded comparison is in
[`results/p21_tbr_fortad.csv`](../results/p21_tbr_fortad.csv), with its method and
independent recurrence check in
[`results/p21_tbr_validation.txt`](../results/p21_tbr_validation.txt). The
reduction kernels store no per-iteration values after TBR. The 12-step Newton
adjoint stores its two nonlinear states (192 bytes). The nonlinear recurrence
is the boundary case: it retains one carried state per iteration, 8000 bytes
at `n=1000`. The comparison's zero-TBR baseline is deliberately conservative:
it saves every active real loop assignment, including reduction accumulators.

The separate carried-variable linearity saving is recorded in
[`results/p22_linearity_fortad.csv`](../results/p22_linearity_fortad.csv), with an
independent directional finite-difference check in
[`results/p22_linearity_validation.txt`](../results/p22_linearity_validation.txt).
For the affine RK4 recurrence, linearity removes a counterfactual 8000-byte
state tape at `n=1000`.

### Explicit OpenMP reduction emission

One-level fused positive reduction adjoints now emit `parallel do` with
race-free reduction and data-sharing clauses. The generated `erfsum` forms
compile with gfortran OpenMP and pass independent one-thread/eight-thread
directional finite-difference checks. The scoped result and its boundaries are
recorded in [`results/p27_openmp_fortad.csv`](../results/p27_openmp_fortad.csv) and
[`results/p27_openmp_validation.txt`](../results/p27_openmp_validation.txt).

### BLAS/LAPACK structured solve rule

The structured-solve result is recorded in
[`results/p32_blas_lapack_fortad.csv`](../results/p32_blas_lapack_fortad.csv), with
the generated-code oracle and the Enzyme comparison protocol in
[`results/p32_blas_lapack_validation.txt`](../results/p32_blas_lapack_validation.txt).
The `dgesv` rule is generated and linked against LAPACK/BLAS in the
recorded compiler environment. The Enzyme numbers are the existing Ryzen 9 direct-solve fixture, so
they establish the performance context without being presented as a same
machine or same implementation timing.

### Nonlinear-root implicit rule

The scalar-root implicit function theorem oracle and the Enzyme-through-Newton
comparison are recorded in [`results/p33_implicit_root_fortad.csv`](../results/p33_implicit_root_fortad.csv)
and [`results/p33_implicit_root_validation.txt`](../results/p33_implicit_root_validation.txt).
The registry rule differentiates the converged equation and emits no Newton
iteration tape. The Enzyme values come from the existing Ryzen 9 fixture and
are labelled as a cross-record comparison.

### Fixed-point adjoint rule

The Christianson two-phase result is recorded in
[`results/p34_fixed_point_fortad.csv`](../results/p34_fixed_point_fortad.csv), with
the remote oracle and comparison boundary in
[`results/p34_fixed_point_validation.txt`](../results/p34_fixed_point_validation.txt).
The available reference is implicit products versus fresh complete re-solves.
The separate Enzyme Richardson-trace workload is not presented as the same
fixed-point benchmark.

### FFT, quadrature, interpolation, and special-function rules

The representative rule table and oracle are recorded in
[`results/p35_library_rules_fortad.csv`](../results/p35_library_rules_fortad.csv)
and [`results/p35_library_rules_validation.txt`](../results/p35_library_rules_validation.txt).
The existing FFT, fixed-quadrature, and `erf` records provide performance
context. The new multi-call fortad oracle is labelled separately from those
historical cross-engine measurements.

Regenerate with `scripts/build_{enzyme,fortnum,fortfem}_suite.sh`, then
`python3 scripts/plot_vs_enzyme.py`. When the sweep result exists, the plotting
script also writes `results/fortad_vs_enzyme_size_sweep.png`.

## Repository boundary

`fortad` keeps only what a contributor must run on every change: unit tests and
microbenchmarks that finish in seconds. Everything expensive lives here:
multi-engine builds, LLVM and Enzyme plugin toolchains, Julia and Python
environments, large workloads, and scaling sweeps that take hours.

| | [fortad](https://github.com/lazy-fortran/fortad) | fortad-bench |
|---|---|---|
| Tests that gate every commit | yes | no |
| Microbenchmarks (seconds) | yes | no |
| Cross-engine comparison | no | yes |
| Competing engine toolchains | no | yes |
| Large workloads and scaling sweeps | no | yes |
| Committed measurement records | headline numbers only | full records |
| Correctness oracles | yes, in-tree | yes, cross-engine corroboration |

A change to fortad that claims a performance result cites a run recorded here.
A change here never gates a fortad commit.

## What gets measured

Both metrics are recorded for every engine and mode.

**Runtime.** Complete-workload wall clock is primary. Also peak resident memory,
tape or checkpoint bytes, and, for the emitted Fortran, whether the compiler
vectorised the kernel, read from its own vectorisation report.

**Build time.** Wall clock from unmodified sources to a runnable derivative,
split into: toolchain setup (amortised, reported separately), AD transformation,
and compilation. Also generated-code size, and incremental rebuild time after a
one-line change to the primal. An LLVM plugin pass and a cached `.f90` are very
different products here, and the numbers should say so.

**Modes.** forward (Jacobian-vector product, JVP) · reverse (vector-Jacobian product, VJP) · vector forward · vector reverse ·
forward-over-reverse (Hessian-vector product, HVP) · dense Hessian · sparse-compressed Jacobian ·
sparse-compressed Hessian · higher-order Taylor. A mode an engine does not
support is recorded as unsupported, never as a win by default.

**Scaling.** In active-input count, output count, direction count, and problem
size, because those dimensions are what flip the forward-versus-reverse verdict
and what separate vector mode from repeated scalar mode.

## Engines

Each engine is an adapter under `engines/` that builds a case and reports timings
through the same interface. An engine that cannot build is recorded as absent,
not as a failure of the case.

| Engine | Level | Language | Notes |
|---|---|---|---|
| **fortad** | Fortran AST/IR → Fortran | Fortran | the subject |
| analytical | hand-derived | Fortran | the ceiling, not a competitor |
| finite differences | n/a | Fortran | accuracy floor and independent oracle |
| Enzyme + flang-new | LLVM IR | Fortran | primary runtime target |
| Enzyme + LFortran | LLVM IR | Fortran | |
| Enzyme + Clang | LLVM IR | C++ | for ported C++ cases such as VMEC++ |
| Tapenade | source transformation | Fortran | primary source-level target |
| Clad | Clang AST → C++ | C++ | AST-level comparison point |
| CoDiPack | expression templates | C++ | fastest overloading tape |
| ADOL-C | tape | C++ | reference semantics, sparse drivers |
| Adept | expression templates | C++ | |
| Sacado | templates | C++ | forward-over-reverse |
| JAX | jaxpr → XLA | Python | |
| PyTorch | tape / dynamo | Python | |
| Enzyme.jl | LLVM IR | Julia | |
| Mooncake.jl | typed SSA | Julia | mutation-heavy reverse mode |
| ForwardDiff.jl | overloading | Julia | chunked vector forward |

Copyleft engines (CoDiPack, Clad, ColPack-dependent drivers) are built and run as
**separate processes or separate builds**. Their numbers enter this repository.
their code does not. See [LEGAL.md](../LEGAL.md).

## Cases

Each case under `cases/` fixes the mathematics, the inputs, the outputs, and the
validation criteria, then provides one implementation per engine language. The
problem never changes between engines: only the derivative mechanism does.

Planned extensions:

1. **`vmec-jacobian`**: the VMEC++ half-grid Jacobian kernel. We already have
   measured Enzyme forward and reverse numbers for the C++ version. The Fortran
   port written *idiomatically*, rather than in the allocation-free flat-buffer
   form Enzyme requires, is fortad's go/no-go head-to-head.
2. **`heat1d`**: the fixed 1D heat-equation step from
   [differentiable-fortran](https://github.com/lazy-fortran/differentiable-fortran),
   whose contract and protocol this repository inherits rather than reinvents.
3. **`fortnum-kernels`**: kernels from
   [fortnum](https://github.com/lazy-fortran/fortnum) that already carry an
   `analytical` derivative candidate and committed baselines, so the first
   results are three-way comparisons needing no new infrastructure.
4. **`adbench`**: Gaussian mixture model (GMM), bundle adjustment, hand tracking,
   long short-term memory (LSTM). The standard
   controlled variants of the workloads discussed in Enzyme papers, reused from
   differentiable-fortran under Apache-2.0; see PROVENANCE.md.
5. **`solve-heavy`**: a Newton solve and a fixed-point iteration, testing
   implicit differentiation and Christianson's two-phase adjoint against
   engines that differentiate the iterations. No margin has been measured.
6. **`sparse`**: Jacobians and Hessians with exploitable structure.
7. **`scaling`**: synthetic sweeps in input, output, and direction count.

### itpplasma language cases

Runtime-polymorphism cases:

- [runtime `SELECT TYPE` with deferred child bindings](../cases/itpplasma/polymorphic_select_type/README.md)
- [`CLASS IS` and `CLASS DEFAULT`](../cases/itpplasma/class_is_default/README.md)
- [factory-created polymorphic allocatable](../cases/itpplasma/factory_allocatable/README.md)
- [dynamic callback refusal](../cases/itpplasma/dynamic_callback_refusal/README.md)
- [`SELECT TYPE` callback replacement](../cases/itpplasma/callback_select_type/README.md)
- [abstract deferred binding refusal](../cases/itpplasma/abstract_deferred_refusal/README.md)
- [polymorphic ownership refusal](../cases/itpplasma/polymorphic_ownership_refusal/README.md)
- [`class(*)` callback-context refusal](../cases/itpplasma/callback_context_refusal/README.md)

Positive cases run every supported runtime arm against fixed values and hand
derivatives. The runtime `SELECT TYPE` case measures both JVP and VJP paths for
linear and quadratic deferred child bindings. Its reverse oracle also uses
central differences and the adjoint identity. Refusal cases first validate the
primal arms and central finite differences.
The case pages give formulas and commands. Measurements are in the
[`TYPE IS` record](../results/itpplasma_polymorphic_select_type_validation.txt) and
the [`advanced record`](../results/itpplasma_polymorphism_advanced_validation.txt).
The [`callback record`](../results/itpplasma_callback_boundary_validation.txt)
also proves that an unsupported procedure-pointer call fails by name and leaves
no derivative file.

The advanced OO boundary record
([`itpplasma_oo_boundaries_validation.txt`](../results/itpplasma_oo_boundaries_validation.txt))
adds three valid primal oracles: abstract deferred bindings, an allocatable
polymorphic owner with `move_alloc` and finalization, and procedure pointers
with a `class(*)` context. Each checks fixed values and central finite
differences, then records FortAD's nonzero refusal and confirms that no
derivative file is left behind. The separate positive runtime `SELECT TYPE`
case covers the bounded deferred-binding path. These records cover the
remaining ownership and callback boundaries.

Procedure-interface and complex-value boundaries:

- [optional and keyword arguments](../cases/itpplasma/optional_keyword/README.md):
  generated optional JVP plus hand/finite-difference oracle on present and
  absent call paths.
- [generic rank selection](../cases/itpplasma/generic_dispatch/README.md): the
  scalar and rank-one overloads run and validate independently, while the
  transform records the B9 refusal.
- [complex arithmetic JVP](../cases/itpplasma/complex_real_jacobian/README.md):
  positive real-coordinate path covering `conjg`, `cmplx`, `aimag`, and complex
  multiplication.

The paired measurements and refusal diagnostics are in the
[`procedure-interface record`](../results/itpplasma_interfaces_validation.txt).
Expected refusals are progress evidence, not performance wins.
The full positive/refusal acceptance matrix is in the
[application case contracts](../cases/itpplasma/manifest.toml).

FortAD also has an in-tree bounded concrete type-bound-call oracle for a
same-file `type(t)` receiver with default implicit `PASS`.
[`test_type_bound_oracle.f90`](https://github.com/lazy-fortran/fortad/blob/a9540a5/test/test_type_bound_oracle.f90)
covers JVP, VJP, finite differences, and explicit refusal cases. A timed bench
case for that slice is still open. Active receiver cotangents and runtime
overrides are outside its contract.

## The study corpus

This repository also holds the field survey that fortad's design rests on,
because it belongs next to the engines rather than next to the compiler.

- **[`docs/upstreams.toml`](../docs/upstreams.toml)**: 39 third-party AD projects,
  pinned to exact Git commits or marked metadata-only, with licence, the paths
  worth reading, and what we want to learn from each. `scripts/fetch_upstreams.py`
  clones Git entries into a gitignored `upstream/` tree and records each local
  commit, tree, and licence file in the ignored licence inventory.
  Run `scripts/fetch_upstreams.py --audit-pins` for the offline pin and checkout
  audit. It fails on floating refs, wrong commits, dirty trees, or origin
  mismatches without inventing hashes.
- **[Tapenade corpus](../docs/tapenade-corpus.md)**: commit `e59864c`, with tree
  `17288bdf`, contains 10,977 tracked files and 2,014 candidate cases. Run
  `scripts/fetch_upstreams.py --corpus tapenade` to fetch, verify, and write the
  gitignored local inventory. The committed
  [`status ledger`](../cases/tapenade-exact/inventory/tapenade-status.csv) is checked by the same
  audit. Sixty-four rows now have runnable FortAD evidence. The ledger
  contains 673 classified pure-Fortran rows (1,181 of 2,014 candidates overall):
  64 runnable cases, 134 measured expected refusals, 34 invalid-upstream
  closures, 381 additional FortAD feature boundaries, and 60 other bounded
  evidence closures. Another
  508 rows have no supported
  Fortran input: 506 contain only C, C++, CUDA, or Julia source, and two contain
  no recognized source. Tapenade was not run for those rows. The remaining
  833 rows are queued: 759 pure-Fortran rows and 74 mixed-language rows.
  The first [set01 support
  cases](../cases/tapenade-set01/README.md) link
  their manifest, runner, oracles, and measurements, and record exact upstream
  paths. The companion
  [`bd01--bd03 tranche`](../cases/tapenade-set01/tranche-l-bd-ht.md) adds fresh
  Tapenade parser/tangent/adjoint generation checks for nested calls and the
  split boundary, plus independent numerical oracles. The [`lh085`/`lh092`
  tranche](../cases/tapenade-set01/tranche-n-lh083-096.md) adds large-expression
  and nested-call support with the same independent gates. The [`lh086` tranche](../cases/tapenade-set01/tranche-o-lh086.md)
  adds a bounded Newton-map port with hand JVP/VJP and adjoint checks. The
  [`lh018` tranche](../cases/tapenade-set01/tranche-q-lh018.md) adds a same-file
  function-composition case with a closed-form array/scalar JVP/VJP. The
  [`lh007` refusal](../cases/tapenade-set01/lh007.md), [`lh009` refusal](../cases/tapenade-set01/lh009.md),
  [`lh011` refusal](../cases/tapenade-set01/tranche-q-lh011.md), and [`lh015` refusal](../cases/tapenade-set01/tranche-lh015.md)
  add independently checked exact-source boundaries. The
  parallel cross-set tranche adds `set01/bd05`, `set02/lh150`, `set03/ht09`,
  `set04/lh110`, `set05/v052`, and `set06/v234`; each has a pinned manifest,
  fresh Tapenade parser/tangent/reverse compilation, and an independent
  hand/finite-difference/adjoint oracle. See the [cross-set case records](../cases/tapenade-set02/tranche-a-lh150.md),
  [ht09](../cases/tapenade-set03/tranche-p-ht09.md),
  [lh110](../cases/tapenade-set04/tranche-a-lh110.md),
  [v052](../cases/tapenade-set05/tranche-v052.md), and
  [v234](../cases/tapenade-set06/tranche-a-v234.md).
  The shard-3 `set05/v125` and `set05/v137` tranche adds fresh exact-source
  Tapenade parser/forward/reverse generation, strict generated compilation,
  FortAD JVP/VJP ports, and independent hand, finite-difference, and adjoint
  checks. See [its case record](../cases/tapenade-set05-shard3-v125-v137/README.md)
  and [validation result](../results/tapenade_set05_shard3_v125_v137_validation.txt).
  The shard-0 `set04/lh148` `module1::toto` entry is also promoted with
  exact-source hashes, fresh three-mode Tapenade generation, strict FortAD
  forward/reverse compilation, and an independent product oracle; see its
  [case record](../cases/tapenade-set04/lh148/notes.md).
  The next `set05/v054` `f_vector` entry adds a pure assumed-shape array
  function with generic and elemental companions, fresh three-mode Tapenade
  generation, strict FortAD JVP/VJP compilation, and an independent vector
  reciprocal oracle; see its [case record](../cases/tapenade-set05/tranche-v054.md).
  The `set05/v060` `M::func(t,u)` entry adds a small standards-clean function
  with exact upstream hashes, fresh three-mode Tapenade generation, strict
  FortAD forward/reverse compilation, and an independent average-function
  hand/finite-difference/adjoint oracle; see its [case record](../cases/tapenade-set05/v060_manifest.toml)
  and [validation result](../cases/tapenade-set05/v060_result.txt).
  The subsequent `set05/v064` `LIB::mppsum_real(ptab)` entry records the same
  exact-source, fresh-Tapenade, strict FortAD, harness, and independent
  hand/finite-difference/adjoint gates; see its [manifest](../cases/tapenade-set05/v064_manifest.toml)
  and [validation result](../cases/tapenade-set05/v064_result.txt).
  The next queue-selected pure-Fortran `set05/v065`
  `LIB::mppsum_real2(ptab,cst,str)` entry records the same gates with `ptab`
  active and passive `cst`; its exact ten loop assignments are represented by
  a standards-clean vector value map, not a repaired upstream source. See its
  [manifest](../cases/tapenade-set05/v065_manifest.toml) and
  [validation result](../cases/tapenade-set05/v065_result.txt).
  The following queue-selected `set05/v066` `RUN::s(mb1,mb2,mb3,mb4)` row is
  recorded as an invalid-upstream closure: its generic `FUNC` interface is
  ambiguous because specific procedures differ only by array extent, and the
  selected procedure also calls it with unmatched 10x50 and 10x70 actuals.
  Exact and stored sources, fresh pinned Tapenade outputs, and FortAD refusal
  diagnostics are measured; no repaired source or derivative oracle is claimed.
  See its [case notes](../cases/tapenade-set05/v066_notes.md) and
  [validation result](../cases/tapenade-set05/v066_result.txt).
  The following queue-selected `set05/v067` `RUN::s(mb1,mb2,mb3)` row is
  recorded as an expected modern-Fortran refusal: exact and stored sources use
  nonstandard `REAL*8`, so strict F2018 rejects them while legacy mode is only
  a control. Fresh pinned Tapenade products compile in legacy mode but hit the
  same strict boundary; FortAD exact parser extraction passes, while
  forward/reverse refuse the generic call without derivative output. See its
  [case notes](../cases/tapenade-set05/v067_notes.md) and
  [validation result](../cases/tapenade-set05/v067_result.txt).
  The following queue-selected `set05/v068` `RUN::s(mb1,mb2,mb3)` row is
  recorded as an invalid-upstream closure: its generic `FUNC` calls have no
  matching specific procedure for the `real(wp)` and `REAL*8` actuals. Exact
  and stored sources, fresh pinned Tapenade outputs, and FortAD refusal
  diagnostics are measured under strict and legacy compiler controls; no
  repaired source or numerical derivative claim is made. See its [case notes](../cases/tapenade-set05/v068_notes.md)
  and [validation result](../cases/tapenade-set05/v068_result.txt).
  The next deterministic queue shard closes four compiler-clean,
  no-missing-dependency rows (`set05/v196`, `set05/v202`, `set06/v220`, and
  `set06/v232`). Tapenade completes all three probes, while FortAD records
  exact refusal or invalid-generated-interface boundaries. Their independent
  oracle checks defined primal behavior only and makes no derivative-support
  claim. See the [shard manifest and result](../cases/tapenade-exact/next/README.md).
  The current modern-feature shard then closes `set04/ptr08`, `set04/ptr07`,
  `set06/v243`, and `set05/v180`, covering recursive pointer ownership, pointer
  alias/lifetime cleanup, and optional-rank generic interfaces. Their exact
  Tapenade/FortAD probes and independent primal/source/refusal models are in
  the [modern-feature shard](../cases/tapenade-exact/next-modern/README.md).
  The next8 shard closes four compiler-clean, no-missing-dependency rows:
  `set03/cmv07`, `set10/lh234`, `set06/v237`, and `set03/cm30`. Fresh Tapenade
  probes pass; FortAD records explicit global-state, derived-component,
  module-pointer, and pointer-lifetime boundaries, with independent primal or
  refusal oracles. See the [next8 shard manifest and result](../cases/tapenade-exact/next8/README.md).
  The next9 shard closes `set06/v290`, `set03/cm33`, `set03/lh056`, and
  `set03/cm26`. Fresh Tapenade probes pass; FortAD records nested-procedure,
  module-state, and pointer-storage boundaries with independent arithmetic and
  ownership oracles. See the [next9 shard manifest and result](../cases/tapenade-exact/next9/README.md).
  The next10 through next16 shards add twenty-eight more compiler-clean rows with
  fresh three-mode probes, exact source hashes, and independent behavioral
  contracts. The next13 rows are `set06/v364`, `set04/lh112`, `set03/lh051`,
  and `set03/cm25`; the next14 rows are `set04/v004`, `set07/v531`,
  `set04/lh108`, and `set04/v048`; see the [next13 shard](../cases/tapenade-exact/next13/README.md)
  and [next14 shard](../cases/tapenade-exact/next14/README.md).
  The next15 shard adds `set05/v077`, `set11/vpf20`, `set10/lh230`, and
  `set10/lh232`, covering overloaded operators, nested derived-type arithmetic,
  and explicit COMMON/SAVE pointer-storage refusals. See the
  [next15 shard](../cases/tapenade-exact/next15/README.md).
  The next16 shard adds `set03/cm05`, `set03/cm10`, `set03/cm34`, and
  `set03/lh013`, covering pointer-result aliasing, allocation lifetime,
  module-level mutable state, and a runnable derived-type affine procedure.
  See the [next16 shard](../cases/tapenade-exact/next16/README.md).
  The next17 shard adds the next four queue-order set01 rows, with explicit
  active-I/O, character-substring, legacy-labeled-DO, and invalid-generated-
  interface boundaries. See the
  [next17 shard](../cases/tapenade-exact/next17/README.md).
  The next18 shard closes `set01/lh099`, `lh101`, `lh106`, and `lh108` in queue
  order, recording explicit DO WHILE, COMMON/derived-storage, reverse
  dependent-selection, and COMMON/undefined-storage boundaries. See the
  [next18 shard](../cases/tapenade-exact/next18/README.md).
  The next19 shard closes the following queue-order rows `set01/lh110` through
  `set01/lh113`, recording legacy inference, array liveness, missing-reference
  and generated-interface, and invalid DO-variable boundaries. See the
  [next19 shard](../cases/tapenade-exact/next19/README.md).
  The next20 shard closes the following queue-order rows `set01/lh114`,
  `lh115`, `lh117`, and `lh118`, recording dependent inference, mutating call
  actuals, COMMON state, and active-I/O boundaries. See the
  [next20 shard](../cases/tapenade-exact/next20/README.md).
  The next21 shard closes `set01/lh119` through `lh122`, recording active-I/O,
  legacy-GOTO, nested-DO-WHILE, and legacy-labeled-DO boundaries. See the
  [next21 shard](../cases/tapenade-exact/next21/README.md).
  The next23 modern-feature shard selects four compiler-clean, dependency-safe
  rows by deterministic feature score and queue-order tie break: `set04/v035`,
  `set03/cm35`, `set03/cmv01`, and `set06/v307`. It records module-state,
  pointer-alias, generated-interface, and reverse-dependent boundaries with
  independent oracles. See the [next23 shard](../cases/tapenade-exact/next23/README.md).
  The next24 modern-feature shard selects `set07/v398`, `set07/v529`,
  `set04/lh142`, and `set11/vpf21` by the same score and tie-break rule. It
  records nested pointer-derived context, two module-state refusals, and an
  overloaded derived-type context boundary with independent oracles. See the
  [next24 shard](../cases/tapenade-exact/next24/README.md).
  The next25 modern-feature shard selects `set06/v346`, `set07/v397`,
  `set11/vpf15`, and `set03/cm23` by the same score and real-entry rule. It
  records pointer-alias, generic-call, allocatable-call, and generated
  derived-type-context boundaries with fresh probes and independent oracles.
  See the [next25 shard](../cases/tapenade-exact/next25/README.md).
  The next26 wave6 modern-feature shard selects `set04/lh113`,
  `set11/ompl07`, `set05/v179`, and `set06/v341` by the same score and
  real-entry rule. It records module-state, OpenMP, active-I/O, and
  allocatable-derived-component boundaries with fresh probes and independent
  oracles. See the [next26 wave6 shard](../cases/tapenade-exact/next26-wave6/README.md).
  The next31 modern-feature shard closes `set03/bd17`, `set04/lh126`,
  `set06/v254`, and `set05/v144` with fixed scores 26, 25, 24, and 22. It
  records dependent-inference, passed-procedure callback/module-state,
  module-alias independent-inference, and local-interface refusals with exact
  hashes and independent behavior/refusal oracles. See the [next31 shard
  manifest and result](../cases/tapenade-exact/next31/README.md); none is
  classified as invalid upstream.
  The next32 modern-feature shard closes `set03/lh094`, `set04/ptr09`,
  `set06/v222`, and `set07/v436`, all at fixed score 20. It records
  derived-type, pointer-association, local-interface, and derived-pointer
  FortAD refusals with exact hashes and independent bounded behavior/refusal
  oracles. See the [next32 shard manifest and result](../cases/tapenade-exact/next32/README.md);
  none is classified as invalid upstream.
  The next33 modern-feature shard closes `set11/mvo02`, `set07/v460`,
  `set04/v031`, and `set05/v148`, at fixed scores 20, 19, 18, and 18. It
  records same-file call mapping, local-interface, generic-swap, and reverse
  dependent-inference boundaries with fresh exact-source probes and independent
  behavioral/refusal oracles. See the [next33 shard manifest and result](../cases/tapenade-exact/next33/README.md);
  none is classified as invalid upstream.
  The next34 modern-feature shard closes `examples/big01/v235`, `set04/lh127`,
  `set04/lh134`, and `set04/lh146`, all at fixed score 17. It records three
  deliberate module-state refusals and one explicit local allocatable-lifetime
  reverse refusal, with exact hashes and independent behavior/refusal oracles.
  See the [next34 shard manifest and result](../cases/tapenade-exact/next34/README.md);
  none is classified as invalid upstream.
  The next36 modern-feature shard closes `set06/v311`, `set06/v357`,
  `set11/vmp09`, and `openmp/examples/tinymgopt`, at fixed scores 32, 32, 32,
  and 30. It records three generated-interface strict-syntax boundaries and
  one active-I/O refusal at line 51, with fresh exact-source probes and
  independent behavioral/refusal oracles. See the [next36 shard manifest and
  result](../cases/tapenade-exact/next36/README.md); none is classified as
  invalid upstream.
  The next37 modern-feature shard closes `set05/v182`, `set07/v499`,
  `set10/lh233`, and `set11/vpf23`, at fixed scores 32, 30, 24, and 24. It
  records generic-call, formatted-I/O, whole-file program-unit, and
  allocatable-dummy call boundaries with fresh exact-source probes and
  independent behavioral/refusal oracles. See the [next37 shard manifest and
  result](../cases/tapenade-exact/next37/README.md); none is classified as
  invalid upstream.
  The next38 modern-feature shard closes `set10/lh215`, `set10/lh216`,
  `set12/mvo11`, and `set07/v472`, at fixed scores 24, 24, 24, and 22. It
  records array-reduction, `SPREAD` parser/forward support with a reverse
  dependent-inference boundary, local-interface, and generated function-result
  boundaries with fresh exact-source probes and independent
  behavioral/refusal oracles. See the [next38 shard manifest and
  result](../cases/tapenade-exact/next38/README.md); none is classified as
  invalid upstream.
  The next39 modern-feature shard closes `set10/v297`, `set11/vpf06`,
  `set05/v173`, and `set04/lh150`, at fixed scores 20, 20, 18, and 17. It
  records two reverse dependent-inference refusals, one reverse generated
  rank error, and one multiple-allocation lifetime refusal with fresh
  exact-source probes and independent behavioral/refusal oracles. See the
  [next39 shard manifest and result](../cases/tapenade-exact/next39/README.md);
  none is classified as invalid upstream.
  The next40 modern-feature shard closes `set05/v098`, `set05/v099`,
  `set05/v100`, and `set06/v263`, all at fixed score 17. It records three
  legacy derived-type declaration refusals and one reverse dependent-inference
  refusal, with fresh exact-source probes and independent behavioral/refusal
  oracles. See the
  [next40 shard manifest and result](../cases/tapenade-exact/next40/README.md);
  none is classified as invalid upstream.
  The next41 modern-feature shard closes `set06/v371`, `set06/v372`,
  `set07/v396`, and `set07/v403`, all at fixed score 17. It records three
  module-level allocatable mutable-state refusals and one local derived-type
  declaration refusal, with fresh exact-source probes and independent
  behavioral/refusal oracles. See the
  [next41 shard manifest and result](../cases/tapenade-exact/next41/README.md);
  none is classified as invalid upstream.
  The next42 modern-feature shard closes `set03/lh068`, `set04/v002`,
  `set04/v003`, and `set04/v012`, all at fixed score 16, with derived-type,
  generated-interface, dependent-inference, and active-I/O boundaries. See the
  [next42 shard manifest and result](../cases/tapenade-exact/next42/README.md);
  none is classified as invalid upstream.
  The next43 modern-feature shard closes `set04/v018`, `set04/v043`,
  `set07/v496`, and `set10/lh238`, all at fixed score 16, with active-I/O,
  generated-interface, local-interface, and derived-type boundaries. See the
  [next43 shard manifest and result](../cases/tapenade-exact/next43/README.md);
  none is classified as invalid upstream.
  The next44 modern-feature shard closes `set06/v315`, `set03/lh087`,
  `set11/html01`, and `set03/bd09`, with MPI call-rule, vector-subscript,
  BIND(C)/COMMON, and pointer-allocation boundaries. `set03/lh087` now passes
  FortAD parser, forward, and reverse generation with strict generated-source
  compilation; the other actionable rows retain their boundaries. The latter
  is an invalid-upstream closure because the exact source allocates `cindex`
  twice; see the [next44 shard manifest and result](../cases/tapenade-exact/next44/README.md).
  The next45 modern-feature shard closes four pointer-alias cases:
  `set03/cm01`, `set03/cm02`, `set03/cm03`, and `set06/v338`. All four are
  valid upstream cases with reproducible pointer storage-identity refusals;
  `v338` additionally contains module-level mutable state. See the
  [next45 shard manifest and result](../cases/tapenade-exact/next45/README.md).
  The next46 modern-feature shard closes `set04/v036`, `set06/v274`,
  `set06/v275`, and `set03/cm17`. The interval cases are explicit
  global-mutable-state policy boundaries; `cm17` is a pointer storage-identity
  boundary. Tapenade passes all three modes for each case, while FortAD
  reproducibly refuses them with independent bounded behavioral oracles. See
  the [next46 shard manifest and result](../cases/tapenade-exact/next46/README.md).
  The next47 modern-feature shard closes `set03/cm27`, `set03/cm28`,
  `set03/lh052`, and `set05/v118`, four score-14 pointer cases selected in
  queue order. Tapenade passes all three modes for each case; FortAD records
  pointer/TARGET storage-identity refusals with independent pointer-state or
  two-target derivative oracles. See the
  [next47 shard manifest and result](../cases/tapenade-exact/next47/README.md).
  The next48 modern-feature shard closes `set05/v153`, `set05/v155`,
  `set06/v246`, and `set06/v280` in committed queue order, recording
  no-independent-variable, derived-type-constructor, and
  invalid-generated-interface boundaries. Its probe base is FortAD `f47e2ef`
  with FortFront `35241746`; see the
  [next48 shard manifest and result](../cases/tapenade-exact/next48/README.md).
  The next49 modern-feature shard closes 48 compiler-clean, dependency-safe
  callable procedure roots selected by the fixed score and queue order. Tapenade
  passes all three modes for every exact root; current FortAD generates all
  three products for 14 and records explicit phase-specific refusals for 34,
  with independent source-map or refusal oracles and exact source/reference
  hashes. Its historical probe base is FortAD `2636206` with FortFront
  `35241746`; the evidence describes those versions. See the [next49 shard manifest and
  result](../cases/tapenade-exact/next49/README.md).
  The next50 modern-feature shard closes 48 further compiler-clean,
  dependency-safe callable roots: one score-4 root, 44 score-3 roots, and the
  first three score-0 roots in committed queue order. Tapenade passes all three
  modes for every root; historical FortAD `97a9343` generates all three products
  for 14 and records explicit phase-specific refusals for 34. Independent
  source-map/refusal oracles, exact source/reference hashes, full phase
  diagnostics, and current FortAD/FortFront pins are in the
  [next50 shard manifest and result](../cases/tapenade-exact/next50/README.md).
  The next51 modern-feature shard closes the next 48 compiler-clean,
  dependency-safe callable roots after next50. All remaining eligible roots had
  score 0, so the cutoff is committed queue order. Tapenade passes parser,
  forward, and reverse for all 48 exact roots; historical FortAD `cbd4517` emits
  all three products for 4 and records explicit phase-specific refusals for 44.
  Independent source-map/refusal oracles, exact hashes, full diagnostics, and
  current FortAD/FortFront pins are in the
  [next51 shard manifest and result](../cases/tapenade-exact/next51/README.md).
  Global mutable state, COMMON/module legacy, I/O, ENTRY/DATA/directive legacy,
  call mapping, dependent inference, and other refusal boundaries are intentional
  evidence boundaries, not product failures.
  The next52 shard closes the following 48 score-0 compiler-clean,
  dependency-safe, free-form callable procedure roots in committed queue order;
  program-only rows without callable procedures were excluded. Tapenade passes
  parser, forward, and reverse for all 48 exact roots; current FortAD `32af55b`
  emits all three products for 16 and records explicit phase-specific refusals
  for 32. Independent source-map/refusal oracles, exact hashes, full diagnostics,
  and current FortAD/FortFront pins are in the
  [next52 shard manifest and result](../cases/tapenade-exact/next52/README.md).
  The next53 shard closes 48 further compiler-clean, dependency-safe callable
  roots after next52: 17 free-form roots followed by 31 fixed-form roots in
  committed queue order. Tapenade passes parser, forward, and reverse for all
  48 exact roots; current FortAD `9244637` emits all three products for 6 and
  records explicit phase-specific refusals for 42. Independent source-map and
  refusal oracles, exact hashes, full diagnostics, and current FortFront
  `28ac5340` provenance are in the
  [next53 shard manifest and result](../cases/tapenade-exact/next53/README.md).
  [`static triage`](../cases/tapenade-exact/inventory/tapenade-static.jsonl) records tracked source
  files plus syntactic entry-point, include, and module dependency hints. It is
  discovery evidence only, not a parse, build, transformation, or correctness
  result. The deterministic [Fortran queue](../cases/tapenade-exact/inventory/tapenade-fortran-queue.md)
  partitions the remaining rows into mixed-language, historical-failure,
  no-entry-point, program, and procedure candidates without changing their
  `untriaged` status. Include targets are recorded only as dependency-risk
  signals.
  The compiler-backed [Fortran triage report](../cases/tapenade-exact/inventory/tapenade-fortran-compiler.md)
  is the next evidence layer: it runs every tracked `.f*` source individually
  with strict `gfortran -fsyntax-only` flags, records per-file exit status and
  diagnostic hashes, and keeps include fragments explicit without compiling
  them as standalone units. `compiled` means compiler acceptance only. It is
  not a FortAD, Tapenade, runtime, or derivative-support result.
  The deterministic [pure-Fortran batch manifest](../cases/tapenade-exact/inventory/tapenade-fortran-batch.md)
  joins those file results with static entry-point hints for every pure-Fortran
  queue row. Its `next_action` values only schedule the next probe. They do not
  change the ledger or claim transformation support.
  The manifest-aware [source probe](../scripts/probe_tapenade_fortad.py) is the
  next automation layer. A single manifest or case runs pinned Tapenade and
  FortAD parser/forward/reverse probes, preserves generated source and full
  stdout/stderr diagnostics, and writes a machine-readable JSON result. Queue
  mode supports deterministic shards and parallel jobs:

  ```bash
  scripts/probe_tapenade_fortad.py --manifest cases/tapenade-set01/lh093/manifest.toml
  scripts/probe_tapenade_fortad.py --queue --shard-count 8 --shard-index 0 \
    --jobs 4 --result-dir /var/tmp/fortad-tapenade-probes
  scripts/probe_tapenade_fortad.py --case nonRegressions/set01/B01 \
    --all-entry-points --result /var/tmp/b01-probes.jsonl
  ```

  Queue mode automatically expands every canonical source procedure, suffixes
  each result directory with its root name, and never selects one procedure
  silently. A single case can request the same behavior with
  `--all-entry-points`; rows with no discoverable procedure are recorded
  without transforming them. Probe output is evidence for triage, not an
  independent derivative oracle.
  The bounded [known-failure and large-example shard](../cases/tapenade-exact/inventory/tapenade-known-failures.md)
  records strict/legacy compiler and Tapenade parser probes for 59 rows. Its
  `runnable` label is source viability only. Those rows remain untriaged until
  generated-code and independent numerical-oracle gates are added.
  The small `todoF90/REFERENCES/v420` row has now cleared those gates as a
  bounded support case: its [manifest, port, and independent oracle](../cases/tapenade-known-failures/v420/README.md)
  link to the [end-to-end record](../results/tapenade_known_failure_v420_validation.txt).
  The abstract OO boundary is an explicit expected refusal in
  [`f03typf01`](../cases/tapenade-set12/f03typf01.md), with an independent
  child-value/finite-difference oracle and generated-source rejection record.
  The modern set12 tranche adds exact-source refusal evidence for mutable
  module state and procedure-pointer dispatch in
  [`cmplxstep01`, `f03typf01`, and `f03fptr01`](../cases/tapenade-set12/modern-tranche-a.md).
- **[`docs/reading-list.md`](../docs/reading-list.md)**: the literature, curated by
  hand and tiered by reading order, with checked DOIs and arXiv links, marking
  which items are freely available and which need institutional access.
- **[`docs/bibliography.bib`](../docs/bibliography.bib)**: the same works as BibTeX
  for citation and Zotero import.

Metadata is committed. Checkouts and full text are not.

## Layout

```
cases/      one directory per workload: statement, reference data, per-language sources
engines/    one adapter per AD engine: build, run, report
harness/    timing, memory, vectorisation-report parsing, result schema
results/    committed measurement records, one file per (machine, date, run)
scripts/    fetch_upstreams.py, environment setup, sweep drivers, plotting
docs/       upstreams manifest, reading list, method
upstream/   gitignored: third-party study checkouts
literature/ gitignored: locally held papers
```

## Rules for a number to count

1. The derivative passed an **independent oracle** first: hand-derived
   analytical, finite differences with a convergence test, the adjoint identity
   `⟨u, Jv⟩ = ⟨Jᵀu, v⟩` for Jacobian `J`, output seed `u` and input direction
   `v`, or [fortsym](https://github.com/lazy-fortran/fortsym).
   Agreement between two AD engines is corroboration, never the oracle.
2. Machine, OS, compiler and version, engine revision, flags, and measurement
   method are recorded in the result file. A number without them is discarded.
3. Build time and runtime are reported together. A runtime win reported without
   its build cost is incomplete.
4. Every engine gets its best documented configuration. A loss to a badly
   configured competitor is inconclusive. Results stay in the table, including
   losses.
5. Committed results are records of what happened on one machine, not promises
   about another.

## Status

The VMEC++ half-grid Jacobian is now implemented as an idiomatic Fortran port
with hand-written JVP and VJP routines. The validation harness uses a central
finite-difference step sweep and an arbitrary-cotangent adjoint identity. The
committed remote result is the first candidate-vs-candidate ceiling for fortad.
the remaining suites are unchanged.

For `nZnT=32`, `nsH=12`, and the upstream scalar-loss contract, the pinned
single-core run on an AMD EPYC 7282 was:

| Engine | Mode | microseconds/pass | Peak RSS |
|---|---|---:|---:|
| VMEC++/Enzyme | forward | 8.66 | 3280 kB |
| hand Fortran | JVP | 16.50 | 3348 kB |
| VMEC++/Enzyme | reverse | 13.68 | 3280 kB |
| hand Fortran | VJP | 20.50 | 3348 kB |

The hand implementation is therefore 1.90x slower in forward mode and 1.50x
slower in reverse mode on this run. These ratios describe this configuration.
The Fortran build took 2.901624 s.
`results/vmec_jacobian_build.csv` records the pre-existing Enzyme reference
build record and its provenance. The inner poloidal loop vectorised with
16-byte vectors in all three hand kernels. The outer radial loop did not.
The complete validation output and compiler report are generated by
[`scripts/bench_vmec_jacobian.sh`](../scripts/bench_vmec_jacobian.sh).

## Licence

The original harness uses [MIT](../LICENSE). Ported workloads retain their
upstream terms, including Apache-2.0 for differentiable-fortran sources; see
[PROVENANCE.md](../PROVENANCE.md) and [LICENSES](../LICENSES).
