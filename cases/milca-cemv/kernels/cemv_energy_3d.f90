! Copyright (c) 2026 MILCA contributors
! SPDX-License-Identifier: MIT
! Adapted from MILCA; see PROVENANCE.md and LICENSES/MILCA-MIT.txt.
subroutine cemv_energy_3d(n, r, z, y)
    !! CEMV magnetic energy density, summed over a batch of quadrature points.
    !!
    !! At each point the unknowns are the inverse-map value u = (x, y) and its
    !! gradient, z(i, :) = (x, y, x_r, x_p, x_z, y_r, y_p, y_z), with r = R
    !! passive. Structure-of-arrays layout, the same for every engine.
    !! The density is the right-hand side of MILCA's FortSym-generated
    !! flux_map_energy_3d_value, copied verbatim:
    !!   w = R [|B|^2/2 - p(s)],  s = x^2 + y^2,
    !! with the profiles tau(s), psi'(s) = gp(s) and p(s) the fixed quadratics
    !! below, so that the derivative carries the chain rule through s.
    use, intrinsic :: iso_fortran_env, only: dp => real64
    implicit none
    integer, intent(in) :: n
    real(dp), intent(in) :: r(n), z(n, 8)
    real(dp), intent(out) :: y
    integer :: i
    real(dp) :: x, yy, x_r, x_p, x_z, y_r, y_p, y_z, s, tau, gp, pres, w

    y = 0.0_dp
    do i = 1, n
        x = z(i, 1)
        yy = z(i, 2)
        x_r = z(i, 3)
        x_p = z(i, 4)
        x_z = z(i, 5)
        y_r = z(i, 6)
        y_p = z(i, 7)
        y_z = z(i, 8)
        s = x*x + yy*yy
        tau = -1.0_dp - 0.2_dp*s + 0.05_dp*s*s
        gp = -0.4_dp - 0.3_dp*s + 0.1_dp*s*s
        pres = 0.08_dp*(1.0_dp - s)*(1.0_dp - s)
        w = r(i)*(-pres + ((tau*(-x_r*y_z + x_z*y_r))**2 + (-gp*(x*x_r + yy*y_r)*2/r(i) &
            + tau*(-x_p*y_r + x_r*y_p))**2 + (gp*(x*x_z + yy*y_z)*2/r(i) &
            + tau*(x_p*y_z - x_z*y_p))**2)/real(2, kind=kind(0.0_dp)))
        y = y + w
    end do
end subroutine cemv_energy_3d
