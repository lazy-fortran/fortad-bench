#!/bin/bash
#SBATCH -J jax-cuda13-install
#SBATCH -N 1 -n 1 -c 4
#SBATCH -t 00:30:00
#SBATCH -o %x-%j.out
# Python with scripts/requirements-jax-cuda.txt for scripts/run_milca_cemv_gpu.sh
# (JAX_PYTHON=$JAX_VENV/bin/python). Submit from the repository root.
# uv brings its own Python because JAX 0.12 needs 3.12 or later and cluster
# system Pythons are often older.
set -euo pipefail
root=${SLURM_SUBMIT_DIR:-$PWD}
venv=${JAX_VENV:-$HOME/opt/venv-jax-cuda13}
uv=${UV:-uv}
rm -rf "$venv"
"$uv" venv --python 3.13 "$venv"
"$uv" pip install --python "$venv/bin/python" -r "$root/scripts/requirements-jax-cuda.txt"
"$uv" pip freeze --python "$venv/bin/python"
