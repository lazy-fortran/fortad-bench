module cemv_fortsym
    !! Batch loops around MILCA's FortSym-generated CEMV leaves.
    !!
    !! The loops have the shape and data layout of the primal kernels in
    !! cases/milca-cemv/kernels, and the profiles are the same quadratics,
    !! here with the s derivatives the leaves take as arguments. The build
    !! compiles this module and the leaves as one source file, so that the
    !! compiler can inline the leaves, as it can for fortad and Enzyme.
    use, intrinsic :: iso_fortran_env, only: dp => real64
    use milca_flux_map_kernels, only: flux_map_energy_3d, flux_map_energy_3d_gradient, &
        flux_map_energy_chart
    implicit none
    private

    public :: cemv_energy_3d_grad_fortsym, cemv_energy_3d_hess_fortsym, &
        cemv_energy_chart_hess_fortsym

contains

    pure subroutine profiles(s, tau, gp, pr)
        real(dp), intent(in) :: s
        real(dp), intent(out) :: tau(3), gp(3), pr(3)

        ! Element by element: flang allocates array constructors on the heap.
        tau(1) = -1.0_dp - 0.2_dp*s + 0.05_dp*s*s
        tau(2) = -0.2_dp + 0.1_dp*s
        tau(3) = 0.1_dp
        gp(1) = -0.4_dp - 0.3_dp*s + 0.1_dp*s*s
        gp(2) = -0.3_dp + 0.2_dp*s
        gp(3) = 0.2_dp
        pr(1) = 0.08_dp*(1.0_dp - s)*(1.0_dp - s)
        pr(2) = -0.16_dp*(1.0_dp - s)
        pr(3) = 0.16_dp
    end subroutine profiles

    subroutine cemv_energy_3d_grad_fortsym(n, r, z, y, y_b, z_b)
        !! Value and gradient, the contract of the fortad VJP.
        integer, intent(in) :: n
        real(dp), intent(in) :: r(n), z(n, 8), y_b
        real(dp), intent(out) :: y, z_b(n, 8)
        integer :: i
        real(dp) :: tau(3), gp(3), pr(3), w

        y = 0.0_dp
        do i = 1, n
            call profiles(z(i, 1)**2 + z(i, 2)**2, tau, gp, pr)
            call flux_map_energy_3d_gradient(r(i), z(i, 1), z(i, 2), z(i, 3), z(i, 4), &
                z(i, 5), z(i, 6), z(i, 7), z(i, 8), tau(1), tau(2), tau(3), gp(1), &
                gp(2), gp(3), pr(1), pr(2), pr(3), w, z_b(i, 1), z_b(i, 2), z_b(i, 3), &
                z_b(i, 4), z_b(i, 5), z_b(i, 6), z_b(i, 7), z_b(i, 8))
            y = y + w
            z_b(i, 1) = y_b*z_b(i, 1)
            z_b(i, 2) = y_b*z_b(i, 2)
            z_b(i, 3) = y_b*z_b(i, 3)
            z_b(i, 4) = y_b*z_b(i, 4)
            z_b(i, 5) = y_b*z_b(i, 5)
            z_b(i, 6) = y_b*z_b(i, 6)
            z_b(i, 7) = y_b*z_b(i, 7)
            z_b(i, 8) = y_b*z_b(i, 8)
        end do
    end subroutine cemv_energy_3d_grad_fortsym

    subroutine cemv_energy_3d_hess_fortsym(n, r, z, y, g, h)
        !! Value, gradient and the upper triangle of the 8x8 Hessian per point,
        !! row by row.
        integer, intent(in) :: n
        real(dp), intent(in) :: r(n), z(n, 8)
        real(dp), intent(out) :: y, g(n, 8), h(n, 36)
        integer :: i
        real(dp) :: tau(3), gp(3), pr(3), w

        y = 0.0_dp
        do i = 1, n
            call profiles(z(i, 1)**2 + z(i, 2)**2, tau, gp, pr)
            call flux_map_energy_3d(r(i), z(i, 1), z(i, 2), z(i, 3), z(i, 4), z(i, 5), &
                z(i, 6), z(i, 7), z(i, 8), tau(1), tau(2), tau(3), gp(1), gp(2), gp(3), &
                pr(1), pr(2), pr(3), w, g(i, 1), g(i, 2), g(i, 3), g(i, 4), g(i, 5), &
                g(i, 6), g(i, 7), g(i, 8), h(i, 1), h(i, 2), h(i, 3), h(i, 4), h(i, 5), &
                h(i, 6), h(i, 7), h(i, 8), h(i, 9), h(i, 10), h(i, 11), h(i, 12), h(i, 13), &
                h(i, 14), h(i, 15), h(i, 16), h(i, 17), h(i, 18), h(i, 19), h(i, 20), &
                h(i, 21), h(i, 22), h(i, 23), h(i, 24), h(i, 25), h(i, 26), h(i, 27), &
                h(i, 28), h(i, 29), h(i, 30), h(i, 31), h(i, 32), h(i, 33), h(i, 34), &
                h(i, 35), h(i, 36))
            y = y + w
        end do
    end subroutine cemv_energy_3d_hess_fortsym

    subroutine cemv_energy_chart_hess_fortsym(n, z, y, g, h)
        !! Value, gradient and the upper triangle of the 16x16 Hessian per
        !! point, row by row.
        integer, intent(in) :: n
        real(dp), intent(in) :: z(n, 16)
        real(dp), intent(out) :: y, g(n, 16), h(n, 136)
        integer :: i
        real(dp) :: tau(3), gp(3), pr(3), w

        y = 0.0_dp
        do i = 1, n
            call profiles(z(i, 1)**2 + z(i, 2)**2, tau, gp, pr)
            call flux_map_energy_chart(z(i, 1), z(i, 2), z(i, 3), z(i, 4), z(i, 5), &
                z(i, 6), z(i, 7), z(i, 8), z(i, 9), z(i, 10), z(i, 11), z(i, 12), &
                z(i, 13), z(i, 14), z(i, 15), z(i, 16), tau(1), tau(2), tau(3), gp(1), &
                gp(2), gp(3), pr(1), pr(2), pr(3), w, &
                g(i, 1), g(i, 2), g(i, 3), g(i, 4), g(i, 5), g(i, 6), g(i, 7), g(i, 8), g(i, 9), &
                g(i, 10), g(i, 11), g(i, 12), g(i, 13), g(i, 14), g(i, 15), g(i, 16), h(i, 1), &
                h(i, 2), h(i, 3), h(i, 4), h(i, 5), h(i, 6), h(i, 7), h(i, 8), h(i, 9), h(i, 10), &
                h(i, 11), h(i, 12), h(i, 13), h(i, 14), h(i, 15), h(i, 16), h(i, 17), h(i, 18), &
                h(i, 19), h(i, 20), h(i, 21), h(i, 22), h(i, 23), h(i, 24), h(i, 25), h(i, 26), &
                h(i, 27), h(i, 28), h(i, 29), h(i, 30), h(i, 31), h(i, 32), h(i, 33), h(i, 34), &
                h(i, 35), h(i, 36), h(i, 37), h(i, 38), h(i, 39), h(i, 40), h(i, 41), h(i, 42), &
                h(i, 43), h(i, 44), h(i, 45), h(i, 46), h(i, 47), h(i, 48), h(i, 49), h(i, 50), &
                h(i, 51), h(i, 52), h(i, 53), h(i, 54), h(i, 55), h(i, 56), h(i, 57), h(i, 58), &
                h(i, 59), h(i, 60), h(i, 61), h(i, 62), h(i, 63), h(i, 64), h(i, 65), h(i, 66), &
                h(i, 67), h(i, 68), h(i, 69), h(i, 70), h(i, 71), h(i, 72), h(i, 73), h(i, 74), &
                h(i, 75), h(i, 76), h(i, 77), h(i, 78), h(i, 79), h(i, 80), h(i, 81), h(i, 82), &
                h(i, 83), h(i, 84), h(i, 85), h(i, 86), h(i, 87), h(i, 88), h(i, 89), h(i, 90), &
                h(i, 91), h(i, 92), h(i, 93), h(i, 94), h(i, 95), h(i, 96), h(i, 97), h(i, 98), &
                h(i, 99), h(i, 100), h(i, 101), h(i, 102), h(i, 103), h(i, 104), h(i, 105), &
                h(i, 106), h(i, 107), h(i, 108), h(i, 109), h(i, 110), h(i, 111), h(i, 112), &
                h(i, 113), h(i, 114), h(i, 115), h(i, 116), h(i, 117), h(i, 118), h(i, 119), &
                h(i, 120), h(i, 121), h(i, 122), h(i, 123), h(i, 124), h(i, 125), h(i, 126), &
                h(i, 127), h(i, 128), h(i, 129), h(i, 130), h(i, 131), h(i, 132), h(i, 133), &
                h(i, 134), h(i, 135), h(i, 136))
            y = y + w
        end do
    end subroutine cemv_energy_chart_hess_fortsym

end module cemv_fortsym
