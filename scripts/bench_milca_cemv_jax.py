#!/usr/bin/env python3
"""JAX on MILCA's CEMV kernels: JAX's own AD and FortSym's leaves in JAX.

usage: bench_milca_cemv_jax.py [--threads 1] [--reference PATH] [--leaves DIR]

Times the three products of harness/bench_milca_cemv.f90 over the same 4096
points, read with FortSym's Fortran answers from the stream file the Fortran
harness writes (run scripts/build_milca_cemv.sh and build/milca_cemv/bench
first). Engines, all jit-compiled and vmapped over the points in binary64:

  primal       the batch energy, as the Fortran primal kernels,
  jax-ad       jax.value_and_grad, and for the Hessians jax.jacfwd over
               jax.value_and_grad (forward over reverse, as jax.hessian),
  jax-ad-fwd   Hessians only: jax.jacfwd over jax.jacfwd (forward over
               forward), which XLA runs faster here,
  fortsym-jax  FortSym's leaves emitted by `fortgen-codegen jax`.

Compilation is timed separately and excluded from the trials, as are three
warm-up calls. Writes results/milca_cemv_jax.csv, results/milca_cemv_jax_check.csv
and results/milca_cemv_jax.json.
"""
import argparse
import importlib.util
import json
import os
import platform
import subprocess
import sys
import time

N_TRIALS = 31
TARGET_SECONDS = 0.03


def parse():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--threads", type=int, default=1,
                   help="XLA CPU threads; 1 matches the serial Fortran harness")
    p.add_argument("--reference", default="build/milca_cemv/fortsym_reference.bin")
    p.add_argument("--leaves", default="cases/milca-cemv/jax")
    p.add_argument("--tag", default="", help="suffix of the result file names")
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


def engines(leaves):
    """Per product, engine -> batch function of the product's inputs."""
    grad_leaf = load_leaf(leaves, "flux_map_energy_3d_gradient")
    hess_leaf = load_leaf(leaves, "flux_map_energy_3d")
    chart_leaf = load_leaf(leaves, "flux_map_energy_chart")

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

    def batch(point, *args):
        out = jax.vmap(point)(*args)
        return (jnp.sum(out[0]),) + tuple(out[1:])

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

    vg3 = jax.value_and_grad(density_3d, argnums=1)

    def ad_hess(r, z):
        return value_grad_hess(lambda zz: density_3d(r, zz))(z)

    def ad_hess_fwd(r, z):
        return value_grad_hess_fwd(lambda zz: density_3d(r, zz))(z)

    return {
        "energy_3d_grad": {
            "primal": lambda r, z: jnp.sum(jax.vmap(density_3d)(r, z)),
            "jax-ad": lambda r, z: batch(vg3, r, z),
            "fortsym-jax": lambda r, z: batch(sym_grad, r, z),
        },
        "energy_3d_hess": {
            "primal": lambda r, z: jnp.sum(jax.vmap(density_3d)(r, z)),
            "jax-ad": lambda r, z: batch(ad_hess, r, z),
            "jax-ad-fwd": lambda r, z: batch(ad_hess_fwd, r, z),
            "fortsym-jax": lambda r, z: batch(sym_hess, r, z),
        },
        "chart_hess": {
            "primal": lambda z: jnp.sum(jax.vmap(density_chart)(z)),
            "jax-ad": lambda z: batch(value_grad_hess(density_chart), z),
            "jax-ad-fwd": lambda z: batch(value_grad_hess_fwd(density_chart), z),
            "fortsym-jax": lambda z: batch(sym_chart, z),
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


def check(ref, compiled, inputs):
    rows = []

    def add(kernel, what, err, tol):
        rows.append((kernel, what, err))
        print(f"{kernel} {what} {err:.3e}")
        if not err <= tol:
            raise SystemExit(f"MISMATCH {kernel} {what}")

    y_ref, g_ref = ref["grad"]
    for engine in ("jax-ad", "fortsym-jax"):
        y, g = compiled["energy_3d_grad"][engine](*inputs["energy_3d_grad"])
        add("energy_3d_grad", f"value {engine} vs fortsym", abs(float(y) - y_ref)/abs(y_ref), 1e-13)
        add("energy_3d_grad", f"{engine} vs fortsym", rel(g, g_ref), 1e-12)
    y_ref, g_ref, h_ref = ref["hess"]
    for engine in ("jax-ad", "jax-ad-fwd", "fortsym-jax"):
        y, g, h = compiled["energy_3d_hess"][engine](*inputs["energy_3d_hess"])
        add("energy_3d_hess", f"gradient {engine} vs fortsym", rel(g, g_ref), 1e-12)
        h = upper(h) if engine.startswith("jax-ad") else np.asarray(h)
        add("energy_3d_hess", f"{engine} vs fortsym", rel(h, h_ref), 1e-12)
    y_ref, g_ref, h_ref = ref["chart"]
    for engine in ("jax-ad", "jax-ad-fwd", "fortsym-jax"):
        y, g, h = compiled["chart_hess"][engine](*inputs["chart_hess"])
        add("chart_hess", f"value {engine} vs fortsym", abs(float(y) - y_ref)/abs(y_ref), 1e-12)
        add("chart_hess", f"gradient {engine} vs fortsym", rel(g, g_ref), 1e-12)
        h = upper(h) if engine.startswith("jax-ad") else np.asarray(h)
        add("chart_hess", f"{engine} vs fortsym", rel(h, h_ref), 1e-12)
    for kernel, args in inputs.items():
        y = compiled[kernel]["primal"](*args)
        ref_y = {"energy_3d_grad": ref["grad"][0], "energy_3d_hess": ref["hess"][0],
                 "chart_hess": ref["chart"][0]}[kernel]
        add(kernel, "value primal vs fortsym", abs(float(y) - ref_y)/abs(ref_y), 1e-12)
    return rows


def time_kernel(n, fns, args):
    """Interleaved trials of about TARGET_SECONDS each; per engine the times
    and the process CPU time over wall time of all trials."""
    reps, times, cpu = {}, {e: [] for e in fns}, {e: [0.0, 0.0] for e in fns}
    for e, f in fns.items():
        for _ in range(3):
            jax.block_until_ready(f(*args))
        t0 = time.perf_counter()
        for _ in range(3):
            jax.block_until_ready(f(*args))
        reps[e] = max(3, int(TARGET_SECONDS/max((time.perf_counter() - t0)/3, 1e-7)))
    for _ in range(N_TRIALS):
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
    rows = []
    for e in fns:
        s = sorted(times[e])
        rows.append((e, reps[e], 1e9*s[len(s)//2]/(reps[e]*n), 1e9*s[0]/(reps[e]*n),
                     cpu[e][0]/cpu[e][1]))
    return rows


def git_commit(path="."):
    try:
        return subprocess.run(["git", "-C", path, "rev-parse", "HEAD"], check=True,
                              capture_output=True, text=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return ""


def cpu_model():
    try:
        return subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], check=True,
                              capture_output=True, text=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return platform.processor()


def main():
    ref = read_reference(ARGS.reference)
    n = ref["n"]
    # Points along the leading axis, each point's unknowns contiguous; the
    # transposed layout of the Fortran harness is slower here for every
    # engine but the primal.
    r, z8, z16 = (jnp.asarray(ref[k]) for k in ("r", "z8", "z16"))
    inputs = {"energy_3d_grad": (r, z8), "energy_3d_hess": (r, z8), "chart_hess": (z16,)}
    compiled, compile_seconds = {}, {}
    for kernel, fns in engines(ARGS.leaves).items():
        compiled[kernel] = {}
        for engine, f in fns.items():
            t0 = time.perf_counter()
            compiled[kernel][engine] = jax.jit(f).lower(*inputs[kernel]).compile()
            compile_seconds[(kernel, engine)] = time.perf_counter() - t0
    checks = check(ref, compiled, inputs)

    tag = ARGS.tag
    os.makedirs("results", exist_ok=True)
    with open(f"results/milca_cemv_jax_check{tag}.csv", "w") as f:
        f.write("kernel,comparison,max_rel_error\n")
        for kernel, what, err in checks:
            f.write(f"{kernel},{what},{err:.3e}\n")
    with open(f"results/milca_cemv_jax{tag}.csv", "w") as f:
        f.write("kernel,engine,n_points,trials,reps,ns_per_point_median,ns_per_point_min,"
                "compile_seconds,cpu_per_wall\n")
        for kernel, fns in compiled.items():
            for e, reps, med, best, ratio in time_kernel(n, fns, inputs[kernel]):
                f.write(f"{kernel},{e},{n},{N_TRIALS},{reps},{med:.5e},{best:.5e},"
                        f"{compile_seconds[(kernel, e)]:.3f},{ratio:.2f}\n")
                print(f"{kernel} {e} {best:10.2f} / {med:10.2f} ns/point, "
                      f"compile {compile_seconds[(kernel, e)]:.2f} s, cpu/wall {ratio:.2f}")
    meta = {
        "schema_version": "milca-cemv-jax-v1",
        "created_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "bench_commit": git_commit(),
        "python": sys.version.split()[0],
        "jax": jax.__version__,
        "jaxlib": jaxlib.__version__,
        "numpy": np.__version__,
        "backend": jax.default_backend(),
        "devices": [str(d) for d in jax.devices()],
        "x64": bool(jax.config.jax_enable_x64),
        "threads": ARGS.threads,
        "xla_flags": os.environ.get("XLA_FLAGS", ""),
        "host": {"cpu_model": cpu_model(), "system": platform.platform(),
                 "logical_cpus": os.cpu_count()},
        "protocol": {"n_points": n, "trials": N_TRIALS, "target_seconds": TARGET_SECONDS,
                     "warmup_calls": 6, "clock": "time.perf_counter",
                     "sync": "jax.block_until_ready on the last call of a trial",
                     "compile": "jax.jit(f).lower(args).compile(), timed separately"},
        "reference": ARGS.reference,
        "leaves": ARGS.leaves,
    }
    with open(f"results/milca_cemv_jax{tag}.json", "w") as f:
        json.dump(meta, f, indent=2, sort_keys=True)
        f.write("\n")
    print(f"wrote results/milca_cemv_jax{tag}.csv, _check{tag}.csv and .json")


if __name__ == "__main__":
    main()
