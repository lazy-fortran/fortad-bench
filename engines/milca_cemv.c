/* Enzyme entry points for the MILCA CEMV kernels.
 *
 * Enzyme differentiates the flang IR of the same primal sources that fortad
 * reads, linked with this file. The kernels are not bind(C), so they are
 * called by their external names (trailing underscore) with every argument
 * by reference.
 */
extern int enzyme_dup;
extern int enzyme_const;
extern void __enzyme_autodiff(void *, ...);
extern void __enzyme_fwddiff(void *, ...);

void cemv_energy_3d_(const int *n, const double *r, const double *z, double *y);
void cemv_energy_chart_(const int *n, const double *z, double *y);

/* Value and gradient; zb accumulates, so the caller zeroes it. */
void cemv_energy_3d_vjp_enzyme(int n, const double *r, const double *z,
                               double *zb, double *y, double *yb) {
    __enzyme_autodiff((void *)cemv_energy_3d_, enzyme_const, &n,
                      enzyme_const, r, enzyme_dup, z, zb, enzyme_dup, y, yb);
}

void cemv_energy_chart_vjp_enzyme(int n, const double *z, double *zb,
                                  double *y, double *yb) {
    __enzyme_autodiff((void *)cemv_energy_chart_, enzyme_const, &n,
                      enzyme_dup, z, zb, enzyme_dup, y, yb);
}

/* The gradient as a function of z alone, the operand of forward-over-reverse. */
void cemv_energy_3d_grad_enzyme(int n, const double *r, const double *z,
                                double *zb) {
    double y = 0.0, yb = 1.0;
    for (long k = 0; k < 8L * n; ++k) zb[k] = 0.0;
    __enzyme_autodiff((void *)cemv_energy_3d_, enzyme_const, &n,
                      enzyme_const, r, enzyme_dup, z, zb, enzyme_dup, &y, &yb);
}

void cemv_energy_chart_grad_enzyme(int n, const double *z, double *zb) {
    double y = 0.0, yb = 1.0;
    for (long k = 0; k < 16L * n; ++k) zb[k] = 0.0;
    __enzyme_autodiff((void *)cemv_energy_chart_, enzyme_const, &n,
                      enzyme_dup, z, zb, enzyme_dup, &y, &yb);
}

/* Hessian-vector product: zb = gradient, dzb = H dz. */
void cemv_energy_3d_hvp_enzyme(int n, const double *r, const double *z,
                               const double *dz, double *zb, double *dzb) {
    __enzyme_fwddiff((void *)cemv_energy_3d_grad_enzyme, enzyme_const, n,
                     enzyme_const, r, enzyme_dup, z, dz, enzyme_dup, zb, dzb);
}

void cemv_energy_chart_hvp_enzyme(int n, const double *z, const double *dz,
                                  double *zb, double *dzb) {
    __enzyme_fwddiff((void *)cemv_energy_chart_grad_enzyme, enzyme_const, n,
                     enzyme_dup, z, dz, enzyme_dup, zb, dzb);
}
