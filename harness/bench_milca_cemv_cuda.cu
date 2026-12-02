// MILCA's CEMV kernels on an NVIDIA GPU: a hand-written CUDA primal and
// FortSym's leaves emitted by `fortgen-codegen cuda`, one thread per point.
//
// usage: bench_milca_cemv_cuda REFERENCE OUT_PREFIX [SIZES...]
//
// REFERENCE is the stream file of harness/bench_milca_cemv.f90 (4096 points
// and FortSym's Fortran answers). A batch of n points repeats those points
// cyclically, so every point has a reference answer. Inputs and outputs are
// stored unknown-major (z[k*n + i]), the layout of the Fortran harness, so
// that consecutive threads touch consecutive addresses. Per point, each
// kernel writes the energy density and, for the derivative products, the
// gradient and the upper triangle of the Hessian; the batch sum is left out
// of the timing. Writes OUT_PREFIX.csv and OUT_PREFIX_check.csv.
//
// The emitted leaves are __device__ functions of scalars; the __global__
// kernels below are the only code that knows the batch layout. When FortGen
// emits whole batch kernels, they replace grad_kernel, hess_kernel and
// chart_kernel with the same arguments.
#include <cuda_runtime.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

#include "flux_map_energy_3d.cu"
#include "flux_map_energy_3d_gradient.cu"
#include "flux_map_energy_chart.cu"
#ifdef MILCA_CEMV_FLOAT
#include "flux_map_energy_3d_f32.cu"
#include "flux_map_energy_3d_gradient_f32.cu"
#include "flux_map_energy_chart_f32.cu"
#endif

#define CHECK(call)                                                          \
    do {                                                                     \
        cudaError_t e_ = (call);                                             \
        if (e_ != cudaSuccess) {                                             \
            std::fprintf(stderr, "%s:%d %s\n", __FILE__, __LINE__,           \
                         cudaGetErrorString(e_));                            \
            std::exit(2);                                                    \
        }                                                                    \
    } while (0)

static const int N_REF = 4096;
static const int N_TRIALS = 11;
static const double TARGET_SECONDS = 0.03;
static const int BLOCK = 128;

// Profiles and their first two s derivatives, as cases/milca-cemv/fortsym.
template <typename T>
__device__ __forceinline__ void profiles(T s, T* p) {
    p[0] = T(-1.0) - T(0.2)*s + T(0.05)*s*s;
    p[1] = T(-0.2) + T(0.1)*s;
    p[2] = T(0.1);
    p[3] = T(-0.4) - T(0.3)*s + T(0.1)*s*s;
    p[4] = T(-0.3) + T(0.2)*s;
    p[5] = T(0.2);
    p[6] = T(0.08)*(T(1.0) - s)*(T(1.0) - s);
    p[7] = T(-0.16)*(T(1.0) - s);
    p[8] = T(0.16);
}

// Energy density of cases/milca-cemv/kernels/cemv_energy_3d.f90.
template <typename T>
__device__ __forceinline__ T density_3d(T r, T x, T yy, T x_r, T x_p, T x_z, T y_r,
                                        T y_p, T y_z) {
    const T s = x*x + yy*yy;
    const T tau = T(-1.0) - T(0.2)*s + T(0.05)*s*s;
    const T gp = T(-0.4) - T(0.3)*s + T(0.1)*s*s;
    const T pres = T(0.08)*(T(1.0) - s)*(T(1.0) - s);
    const T a = tau*(-x_r*y_z + x_z*y_r);
    const T b = -gp*(x*x_r + yy*y_r)*T(2)/r + tau*(-x_p*y_r + x_r*y_p);
    const T c = gp*(x*x_z + yy*y_z)*T(2)/r + tau*(x_p*y_z - x_z*y_p);
    return r*(-pres + (a*a + b*b + c*c)/T(2));
}

#define Z(k) z[(size_t)(k)*n + i]
#define O(b, k) (b + (size_t)(k)*n + i)
#define O4(b, k) O(b, k), O(b, (k) + 1), O(b, (k) + 2), O(b, (k) + 3)
#define O8(b, k) O4(b, k), O4(b, (k) + 4)
#define O16(b, k) O8(b, k), O8(b, (k) + 8)

template <typename T>
__global__ void primal_3d_kernel(size_t n, const T* __restrict__ r,
                                 const T* __restrict__ z, T* __restrict__ w) {
    const size_t i = size_t(blockIdx.x)*blockDim.x + threadIdx.x;
    if (i >= n) return;
    w[i] = density_3d(r[i], Z(0), Z(1), Z(2), Z(3), Z(4), Z(5), Z(6), Z(7));
}

template <typename T>
__global__ void primal_chart_kernel(size_t n, const T* __restrict__ z,
                                    T* __restrict__ w) {
    const size_t i = size_t(blockIdx.x)*blockDim.x + threadIdx.x;
    if (i >= n) return;
    const T x_s = Z(2), x_t = Z(3), x_f = Z(4), y_s = Z(5), y_t = Z(6), y_f = Z(7);
    const T q_r = Z(8), q_rs = Z(9), q_rt = Z(10), q_rf = Z(11);
    const T q_zs = Z(13), q_zt = Z(14), q_zf = Z(15);
    const T d = q_rs*q_zt - q_rt*q_zs;
    const T x_r = (q_zt*x_s - q_zs*x_t)/d;
    const T x_z = (q_rs*x_t - q_rt*x_s)/d;
    const T x_p = (x_f + ((q_zf*q_rt - q_rf*q_zt)*x_s + (q_rf*q_zs - q_zf*q_rs)*x_t)/d)/q_r;
    const T y_r = (q_zt*y_s - q_zs*y_t)/d;
    const T y_z = (q_rs*y_t - q_rt*y_s)/d;
    const T y_p = (y_f + ((q_zf*q_rt - q_rf*q_zt)*y_s + (q_rf*q_zs - q_zf*q_rs)*y_t)/d)/q_r;
    w[i] = d*density_3d(q_r, Z(0), Z(1), x_r, x_p, x_z, y_r, y_p, y_z);
}

template <typename T>
__global__ void grad_kernel(size_t n, const T* __restrict__ r, const T* __restrict__ z,
                            T* __restrict__ w, T* __restrict__ g) {
    const size_t i = size_t(blockIdx.x)*blockDim.x + threadIdx.x;
    if (i >= n) return;
    T p[9];
    profiles(Z(0)*Z(0) + Z(1)*Z(1), p);
    if constexpr (sizeof(T) == 8) {
        flux_map_energy_3d_gradient(r[i], Z(0), Z(1), Z(2), Z(3), Z(4), Z(5), Z(6), Z(7),
            p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7], p[8], &w[i], O8(g, 0));
    } else {
#ifdef MILCA_CEMV_FLOAT
        flux_map_energy_3d_gradient_f32(r[i], Z(0), Z(1), Z(2), Z(3), Z(4), Z(5), Z(6),
            Z(7), p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7], p[8], &w[i], O8(g, 0));
#endif
    }
}

template <typename T>
__global__ void hess_kernel(size_t n, const T* __restrict__ r, const T* __restrict__ z,
                            T* __restrict__ w, T* __restrict__ g, T* __restrict__ h) {
    const size_t i = size_t(blockIdx.x)*blockDim.x + threadIdx.x;
    if (i >= n) return;
    T p[9];
    profiles(Z(0)*Z(0) + Z(1)*Z(1), p);
    if constexpr (sizeof(T) == 8) {
        flux_map_energy_3d(r[i], Z(0), Z(1), Z(2), Z(3), Z(4), Z(5), Z(6), Z(7),
            p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7], p[8], &w[i], O8(g, 0),
            O16(h, 0), O16(h, 16), O4(h, 32));
    } else {
#ifdef MILCA_CEMV_FLOAT
        flux_map_energy_3d_f32(r[i], Z(0), Z(1), Z(2), Z(3), Z(4), Z(5), Z(6), Z(7),
            p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7], p[8], &w[i], O8(g, 0),
            O16(h, 0), O16(h, 16), O4(h, 32));
#endif
    }
}

template <typename T>
__global__ void chart_kernel(size_t n, const T* __restrict__ z, T* __restrict__ w,
                             T* __restrict__ g, T* __restrict__ h) {
    const size_t i = size_t(blockIdx.x)*blockDim.x + threadIdx.x;
    if (i >= n) return;
    T p[9];
    profiles(Z(0)*Z(0) + Z(1)*Z(1), p);
    if constexpr (sizeof(T) == 8) {
        flux_map_energy_chart(Z(0), Z(1), Z(2), Z(3), Z(4), Z(5), Z(6), Z(7), Z(8), Z(9),
            Z(10), Z(11), Z(12), Z(13), Z(14), Z(15), p[0], p[1], p[2], p[3], p[4], p[5],
            p[6], p[7], p[8], &w[i], O16(g, 0), O16(h, 0), O16(h, 16), O16(h, 32),
            O16(h, 48), O16(h, 64), O16(h, 80), O16(h, 96), O16(h, 112), O8(h, 128));
    } else {
#ifdef MILCA_CEMV_FLOAT
        flux_map_energy_chart_f32(Z(0), Z(1), Z(2), Z(3), Z(4), Z(5), Z(6), Z(7), Z(8),
            Z(9), Z(10), Z(11), Z(12), Z(13), Z(14), Z(15), p[0], p[1], p[2], p[3], p[4],
            p[5], p[6], p[7], p[8], &w[i], O16(g, 0), O16(h, 0), O16(h, 16), O16(h, 32),
            O16(h, 48), O16(h, 64), O16(h, 80), O16(h, 96), O16(h, 112), O8(h, 128));
#endif
    }
}

struct Reference {
    std::vector<double> r, z8, z16;
    double y_grad, y_hess, y_chart;
    std::vector<double> g_grad, g_hess, h_hess, g_chart, h_chart;
};

static void take(FILE* f, std::vector<double>& v, size_t count) {
    v.resize(count);
    if (std::fread(v.data(), sizeof(double), count, f) != count) {
        std::fprintf(stderr, "short reference file\n");
        std::exit(2);
    }
}

static Reference read_reference(const char* path) {
    FILE* f = std::fopen(path, "rb");
    if (!f) { std::perror(path); std::exit(2); }
    int n = 0;
    if (std::fread(&n, 4, 1, f) != 1 || n != N_REF) {
        std::fprintf(stderr, "reference has %d points, expected %d\n", n, N_REF);
        std::exit(2);
    }
    Reference ref;
    std::vector<double> y;
    take(f, ref.r, n); take(f, ref.z8, 8*size_t(n)); take(f, ref.z16, 16*size_t(n));
    take(f, y, 1); ref.y_grad = y[0]; take(f, ref.g_grad, 8*size_t(n));
    take(f, y, 1); ref.y_hess = y[0]; take(f, ref.g_hess, 8*size_t(n));
    take(f, ref.h_hess, 36*size_t(n));
    take(f, y, 1); ref.y_chart = y[0]; take(f, ref.g_chart, 16*size_t(n));
    take(f, ref.h_chart, 136*size_t(n));
    std::fclose(f);
    return ref;
}

// Unknown-major array of m unknowns over n points, repeating the reference.
template <typename T>
static std::vector<T> tile(const std::vector<double>& a, int m, size_t n) {
    std::vector<T> out(size_t(m)*n);
    for (int k = 0; k < m; ++k)
        for (size_t i = 0; i < n; ++i) out[size_t(k)*n + i] = T(a[size_t(k)*N_REF + i % N_REF]);
    return out;
}

template <typename T>
struct Device {
    T* p = nullptr;
    explicit Device(size_t count) { CHECK(cudaMalloc(&p, count*sizeof(T))); }
    Device(const std::vector<T>& h) : Device(h.size()) {
        CHECK(cudaMemcpy(p, h.data(), h.size()*sizeof(T), cudaMemcpyHostToDevice));
    }
    ~Device() { cudaFree(p); }
    std::vector<T> get(size_t count) const {
        std::vector<T> h(count);
        CHECK(cudaMemcpy(h.data(), p, count*sizeof(T), cudaMemcpyDeviceToHost));
        return h;
    }
};

// Normwise relative difference max|a - b|/max|b| over the first N_REF points
// of an unknown-major array of m unknowns over n points.
template <typename T>
static double rel(const std::vector<T>& a, size_t n, const std::vector<double>& b, int m) {
    double num = 0.0, den = 0.0;
    for (int k = 0; k < m; ++k)
        for (int i = 0; i < N_REF; ++i) {
            const double ref = b[size_t(k)*N_REF + i];
            num = std::max(num, std::fabs(double(a[size_t(k)*n + i]) - ref));
            den = std::max(den, std::fabs(ref));
        }
    return num/std::max(den, 1e-300);
}

template <typename T>
static double rel_sum(const std::vector<T>& w, double y_ref) {
    double y = 0.0;
    for (int i = 0; i < N_REF; ++i) y += double(w[i]);
    return std::fabs(y - y_ref)/std::fabs(y_ref);
}

struct Timing { int reps; double median, best; };

// Interleaving is not needed: one engine runs at a time on an idle device.
template <typename Launch>
static Timing time_launch(Launch launch, size_t n) {
    cudaEvent_t a, b;
    CHECK(cudaEventCreate(&a));
    CHECK(cudaEventCreate(&b));
    for (int k = 0; k < 3; ++k) launch();
    CHECK(cudaDeviceSynchronize());
    float ms = 0.0f;
    CHECK(cudaEventRecord(a));
    for (int k = 0; k < 3; ++k) launch();
    CHECK(cudaEventRecord(b));
    CHECK(cudaEventSynchronize(b));
    CHECK(cudaEventElapsedTime(&ms, a, b));
    const int reps = std::max(3, int(TARGET_SECONDS/std::max(1e-3*ms/3, 1e-7)));
    std::vector<double> t;
    for (int trial = 0; trial < N_TRIALS; ++trial) {
        CHECK(cudaEventRecord(a));
        for (int k = 0; k < reps; ++k) launch();
        CHECK(cudaEventRecord(b));
        CHECK(cudaEventSynchronize(b));
        CHECK(cudaEventElapsedTime(&ms, a, b));
        t.push_back(1e6*ms/(double(reps)*double(n)));
    }
    CHECK(cudaGetLastError());
    std::sort(t.begin(), t.end());
    cudaEventDestroy(a);
    cudaEventDestroy(b);
    return {reps, t[t.size()/2], t[0]};
}

template <typename K>
static cudaFuncAttributes attributes(K kernel) {
    cudaFuncAttributes attr;
    CHECK(cudaFuncGetAttributes(&attr, kernel));
    return attr;
}

struct Writer {
    FILE* csv;
    FILE* chk;
    const char* precision;
    double tol;
    template <typename K>
    void row(const char* kernel, const char* engine, size_t n, Timing t, K k) {
        const cudaFuncAttributes attr = attributes(k);
        std::fprintf(csv, "%s,%s,%s,%zu,%d,%d,%d,%.5e,%.5e,%d,%zu\n", kernel, engine,
                     precision, n, BLOCK, N_TRIALS, t.reps, t.median, t.best,
                     attr.numRegs, attr.localSizeBytes);
        std::fflush(csv);
        std::printf("%s %s %s n=%zu %.3f / %.3f ns/point, %d regs, %zu B local\n", kernel,
                    engine, precision, n, t.best, t.median, attr.numRegs,
                    attr.localSizeBytes);
    }
    void check(const char* kernel, const char* what, size_t n, double err) {
        std::fprintf(chk, "%s,%s,%s,%zu,%.3e\n", kernel, what, precision, n, err);
        std::fflush(chk);
        std::printf("%s %s %s n=%zu %.3e\n", kernel, what, precision, n, err);
        if (!(err <= tol)) {
            std::fprintf(stderr, "MISMATCH %s %s\n", kernel, what);
            std::exit(1);
        }
    }
};

static bool fits(size_t bytes) {
    size_t free_bytes = 0, total = 0;
    CHECK(cudaMemGetInfo(&free_bytes, &total));
    return bytes < free_bytes - free_bytes/8;
}

template <typename T>
static void run_size(const Reference& ref, size_t n, Writer& out) {
    const unsigned blocks = unsigned((n + BLOCK - 1)/BLOCK);
    const size_t s = sizeof(T);
    if (!fits(s*n*(1 + 8 + 1 + 8 + 36))) {
        std::printf("n=%zu does not fit\n", n);
        return;
    }
    {
        Device<T> r(tile<T>(ref.r, 1, n)), z(tile<T>(ref.z8, 8, n)), w(n), g(8*n);
        auto primal = [&] { primal_3d_kernel<T><<<blocks, BLOCK>>>(n, r.p, z.p, w.p); };
        primal();
        out.check("energy_3d", "value primal vs fortsym", n, rel_sum(w.get(N_REF), ref.y_grad));
        out.row("energy_3d_grad", "primal", n, time_launch(primal, n), primal_3d_kernel<T>);
        auto grad = [&] { grad_kernel<T><<<blocks, BLOCK>>>(n, r.p, z.p, w.p, g.p); };
        grad();
        out.check("energy_3d_grad", "value fortsym-cuda vs fortsym", n,
                  rel_sum(w.get(N_REF), ref.y_grad));
        out.check("energy_3d_grad", "fortsym-cuda vs fortsym", n,
                  rel(g.get(8*n), n, ref.g_grad, 8));
        out.row("energy_3d_grad", "fortsym-cuda", n, time_launch(grad, n), grad_kernel<T>);
        Device<T> h(36*n);
        auto hess = [&] { hess_kernel<T><<<blocks, BLOCK>>>(n, r.p, z.p, w.p, g.p, h.p); };
        hess();
        out.check("energy_3d_hess", "gradient fortsym-cuda vs fortsym", n,
                  rel(g.get(8*n), n, ref.g_hess, 8));
        out.check("energy_3d_hess", "fortsym-cuda vs fortsym", n,
                  rel(h.get(36*n), n, ref.h_hess, 36));
        out.row("energy_3d_hess", "fortsym-cuda", n, time_launch(hess, n), hess_kernel<T>);
    }
    if (!fits(s*n*(16 + 1 + 16 + 136))) {
        std::printf("chart n=%zu does not fit\n", n);
        return;
    }
    Device<T> z(tile<T>(ref.z16, 16, n)), w(n), g(16*n), h(136*n);
    auto primal = [&] { primal_chart_kernel<T><<<blocks, BLOCK>>>(n, z.p, w.p); };
    primal();
    out.check("chart", "value primal vs fortsym", n, rel_sum(w.get(N_REF), ref.y_chart));
    out.row("chart_hess", "primal", n, time_launch(primal, n), primal_chart_kernel<T>);
    auto chart = [&] { chart_kernel<T><<<blocks, BLOCK>>>(n, z.p, w.p, g.p, h.p); };
    chart();
    out.check("chart_hess", "value fortsym-cuda vs fortsym", n,
              rel_sum(w.get(N_REF), ref.y_chart));
    out.check("chart_hess", "gradient fortsym-cuda vs fortsym", n,
              rel(g.get(16*n), n, ref.g_chart, 16));
    out.check("chart_hess", "fortsym-cuda vs fortsym", n,
              rel(h.get(136*n), n, ref.h_chart, 136));
    out.row("chart_hess", "fortsym-cuda", n, time_launch(chart, n), chart_kernel<T>);
}

int main(int argc, char** argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s REFERENCE OUT_PREFIX [SIZES...]\n", argv[0]);
        return 2;
    }
    const Reference ref = read_reference(argv[1]);
    std::vector<size_t> sizes;
    for (int k = 3; k < argc; ++k) sizes.push_back(size_t(std::atof(argv[k])));
    if (sizes.empty()) sizes = {10000, 30000, 100000, 300000, 1000000, 3000000, 10000000};

    cudaDeviceProp prop;
    int device = 0, driver = 0, runtime = 0, clock_khz = 0;
    CHECK(cudaGetDevice(&device));
    CHECK(cudaGetDeviceProperties(&prop, device));
    CHECK(cudaDriverGetVersion(&driver));
    CHECK(cudaRuntimeGetVersion(&runtime));
    CHECK(cudaDeviceGetAttribute(&clock_khz, cudaDevAttrClockRate, device));
    std::printf("device %s, cc %d.%d, %d SM, %d MHz, %.1f GiB, driver %d, runtime %d\n",
                prop.name, prop.major, prop.minor, prop.multiProcessorCount, clock_khz/1000,
                prop.totalGlobalMem/1073741824.0, driver, runtime);

    const std::string prefix = argv[2];
    FILE* csv = std::fopen((prefix + ".csv").c_str(), "w");
    FILE* chk = std::fopen((prefix + "_check.csv").c_str(), "w");
    FILE* dev = std::fopen((prefix + "_device.txt").c_str(), "w");
    if (!csv || !chk || !dev) { std::perror(argv[2]); return 2; }
    std::fprintf(dev, "name=%s\ncompute_capability=%d.%d\nsm_count=%d\nclock_mhz=%d\n"
                 "global_mem_gib=%.1f\ncuda_driver=%d\ncuda_runtime=%d\n", prop.name,
                 prop.major, prop.minor, prop.multiProcessorCount, clock_khz/1000,
                 prop.totalGlobalMem/1073741824.0, driver, runtime);
    std::fclose(dev);
    std::fprintf(csv, "kernel,engine,precision,n_points,block,trials,reps,"
                      "ns_per_point_median,ns_per_point_min,registers,local_bytes\n");
    std::fprintf(chk, "kernel,comparison,precision,n_points,max_rel_error\n");
    Writer f64{csv, chk, "float64", 1e-13};
    for (size_t n : sizes) run_size<double>(ref, n, f64);
#ifdef MILCA_CEMV_FLOAT
    // Single precision only shows what the consumer cards' FP64 rate costs.
    Writer f32{csv, chk, "float32", 1e-4};
    for (size_t n : sizes) run_size<float>(ref, n, f32);
#endif
    std::fclose(csv);
    std::fclose(chk);
    std::printf("wrote %s.csv and %s_check.csv\n", prefix.c_str(), prefix.c_str());
    return 0;
}
