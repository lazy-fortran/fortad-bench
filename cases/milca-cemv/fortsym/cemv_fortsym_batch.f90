module cemv_fortsym_batch
    !! MILCA's FortSym CEMV batch kernels around the harness layout.
    !!
    !! The kernels take the points of a batch as group arrays and evaluate
    !! the leaf's statements in their own loop, so they need no inlining: this
    !! module is compiled at plain -O3. The profiles are the quadratics of
    !! cemv_fortsym, written once per point into prof.
    use, intrinsic :: iso_fortran_env, only: dp => real64
    use milca_flux_map_batch, only: flux_map_energy_3d_batch, &
        flux_map_energy_3d_gradient_batch, flux_map_energy_chart_batch
    implicit none
    private

    public :: cemv_energy_3d_grad_batch, cemv_energy_3d_hess_batch, &
        cemv_energy_chart_hess_batch

contains

    subroutine profiles(n, x, y, prof)
        integer, intent(in) :: n
        real(dp), intent(in) :: x(n), y(n)
        real(dp), intent(out) :: prof(n, 9)
        integer :: i
        real(dp) :: s

        do i = 1, n
            s = x(i)**2 + y(i)**2
            prof(i, 1) = -1.0_dp - 0.2_dp*s + 0.05_dp*s*s
            prof(i, 2) = -0.2_dp + 0.1_dp*s
            prof(i, 3) = 0.1_dp
            prof(i, 4) = -0.4_dp - 0.3_dp*s + 0.1_dp*s*s
            prof(i, 5) = -0.3_dp + 0.2_dp*s
            prof(i, 6) = 0.2_dp
            prof(i, 7) = 0.08_dp*(1.0_dp - s)*(1.0_dp - s)
            prof(i, 8) = -0.16_dp*(1.0_dp - s)
            prof(i, 9) = 0.16_dp
        end do
    end subroutine profiles

    subroutine cemv_energy_3d_grad_batch(n, r, z, y, y_b, z_b)
        integer, intent(in) :: n
        real(dp), intent(in) :: r(n), z(n, 8), y_b
        real(dp), intent(out) :: y, z_b(n, 8)
        real(dp), allocatable :: jet(:, :), prof(:, :), val(:)

        allocate (jet(n, 9), prof(n, 9), val(n))
        jet(:, 1) = r
        jet(:, 2:9) = z
        call profiles(n, z(:, 1), z(:, 2), prof)
        call flux_map_energy_3d_gradient_batch(n, jet, prof, val, z_b)
        y = sum(val)
        z_b = y_b*z_b
    end subroutine cemv_energy_3d_grad_batch

    subroutine cemv_energy_3d_hess_batch(n, r, z, y, g, h)
        integer, intent(in) :: n
        real(dp), intent(in) :: r(n), z(n, 8)
        real(dp), intent(out) :: y, g(n, 8), h(n, 36)
        real(dp), allocatable :: jet(:, :), prof(:, :), val(:)

        allocate (jet(n, 9), prof(n, 9), val(n))
        jet(:, 1) = r
        jet(:, 2:9) = z
        call profiles(n, z(:, 1), z(:, 2), prof)
        call flux_map_energy_3d_batch(n, jet, prof, val, g, h)
        y = sum(val)
    end subroutine cemv_energy_3d_hess_batch

    subroutine cemv_energy_chart_hess_batch(n, z, y, g, h)
        integer, intent(in) :: n
        real(dp), intent(in) :: z(n, 16)
        real(dp), intent(out) :: y, g(n, 16), h(n, 136)
        real(dp), allocatable :: prof(:, :), val(:)

        allocate (prof(n, 9), val(n))
        call profiles(n, z(:, 1), z(:, 2), prof)
        call flux_map_energy_chart_batch(n, z, prof, val, g, h)
        y = sum(val)
    end subroutine cemv_energy_chart_hess_batch

end module cemv_fortsym_batch
