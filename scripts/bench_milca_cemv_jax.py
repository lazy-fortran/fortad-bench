#!/usr/bin/env python3
"""JAX on MILCA's CEMV kernels: JAX's own AD and FortSym's leaves in JAX.

usage: bench_milca_cemv_jax.py [--threads 1] [--reference PATH] [--leaves DIR]
                               [--chunks C ...] [--sizes N ...] [--dtype float64]

Times the three products of harness/bench_milca_cemv.f90 on the points of
the stream file the Fortran harness writes, with FortSym's Fortran answers
(run scripts/build_milca_cemv.sh and build/milca_cemv/bench first). A batch
of N points repeats the 4096 reference points cyclically. Engines, all
jit-compiled and vmapped over the points:

  primal       the batch energy, as the Fortran primal kernels,
  jax-ad       jax.value_and_grad, and for the Hessians jax.jacfwd over
               jax.value_and_grad (forward over reverse, as jax.hessian),
  jax-ad-fwd   Hessians only: jax.jacfwd over jax.jacfwd (forward over
               forward),
  fortsym-jax  FortSym's leaves emitted by `fortgen-codegen jax`.

--chunks maps the vmapped point function over chunks of C points with
jax.lax.map (0 is one vmap over the whole batch); every engine is timed at
every chunk size and its best is kept, with the ratio to the best primal.
--sizes sweeps the batch size, for the GPU; outputs are checked against the
reference at 4096 points only. An engine stops growing the batch once one
call takes longer than --max-call-seconds or runs out of device memory.

Compilation is timed separately and excluded from the trials, as are the
warm-up calls. Writes results/milca_cemv_jax{tag}.csv (best chunk per
engine and size), _sweep{tag}.csv (every chunk), _check{tag}.csv and .json.
"""
import argparse
import importlib.util
import json
import os
import platform
import subprocess
import sys
import time

N_REF = 4096
TARGET_SECONDS = 0.03


def parse():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--threads", type=int, default=1,
                   help="XLA CPU threads; 1 matches the serial Fortran harness")
    p.add_argument("--reference", default="build/milca_cemv/fortsym_reference.bin")
    p.add_argument("--leaves", default="cases/milca-cemv/jax")
    p.add_argument("--tag", default="", help="suffix of the result file names")
    p.add_argument("--chunks", type=int, nargs="*", default=[0],
                   help="points per lax.map chunk, 0 for one vmap over the batch")
    p.add_argument("--sizes", type=float, nargs="*", default=[N_REF],
                   help="batch sizes in points")
    p.add_argument("--trials", type=int, default=31)
    p.add_argument("--dtype", choices=("float64", "float32"), default="float64")
    p.add_argument("--max-call-seconds", type=float, default=2.0)
    return p.parse_args()


ARGS = parse()
if ARGS.threads == 1:
    # Set before JAX starts its CPU client.
    os.environ["XLA_FLAGS"] = (os.environ.get("XLA_FLAGS", "")
                               + " --xla_cpu_multi_thread_eigen=false").strip()
    os.environ["NPROC"] = "1"

import jax  # noqa: E402
import jax.numpy as jnp  # noqa: E402
import jaxlib  # noqa: E402
import numpy as np  # noqa: E402

jax.config.update("jax_enable_x64", True)
DTYPE = np.dtype(ARGS.dtype)
TOL = {"float64": (1e-13, 1e-13), "float32": (1e-4, 1e-4)}[ARGS.dtype]


def read_reference(path):
    with open(path, "rb") as f:
        n = int(np.fromfile(f, dtype="<i4", count=1)[0])

        def take(*shape):
            size = int(np.prod(shape))
            return np.fromfile(f, dtype="<f8", count=size).reshape(shape, order="F")

        ref = {"n": n, "r": take(n), "z8": take(n, 8), "z16": take(n, 16)}
        ref["grad"] = (take(1)[0], take(n, 8))
        ref["hess"] = (take(1)[0], take(n, 8), take(n, 36))
        ref["chart"] = (take(1)[0], take(n, 16), take(n, 136))
        assert f.read() == b"", "reference file has trailing data"
    assert n == N_REF
    return ref


def load_leaf(directory, name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(directory, name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return getattr(module, name)


# Primal densities, as cases/milca-cemv/kernels.
def profiles_value(s):
    tau = -1.0 - 0.2*s + 0.05*s*s
    gp = -0.4 - 0.3*s + 0.1*s*s
    pres = 0.08*(1.0 - s)*(1.0 - s)
    return tau, gp, pres


def density_3d(r, z):
    x, yy, x_r, x_p, x_z, y_r, y_p, y_z = (z[k] for k in range(8))
    tau, gp, pres = profiles_value(x*x + yy*yy)
    return r*(-pres + ((tau*(-x_r*y_z + x_z*y_r))**2
                       + (-gp*(x*x_r + yy*y_r)*2/r + tau*(-x_p*y_r + x_r*y_p))**2
                       + (gp*(x*x_z + yy*y_z)*2/r + tau*(x_p*y_z - x_z*y_p))**2)/2.0)


def density_chart(z):
    x, yy, x_s, x_t, x_f, y_s, y_t, y_f = (z[k] for k in range(8))
    q_r, q_rs, q_rt, q_rf, _, q_zs, q_zt, q_zf = (z[k] for k in range(8, 16))
    d = q_rs*q_zt - q_rt*q_zs
    x_r = (q_zt*x_s - q_zs*x_t)/d
    x_z = (q_rs*x_t - q_rt*x_s)/d
    x_p = (x_f + ((q_zf*q_rt - q_rf*q_zt)*x_s + (q_rf*q_zs - q_zf*q_rs)*x_t)/d)/q_r
    y_r = (q_zt*y_s - q_zs*y_t)/d
    y_z = (q_rs*y_t - q_rt*y_s)/d
    y_p = (y_f + ((q_zf*q_rt - q_rf*q_zt)*y_s + (q_rf*q_zs - q_zf*q_rs)*y_t)/d)/q_r
    w = density_3d(q_r, jnp.stack([x, yy, x_r, x_p, x_z, y_r, y_p, y_z]))
    return d*w


def profiles_jet(s):
    """Values and first two s derivatives, as cemv_fortsym's profiles."""
    return (-1.0 - 0.2*s + 0.05*s*s, -0.2 + 0.1*s, 0.1,
            -0.4 - 0.3*s + 0.1*s*s, -0.3 + 0.2*s, 0.2,
            0.08*(1.0 - s)*(1.0 - s), -0.16*(1.0 - s), 0.16)


def over_points(point, chunk):
    """point vmapped over the batch, or lax.map over chunks of vmapped points."""
    def run(*args):
        n = args[0].shape[0]
        if not chunk or chunk >= n:
            return jax.vmap(point)(*args)
        split = tuple(a.reshape((n//chunk, chunk) + a.shape[1:]) for a in args)
        out = jax.lax.map(lambda xs: jax.vmap(point)(*xs), split)
        return jax.tree_util.tree_map(lambda o: o.reshape((n,) + o.shape[2:]), out)
    return run


def engines(leaves, chunk):
    """Per product, engine -> batch function of the product's inputs."""
    grad_leaf, hess_leaf, chart_leaf = leaves

    def value_grad_hess(f):
        def wg(z):
            w, g = jax.value_and_grad(f)(z)
            return g, (w, g)

        def point(z):
            h, (w, g) = jax.jacfwd(wg, has_aux=True)(z)
            return w, g, h
        return point

    def value_grad_hess_fwd(f):
        def point(z):
            w, g = jax.value_and_grad(f)(z)
            return w, g, jax.jacfwd(jax.jacfwd(f))(z)
        return point

    def batch(point):
        def run(*args):
            out = over_points(point, chunk)(*args)
            return (jnp.sum(out[0]),) + tuple(out[1:])
        return run

    def total(point):
        return lambda *args: jnp.sum(over_points(point, chunk)(*args))

    def sym_grad(r, z):
        prof = profiles_jet(z[0]**2 + z[1]**2)
        out = grad_leaf(r, *(z[k] for k in range(8)), *prof)
        return out[0], jnp.stack(out[1:])

    def sym_hess(r, z):
        prof = profiles_jet(z[0]**2 + z[1]**2)
        out = hess_leaf(r, *(z[k] for k in range(8)), *prof)
        return out[0], jnp.stack(out[1:9]), jnp.stack(out[9:])

    def sym_chart(z):
        prof = profiles_jet(z[0]**2 + z[1]**2)
        out = chart_leaf(*(z[k] for k in range(16)), *prof)
        return out[0], jnp.stack(out[1:17]), jnp.stack(out[17:])

    def ad_hess(r, z):
        return value_grad_hess(lambda zz: density_3d(r, zz))(z)

    def ad_hess_fwd(r, z):
        return value_grad_hess_fwd(lambda zz: density_3d(r, zz))(z)

    return {
        "energy_3d_grad": {
            "primal": total(density_3d),
            "jax-ad": batch(jax.value_and_grad(density_3d, argnums=1)),
            "fortsym-jax": batch(sym_grad),
        },
        "energy_3d_hess": {
            "primal": total(density_3d),
            "jax-ad": batch(ad_hess),
            "jax-ad-fwd": batch(ad_hess_fwd),
            "fortsym-jax": batch(sym_hess),
        },
        "chart_hess": {
            "primal": total(density_chart),
            "jax-ad": batch(value_grad_hess(density_chart)),
            "jax-ad-fwd": batch(value_grad_hess_fwd(density_chart)),
            "fortsym-jax": batch(sym_chart),
        },
    }


def rel(a, b):
    """Normwise relative difference max|a - b|/max|b|, as the Fortran harness."""
    a = np.asarray(a, dtype=np.float64).ravel()
    b = np.asarray(b, dtype=np.float64).ravel()
    return float(np.max(np.abs(a - b))/max(np.max(np.abs(b)), np.finfo(float).tiny))


def upper(h):
    """Rows of the upper triangle of (n, m, m), the leaves' output order."""
    m = h.shape[-1]
    rows, cols = np.triu_indices(m)
    return np.asarray(h)[:, rows, cols]


def check(ref, kernel, engine, out, chunk):
    """Rows (kernel, comparison, chunk, error) of one engine at the reference size."""
    value_tol, tol = TOL
    rows = []

    def add(what, err, limit):
        rows.append((kernel, what, chunk, err))
        print(f"{kernel} {what} chunk {chunk} {err:.3e}")
        if not err <= limit:
            raise SystemExit(f"MISMATCH {kernel} {what} chunk {chunk}")

    key = {"energy_3d_grad": "grad", "energy_3d_hess": "hess", "chart_hess": "chart"}[kernel]
    expected = ref[key]
    y = out if engine == "primal" else out[0]
    add(f"value {engine} vs fortsym", abs(float(y) - expected[0])/abs(expected[0]), value_tol)
    if engine == "primal":
        return rows
    if kernel == "energy_3d_grad":
        add(f"{engine} vs fortsym", rel(out[1], expected[1]), tol)
        return rows
    add(f"gradient {engine} vs fortsym", rel(out[1], expected[1]), tol)
    h = upper(out[2]) if engine.startswith("jax-ad") else np.asarray(out[2])
    add(f"{engine} vs fortsym", rel(h, expected[2]), tol)
    return rows


def time_kernel(n, fns, args, trials):
    """Interleaved trials of about TARGET_SECONDS each; per engine the reps,
    median and best ns per point, the process CPU time over wall time, and
    the seconds of one call."""
    reps, times, cpu, call = {}, {e: [] for e in fns}, {e: [0.0, 0.0] for e in fns}, {}
    for e, f in fns.items():
        jax.block_until_ready(f(*args))
        t0 = time.perf_counter()
        jax.block_until_ready(f(*args))
        call[e] = time.perf_counter() - t0
        reps[e] = max(1, int(TARGET_SECONDS/max(call[e], 1e-7)))
        for _ in range(min(reps[e], 3)):
            jax.block_until_ready(f(*args))
    for _ in range(trials):
        for e, f in fns.items():
            c0, t0 = time.process_time(), time.perf_counter()
            out = None
            for _ in range(reps[e]):
                out = f(*args)
            jax.block_until_ready(out)
            t = time.perf_counter() - t0
            times[e].append(t)
            cpu[e][0] += time.process_time() - c0
            cpu[e][1] += t
    rows = {}
    for e in fns:
        s = sorted(times[e])
        rows[e] = (reps[e], 1e9*s[len(s)//2]/(reps[e]*n), 1e9*s[0]/(reps[e]*n),
                   cpu[e][0]/cpu[e][1], call[e])
    return rows


def out_of_memory(err):
    text = str(err)
    return "RESOURCE_EXHAUSTED" in text or "Out of memory" in text or "out of memory" in text


def git_commit(path="."):
    try:
        return subprocess.run(["git", "-C", path, "rev-parse", "HEAD"], check=True,
                              capture_output=True, text=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return ""


def read_text(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


def cpu_model():
    if sys.platform == "darwin":
        try:
            return subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], check=True,
                                  capture_output=True, text=True).stdout.strip()
        except (OSError, subprocess.CalledProcessError):
            pass
    for line in read_text("/proc/cpuinfo").splitlines():
        if line.startswith("model name"):
            return line.split(":", 1)[1].strip()
    return platform.processor()


def host_state():
    """Load, affinity and frequency scaling, recorded before and after the runs."""
    state = {"loadavg": list(os.getloadavg())}
    if hasattr(os, "sched_getaffinity"):
        state["affinity"] = sorted(os.sched_getaffinity(0))
    cpufreq = "/sys/devices/system/cpu/cpu0/cpufreq/"
    for name in ("scaling_governor", "scaling_cur_freq", "scaling_max_freq"):
        if read_text(cpufreq + name):
            state[name] = read_text(cpufreq + name)
    return state


def tiled(ref, n):
    """Inputs of a batch of n points that repeats the reference points."""
    idx = np.arange(n) % ref["n"]
    # Points along the leading axis, each point's unknowns contiguous; the
    # transposed layout of the Fortran harness is slower here for every
    # engine but the primal.
    r, z8, z16 = (jnp.asarray(ref[k][idx].astype(DTYPE)) for k in ("r", "z8", "z16"))
    return {"energy_3d_grad": (r, z8), "energy_3d_hess": (r, z8), "chart_hess": (z16,)}


def main():
    state_before = host_state()
    ref = read_reference(ARGS.reference)
    leaves = tuple(load_leaf(ARGS.leaves, name) for name in
                   ("flux_map_energy_3d_gradient", "flux_map_energy_3d",
                    "flux_map_energy_chart"))
    sizes = sorted({int(s) for s in ARGS.sizes})
    kernels = list(engines(leaves, 0))
    rows, checks, stopped = [], [], set()
    # The reference size is checked first, also when it is not timed.
    for n in sorted(set(sizes) | {N_REF}):
        inputs = tiled(ref, n)
        timed = n in sizes
        for chunk in sorted(set(ARGS.chunks)):
            if chunk and (chunk >= n or n % chunk):
                continue
            fns = engines(leaves, chunk)
            for kernel in kernels:
                compiled, seconds = {}, {}
                for engine, f in fns[kernel].items():
                    if (kernel, engine) in stopped:
                        continue
                    try:
                        t0 = time.perf_counter()
                        compiled[engine] = jax.jit(f).lower(*inputs[kernel]).compile()
                        seconds[engine] = time.perf_counter() - t0
                        if n == N_REF:
                            out = compiled[engine](*inputs[kernel])
                            checks += check(ref, kernel, engine, out, chunk)
                    except Exception as err:  # noqa: BLE001
                        if not out_of_memory(err):
                            raise
                        print(f"{kernel} {engine} n={n} chunk {chunk}: out of memory")
                        compiled.pop(engine, None)
                        stopped.add((kernel, engine))
                if not timed or not compiled:
                    continue
                try:
                    timing = time_kernel(n, compiled, inputs[kernel], ARGS.trials)
                except Exception as err:  # noqa: BLE001
                    if not out_of_memory(err):
                        raise
                    print(f"{kernel} n={n} chunk {chunk}: out of memory while timing")
                    stopped.update((kernel, e) for e in compiled)
                    continue
                for e, (reps, med, best, ratio, call) in timing.items():
                    rows.append({"kernel": kernel, "engine": e, "n": n, "chunk": chunk,
                                 "reps": reps, "median": med, "best": best,
                                 "compile": seconds[e], "cpu_per_wall": ratio})
                    print(f"{kernel} {e} n={n} chunk {chunk}: {best:10.3f} / {med:10.3f} "
                          f"ns/point, compile {seconds[e]:.2f} s, cpu/wall {ratio:.2f}")
                    if call > ARGS.max_call_seconds:
                        stopped.add((kernel, e))
    state_after = host_state()

    tag = ARGS.tag
    os.makedirs("results", exist_ok=True)
    with open(f"results/milca_cemv_jax_check{tag}.csv", "w") as f:
        f.write("kernel,comparison,chunk,max_rel_error\n")
        for kernel, what, chunk, err in checks:
            f.write(f"{kernel},{what},{chunk},{err:.3e}\n")
    header = ("kernel,engine,dtype,n_points,chunk,trials,reps,ns_per_point_median,"
              "ns_per_point_min,compile_seconds,cpu_per_wall")

    def line(row):
        return (f"{row['kernel']},{row['engine']},{ARGS.dtype},{row['n']},{row['chunk']},"
                f"{ARGS.trials},{row['reps']},{row['median']:.5e},{row['best']:.5e},"
                f"{row['compile']:.3f},{row['cpu_per_wall']:.2f}")

    with open(f"results/milca_cemv_jax_sweep{tag}.csv", "w") as f:
        f.write(header + "\n")
        for row in rows:
            f.write(line(row) + "\n")
    best = {}
    for row in rows:
        key = (row["kernel"], row["engine"], row["n"])
        if key not in best or row["best"] < best[key]["best"]:
            best[key] = row
    with open(f"results/milca_cemv_jax{tag}.csv", "w") as f:
        f.write(header + ",vs_primal\n")
        for (kernel, engine, n), row in best.items():
            primal = best.get((kernel, "primal", n))
            ratio = row["best"]/primal["best"] if primal else float("nan")
            f.write(line(row) + f",{ratio:.2f}\n")
            print(f"{kernel} {engine} n={n}: best chunk {row['chunk']}, {row['best']:.3f} "
                  f"ns/point, {ratio:.1f} x primal")
    device = jax.devices()[0]
    meta = {
        "schema_version": "milca-cemv-jax-v2",
        "created_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "bench_commit": git_commit(),
        "python": sys.version.split()[0],
        "jax": jax.__version__,
        "jaxlib": jaxlib.__version__,
        "numpy": np.__version__,
        "backend": jax.default_backend(),
        "devices": [str(d) for d in jax.devices()],
        "device_kind": device.device_kind,
        "dtype": ARGS.dtype,
        "x64": bool(jax.config.jax_enable_x64),
        "threads": ARGS.threads,
        "xla_flags": os.environ.get("XLA_FLAGS", ""),
        "host": {"cpu_model": cpu_model(), "system": platform.platform(),
                 "logical_cpus": os.cpu_count(), "before": state_before,
                 "after": state_after},
        "protocol": {"reference_points": N_REF, "sizes": sizes, "chunks": ARGS.chunks,
                     "trials": ARGS.trials, "target_seconds": TARGET_SECONDS,
                     "max_call_seconds": ARGS.max_call_seconds,
                     "warmup_calls": "2 plus up to 3", "clock": "time.perf_counter",
                     "sync": "jax.block_until_ready on the last call of a trial",
                     "compile": "jax.jit(f).lower(args).compile(), timed separately",
                     "best": "per engine and size, the chunk with the smallest minimum"},
        "stopped": sorted(f"{k} {e}" for k, e in stopped),
        "reference": ARGS.reference,
        "leaves": ARGS.leaves,
    }
    with open(f"results/milca_cemv_jax{tag}.json", "w") as f:
        json.dump(meta, f, indent=2, sort_keys=True)
        f.write("\n")
    print(f"wrote results/milca_cemv_jax{tag}.csv, _sweep{tag}.csv, _check{tag}.csv "
          "and .json")


if __name__ == "__main__":
    main()
