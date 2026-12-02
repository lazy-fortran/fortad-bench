! Copyright (c) 2026 MILCA contributors
! SPDX-License-Identifier: MIT
! Adapted from MILCA; see PROVENANCE.md and LICENSES/MILCA-MIT.txt.
subroutine cemv_energy_chart(n, z, y)
    !! CEMV energy density on an unknown chart, summed over a batch of points.
    !!
    !! The free-boundary form of cemv_energy_3d: the section is a chart
    !! q(rho, theta, phi) = (R, Z) that is itself unknown. The 16 unknowns per
    !! point are z(i, :) = (x, y, x_s, x_t, x_f, y_s, y_t, y_f,
    !! q_r, q_rs, q_rt, q_rf, q_z, q_zs, q_zt, q_zf): u = (x, y), its
    !! (rho, theta, phi) derivatives, and (R, Z) with theirs. MILCA's generator
    !! (gen/gen_flux_map.f90) defines the density, which FortSym emits only
    !! with its derivatives, as
    !!   d = R_rho Z_theta - R_theta Z_rho,
    !!   u_R = (Z_theta u_s - Z_rho u_t)/d,  u_Z = (R_rho u_t - R_theta u_s)/d,
    !!   u_phi|(R,Z) = u_f + [(Z_phi R_theta - R_phi Z_theta) u_s
    !!                 + (R_phi Z_rho - Z_phi R_rho) u_t]/d,
    !!   w = d * w3(R, x, y, x_R, x_phi/R, x_Z, y_R, y_phi/R, y_Z),
    !! with w3 the density of cemv_energy_3d. This routine spells that
    !! definition out; the harness checks its value against FortSym's.
    use, intrinsic :: iso_fortran_env, only: dp => real64
    implicit none
    integer, intent(in) :: n
    real(dp), intent(in) :: z(n, 16)
    real(dp), intent(out) :: y
    integer :: i
    real(dp) :: x, yy, x_s, x_t, x_f, y_s, y_t, y_f, q_r, q_rs, q_rt, q_rf, q_zs, &
        q_zt, q_zf, d, x_r, x_p, x_z, y_r, y_p, y_z, s, tau, gp, pres, w

    y = 0.0_dp
    do i = 1, n
        x = z(i, 1)
        yy = z(i, 2)
        x_s = z(i, 3)
        x_t = z(i, 4)
        x_f = z(i, 5)
        y_s = z(i, 6)
        y_t = z(i, 7)
        y_f = z(i, 8)
        q_r = z(i, 9)
        q_rs = z(i, 10)
        q_rt = z(i, 11)
        q_rf = z(i, 12)
        q_zs = z(i, 14)
        q_zt = z(i, 15)
        q_zf = z(i, 16)
        d = q_rs*q_zt - q_rt*q_zs
        x_r = (q_zt*x_s - q_zs*x_t)/d
        x_z = (q_rs*x_t - q_rt*x_s)/d
        x_p = (x_f + ((q_zf*q_rt - q_rf*q_zt)*x_s + (q_rf*q_zs - q_zf*q_rs)*x_t)/d)/q_r
        y_r = (q_zt*y_s - q_zs*y_t)/d
        y_z = (q_rs*y_t - q_rt*y_s)/d
        y_p = (y_f + ((q_zf*q_rt - q_rf*q_zt)*y_s + (q_rf*q_zs - q_zf*q_rs)*y_t)/d)/q_r
        s = x*x + yy*yy
        tau = -1.0_dp - 0.2_dp*s + 0.05_dp*s*s
        gp = -0.4_dp - 0.3_dp*s + 0.1_dp*s*s
        pres = 0.08_dp*(1.0_dp - s)*(1.0_dp - s)
        w = q_r*(-pres + ((tau*(-x_r*y_z + x_z*y_r))**2 + (-gp*(x*x_r + yy*y_r)*2/q_r &
            + tau*(-x_p*y_r + x_r*y_p))**2 + (gp*(x*x_z + yy*y_z)*2/q_r &
            + tau*(x_p*y_z - x_z*y_p))**2)/real(2, kind=kind(0.0_dp)))
        y = y + d*w
    end do
end subroutine cemv_energy_chart
