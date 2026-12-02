program bench_milca_cemv
    !! MILCA's FortSym-generated CEMV kernels against fortad and Enzyme.
    !!
    !! Three products of the CEMV energy density, each over a batch of
    !! quadrature points with independent unknowns per point:
    !!   energy_3d_grad   value and gradient in the 8 unknowns (reverse mode),
    !!   energy_3d_hess   value, gradient and 8x8 Hessian,
    !!   chart_hess       value, gradient and 16x16 Hessian on an unknown chart.
    !! FortSym evaluates its generated leaf once per point, inlined into the
    !! loop; fortsym-call is the same leaf behind a call, and fortsym-batch
    !! the leaf's batch kernel, which holds the loop itself and is compiled
    !! at plain -O3.
    !! fortad and Enzyme
    !! differentiate the primal; their Hessian is one forward-over-reverse
    !! Hessian-vector product per unit direction, and because the points are
    !! independent one product over the batch gives that column for every
    !! point. Before timing, the three answers are compared with each other
    !! and with central differences; the errors go to a CSV. The inputs and
    !! FortSym's answers also go to build/milca_cemv/fortsym_reference.bin,
    !! against which scripts/bench_milca_cemv_jax.py checks JAX.
    use, intrinsic :: iso_fortran_env, only: dp => real64, int64
    use, intrinsic :: iso_c_binding, only: c_int, c_double
    use cemv_fortsym, only: cemv_energy_3d_grad_fortsym, cemv_energy_3d_hess_fortsym, &
        cemv_energy_chart_hess_fortsym
    use cemv_fortsym_separate, only: sep_grad => cemv_energy_3d_grad_fortsym, &
        sep_hess => cemv_energy_3d_hess_fortsym, sep_chart => cemv_energy_chart_hess_fortsym
    use cemv_fortsym_batch, only: cemv_energy_3d_grad_batch, cemv_energy_3d_hess_batch, &
        cemv_energy_chart_hess_batch
    implicit none

    interface
        subroutine cemv_energy_3d(n, r, z, y)
            import :: dp
            integer, intent(in) :: n
            real(dp), intent(in) :: r(n), z(n, 8)
            real(dp), intent(out) :: y
        end subroutine cemv_energy_3d
        subroutine cemv_energy_chart(n, z, y)
            import :: dp
            integer, intent(in) :: n
            real(dp), intent(in) :: z(n, 16)
            real(dp), intent(out) :: y
        end subroutine cemv_energy_chart
        subroutine cemv_energy_3d_vjp(n, r, z, y, y_b, z_b)
            import :: dp
            integer, intent(in) :: n
            real(dp), intent(in) :: r(n), z(n, 8), y_b
            real(dp), intent(out) :: y, z_b(n, 8)
        end subroutine cemv_energy_3d_vjp
        subroutine cemv_energy_3d_hvp(n, r, z, z_d, y, y_d, y_b, z_b, z_b_d)
            import :: dp
            integer, intent(in) :: n
            real(dp), intent(in) :: r(n), z(n, 8), z_d(n, 8), y_b
            real(dp), intent(out) :: y, y_d, z_b(n, 8), z_b_d(n, 8)
        end subroutine cemv_energy_3d_hvp
        subroutine cemv_energy_chart_hvp(n, z, z_d, y, y_d, y_b, z_b, z_b_d)
            import :: dp
            integer, intent(in) :: n
            real(dp), intent(in) :: z(n, 16), z_d(n, 16), y_b
            real(dp), intent(out) :: y, y_d, z_b(n, 16), z_b_d(n, 16)
        end subroutine cemv_energy_chart_hvp
        subroutine cemv_energy_3d_vjp_enzyme(n, r, z, zb, y, yb) &
                bind(C, name="cemv_energy_3d_vjp_enzyme")
            import :: c_int, c_double
            integer(c_int), value :: n
            real(c_double) :: r(*), z(*), zb(*), y, yb
        end subroutine cemv_energy_3d_vjp_enzyme
        subroutine cemv_energy_3d_hvp_enzyme(n, r, z, dz, zb, dzb) &
                bind(C, name="cemv_energy_3d_hvp_enzyme")
            import :: c_int, c_double
            integer(c_int), value :: n
            real(c_double) :: r(*), z(*), dz(*), zb(*), dzb(*)
        end subroutine cemv_energy_3d_hvp_enzyme
        subroutine cemv_energy_chart_hvp_enzyme(n, z, dz, zb, dzb) &
                bind(C, name="cemv_energy_chart_hvp_enzyme")
            import :: c_int, c_double
            integer(c_int), value :: n
            real(c_double) :: z(*), dz(*), zb(*), dzb(*)
        end subroutine cemv_energy_chart_hvp_enzyme
    end interface

    integer, parameter :: N = 4096, N_TRIALS = 31, N_FD = 64
    real(dp), parameter :: TARGET_SECONDS = 0.03_dp
    character(len=16), parameter :: ENGINES(6) = [character(len=16) :: "primal", &
        "fortsym", "fortsym-call", "fortad", "enzyme", "fortsym-batch"]
    integer :: out, chk
    real(dp) :: r(N), z8(N, 8), z16(N, 16)
    ! Outputs of the timed calls.
    real(dp), allocatable :: wg8(:, :), wb8(:, :), wd8(:, :), wh36(:, :), wh8(:, :, :)
    real(dp), allocatable :: wg16(:, :), wb16(:, :), wd16(:, :), wh136(:, :), wh16(:, :, :)

    call sample(r, z8, z16)
    allocate (wg8(N, 8), wb8(N, 8), wd8(N, 8), wh36(N, 36), wh8(N, 8, 8))
    allocate (wg16(N, 16), wb16(N, 16), wd16(N, 16), wh136(N, 136), wh16(N, 16, 16))
    call write_reference("build/milca_cemv/fortsym_reference.bin")
    open (newunit=out, file="results/milca_cemv.csv", status="replace", action="write")
    write (out, '(a)') "kernel,engine,n_points,trials,reps,ns_per_point_median,ns_per_point_min"
    open (newunit=chk, file="results/milca_cemv_check.csv", status="replace", action="write")
    write (chk, '(a)') "kernel,comparison,max_rel_error"
    call energy_3d_grad()
    call energy_3d_hess()
    call chart_hess()
    close (out)
    close (chk)
    print '(a)', "wrote results/milca_cemv.csv and results/milca_cemv_check.csv"

contains

    subroutine sample(r, z8, z16)
        !! Points inside the unit disc with O(1) gradients, on a chart with
        !! d = R_rho Z_theta - R_theta Z_rho bounded away from zero.
        real(dp), intent(out) :: r(:), z8(:, :), z16(:, :)
        integer :: i, k
        real(dp) :: a, rho

        do i = 1, size(r)
            a = 0.731_dp*i
            rho = 0.9_dp*sqrt(modulo(0.618034_dp*i, 1.0_dp))
            r(i) = 1.5_dp + 0.3_dp*cos(a)
            z8(i, 1) = rho*cos(a)
            z8(i, 2) = rho*sin(a)
            do k = 3, 8
                z8(i, k) = 0.8_dp*sin(1.3_dp*k + 0.37_dp*i) + 0.3_dp*(-1)**k
            end do
            z16(i, 1:2) = z8(i, 1:2)
            do k = 3, 8
                z16(i, k) = 0.7_dp*cos(0.9_dp*k + 0.41_dp*i)
            end do
            z16(i, 9) = r(i)
            z16(i, 10) = 0.30_dp + 0.05_dp*sin(0.23_dp*i)
            z16(i, 11) = 0.06_dp*sin(0.53_dp*i)
            z16(i, 12) = 0.10_dp*cos(0.29_dp*i)
            z16(i, 13) = 0.2_dp*sin(a)
            z16(i, 14) = 0.05_dp*cos(0.31_dp*i)
            z16(i, 15) = 0.35_dp + 0.05_dp*cos(0.19_dp*i)
            z16(i, 16) = 0.08_dp*sin(0.37_dp*i)
        end do
    end subroutine sample

    subroutine write_reference(path)
        !! Stream file of int32 N, then r, z8, z16 and, per product, FortSym's
        !! batch value and per-point outputs, all binary64 in column order.
        character(*), intent(in) :: path
        integer :: u
        real(dp) :: y

        open (newunit=u, file=path, access="stream", form="unformatted", &
            status="replace", action="write")
        write (u) int(N, kind=4), r, z8, z16
        call cemv_energy_3d_grad_fortsym(N, r, z8, y, 1.0_dp, wg8)
        write (u) y, wg8
        call cemv_energy_3d_hess_fortsym(N, r, z8, y, wg8, wh36)
        write (u) y, wg8, wh36
        call cemv_energy_chart_hess_fortsym(N, z16, y, wg16, wh136)
        write (u) y, wg16, wh136
        close (u)
    end subroutine write_reference

    real(dp) function rel(a, b)
        !! Normwise relative difference max|a - b|/max|b|.
        real(dp), intent(in) :: a(:), b(:)
        rel = maxval(abs(a - b))/max(maxval(abs(b)), tiny(1.0_dp))
    end function rel

    subroutine check(kernel, what, err, tol)
        character(*), intent(in) :: kernel, what
        real(dp), intent(in) :: err, tol

        write (chk, '(a,",",a,",",es10.3)') kernel, what, err
        print '(a,1x,a,1x,es10.3)', kernel, what, err
        if (.not. err <= tol) then
            print *, "MISMATCH ", kernel, " ", what
            error stop 1
        end if
    end subroutine check

    subroutine emit(kernel, engine, reps, t)
        character(*), intent(in) :: kernel, engine
        integer, intent(in) :: reps
        real(dp), intent(in) :: t(:)
        real(dp) :: s(size(t)), x
        integer :: i, j

        s = t
        do i = 2, size(s)
            x = s(i)
            j = i - 1
            do while (j >= 1)
                if (s(j) <= x) exit
                s(j + 1) = s(j)
                j = j - 1
            end do
            s(j + 1) = x
        end do
        write (out, '(a,",",a,",",i0,",",i0,",",i0,",",es12.5,",",es12.5)') kernel, &
            engine, N, size(t), reps, 1.0e9_dp*s((size(s) + 1)/2)/(reps*real(N, dp)), &
            1.0e9_dp*s(1)/(reps*real(N, dp))
        print '(a,1x,a,1x,f10.2,a)', kernel, engine, &
            1.0e9_dp*s((size(s) + 1)/2)/(reps*real(N, dp)), " ns/point"
    end subroutine emit

    real(dp) function now()
        integer(int64) :: c, rate
        call system_clock(c, rate)
        now = real(c, dp)/real(rate, dp)
    end function now

    integer function calibrate(seconds_once)
        real(dp), intent(in) :: seconds_once
        calibrate = max(3, int(TARGET_SECONDS/max(seconds_once, 1.0e-7_dp)))
    end function calibrate

    subroutine energy_3d_grad()
        character(*), parameter :: K = "energy_3d_grad"
        real(dp) :: gs(N, 8), gx(N, 8), ga(N, 8), ge(N, 8), y, ys, yb, yp, ym, h
        real(dp) :: zp(1, 8), fd(N_FD*8), an(N_FD*8)
        integer :: i, j, m

        call cemv_energy_3d(N, r, z8, yp)
        call cemv_energy_3d_grad_fortsym(N, r, z8, ys, 1.0_dp, gs)
        call check(K, "value fortsym vs primal", abs(ys - yp)/abs(yp), 1.0e-13_dp)
        call cemv_energy_3d_vjp(N, r, z8, y, 1.0_dp, ga)
        ge = 0.0_dp
        yb = 1.0_dp
        call cemv_energy_3d_vjp_enzyme(N, r, z8, ge, y, yb)
        call sep_grad(N, r, z8, y, 1.0_dp, gx)
        call check(K, "fortad vs fortsym", rel(pack(ga, .true.), pack(gs, .true.)), 1.0e-12_dp)
        call check(K, "enzyme vs fortsym", rel(pack(ge, .true.), pack(gs, .true.)), 1.0e-12_dp)
        call check(K, "fortsym-call vs fortsym", rel(pack(gx, .true.), pack(gs, .true.)), &
            1.0e-14_dp)
        call cemv_energy_3d_grad_batch(N, r, z8, y, 1.0_dp, gx)
        call check(K, "fortsym-batch vs fortsym", rel(pack(gx, .true.), pack(gs, .true.)), &
            1.0e-14_dp)
        m = 0
        do i = 1, N, N/N_FD
            do j = 1, 8
                m = m + 1
                h = 1.0e-5_dp*max(1.0_dp, abs(z8(i, j)))
                zp(1, :) = z8(i, :)
                zp(1, j) = z8(i, j) + h
                call cemv_energy_3d(1, r(i:i), zp, yp)
                zp(1, j) = z8(i, j) - h
                call cemv_energy_3d(1, r(i:i), zp, ym)
                fd(m) = (yp - ym)/(2*h)
                an(m) = gs(i, j)
            end do
        end do
        call check(K, "fortsym vs central differences", rel(an(:m), fd(:m)), 1.0e-7_dp)

        call time_kernel(K)
    end subroutine energy_3d_grad

    subroutine unpack_upper(nv, hu, hf)
        !! Rows of the upper triangle, as the leaves emit them, to full matrices.
        integer, intent(in) :: nv
        real(dp), intent(in) :: hu(:, :)
        real(dp), intent(out) :: hf(:, :, :)
        integer :: a, b, k

        k = 0
        do a = 1, nv
            do b = a, nv
                k = k + 1
                hf(:, a, b) = hu(:, k)
                hf(:, b, a) = hu(:, k)
            end do
        end do
    end subroutine unpack_upper

    subroutine energy_3d_hess()
        character(*), parameter :: K = "energy_3d_hess"
        integer, parameter :: NV = 8
        real(dp) :: gs(N, NV), hs(N, 36), hf(N, NV, NV), ha(N, NV, NV), he(N, NV, NV)
        real(dp) :: dz(N, NV), gb(N, NV), y, yd, yp, h
        real(dp) :: gp(1, NV), gm(1, NV), zp(1, NV), fd(N_FD*NV*NV), an(N_FD*NV*NV)
        integer :: i, j, m

        call cemv_energy_3d_hess_fortsym(N, r, z8, y, gs, hs)
        block
            real(dp), allocatable :: gb8(:, :), hb(:, :)
            allocate (gb8(N, NV), hb(N, 36))
            call cemv_energy_3d_hess_batch(N, r, z8, yd, gb8, hb)
            call check(K, "fortsym-batch vs fortsym", rel(pack(hb, .true.), pack(hs, .true.)), &
                1.0e-14_dp)
        end block
        call unpack_upper(NV, hs, hf)
        do j = 1, NV
            dz = 0.0_dp
            dz(:, j) = 1.0_dp
            call cemv_energy_3d_hvp(N, r, z8, dz, y, yd, 1.0_dp, gb, ha(:, :, j))
            call cemv_energy_3d_hvp_enzyme(N, r, z8, dz, gb, he(:, :, j))
        end do
        call check(K, "fortad vs fortsym", rel(pack(ha, .true.), pack(hf, .true.)), 1.0e-12_dp)
        call check(K, "enzyme vs fortsym", rel(pack(he, .true.), pack(hf, .true.)), 1.0e-12_dp)
        m = 0
        do i = 1, N, N/N_FD
            do j = 1, NV
                h = 1.0e-5_dp*max(1.0_dp, abs(z8(i, j)))
                zp(1, :) = z8(i, :)
                zp(1, j) = z8(i, j) + h
                call cemv_energy_3d_grad_fortsym(1, r(i:i), zp, yp, 1.0_dp, gp)
                zp(1, j) = z8(i, j) - h
                call cemv_energy_3d_grad_fortsym(1, r(i:i), zp, yp, 1.0_dp, gm)
                fd(m + 1:m + NV) = (gp(1, :) - gm(1, :))/(2*h)
                an(m + 1:m + NV) = hf(i, :, j)
                m = m + NV
            end do
        end do
        call check(K, "fortsym vs central differences", rel(an(:m), fd(:m)), 1.0e-7_dp)

        call time_kernel(K)
    end subroutine energy_3d_hess

    subroutine chart_hess()
        character(*), parameter :: K = "chart_hess"
        integer, parameter :: NV = 16
        real(dp), allocatable :: hs(:, :), hf(:, :, :), ha(:, :, :), he(:, :, :)
        real(dp) :: gs(N, NV), dz(N, NV), gb(N, NV), ga(N, NV), y, yd, yp, ym, ys, h
        real(dp) :: zp(1, NV), gp(N_FD*NV), gq(N_FD*NV)
        real(dp), allocatable :: fd(:), an(:)
        integer :: i, j, m

        allocate (hs(N, 136), hf(N, NV, NV), ha(N, NV, NV), he(N, NV, NV))
        allocate (fd(N_FD*NV*NV), an(N_FD*NV*NV))
        call cemv_energy_chart(N, z16, yp)
        call cemv_energy_chart_hess_fortsym(N, z16, ys, gs, hs)
        call check(K, "value fortsym vs primal", abs(ys - yp)/abs(yp), 1.0e-12_dp)
        block
            real(dp), allocatable :: gb16(:, :), hb(:, :)
            allocate (gb16(N, NV), hb(N, 136))
            call cemv_energy_chart_hess_batch(N, z16, y, gb16, hb)
            call check(K, "fortsym-batch vs fortsym", rel(pack(hb, .true.), pack(hs, .true.)), &
                1.0e-14_dp)
        end block
        call unpack_upper(NV, hs, hf)
        do j = 1, NV
            dz = 0.0_dp
            dz(:, j) = 1.0_dp
            call cemv_energy_chart_hvp(N, z16, dz, y, yd, 1.0_dp, ga, ha(:, :, j))
            call cemv_energy_chart_hvp_enzyme(N, z16, dz, gb, he(:, :, j))
        end do
        call check(K, "gradient fortad vs fortsym", rel(pack(ga, .true.), pack(gs, .true.)), &
            1.0e-12_dp)
        call check(K, "gradient enzyme vs fortsym", rel(pack(gb, .true.), pack(gs, .true.)), &
            1.0e-12_dp)
        call check(K, "fortad vs fortsym", rel(pack(ha, .true.), pack(hf, .true.)), 1.0e-12_dp)
        call check(K, "enzyme vs fortsym", rel(pack(he, .true.), pack(hf, .true.)), 1.0e-12_dp)
        ! Gradient against differences of the primal, Hessian against
        ! differences of FortSym's own gradient at the shifted point.
        m = 0
        do i = 1, N, N/N_FD
            do j = 1, NV
                m = m + 1
                h = 1.0e-5_dp*max(1.0_dp, abs(z16(i, j)))
                zp(1, :) = z16(i, :)
                zp(1, j) = z16(i, j) + h
                call cemv_energy_chart(1, zp, yp)
                zp(1, j) = z16(i, j) - h
                call cemv_energy_chart(1, zp, ym)
                gp(m) = (yp - ym)/(2*h)
                gq(m) = gs(i, j)
            end do
        end do
        call check(K, "gradient fortsym vs central differences", rel(gq(:m), gp(:m)), 1.0e-7_dp)
        m = 0
        do i = 1, N, N/N_FD
            do j = 1, NV
                block
                    real(dp) :: g1(1, NV), g2(1, NV), h1(1, 136)
                    h = 1.0e-5_dp*max(1.0_dp, abs(z16(i, j)))
                    zp(1, :) = z16(i, :)
                    zp(1, j) = z16(i, j) + h
                    call cemv_energy_chart_hess_fortsym(1, zp, ys, g1, h1)
                    zp(1, j) = z16(i, j) - h
                    call cemv_energy_chart_hess_fortsym(1, zp, ys, g2, h1)
                    fd(m + 1:m + NV) = (g1(1, :) - g2(1, :))/(2*h)
                end block
                an(m + 1:m + NV) = hf(i, :, j)
                m = m + NV
            end do
        end do
        call check(K, "fortsym vs central differences", rel(an(:m), fd(:m)), 1.0e-6_dp)

        call time_kernel(K)
    end subroutine chart_hess

    subroutine time_kernel(kernel)
        !! Median of interleaved trials, each about TARGET_SECONDS long.
        character(*), intent(in) :: kernel
        integer :: reps(size(ENGINES)), e, trial, rep
        real(dp) :: t(N_TRIALS, size(ENGINES)), t0

        do e = 1, size(ENGINES)
            call apply(kernel, e)
            t0 = now()
            do rep = 1, 3
                call apply(kernel, e)
            end do
            reps(e) = calibrate((now() - t0)/3)
        end do
        do trial = 1, N_TRIALS
            do e = 1, size(ENGINES)
                t0 = now()
                do rep = 1, reps(e)
                    call apply(kernel, e)
                end do
                t(trial, e) = now() - t0
            end do
        end do
        do e = 1, size(ENGINES)
            call emit(kernel, trim(ENGINES(e)), reps(e), t(:, e))
        end do
    end subroutine time_kernel

    subroutine apply(kernel, e)
        !! One timed call: engine e's product for the whole batch.
        character(*), intent(in) :: kernel
        integer, intent(in) :: e
        real(dp) :: y, yd, yb
        integer :: j

        select case (kernel)
        case ("energy_3d_grad")
            select case (e)
            case (1)
                call cemv_energy_3d(N, r, z8, y)
            case (2)
                call cemv_energy_3d_grad_fortsym(N, r, z8, y, 1.0_dp, wg8)
            case (3)
                call sep_grad(N, r, z8, y, 1.0_dp, wg8)
            case (4)
                call cemv_energy_3d_vjp(N, r, z8, y, 1.0_dp, wg8)
            case (5)
                wg8 = 0.0_dp
                yb = 1.0_dp
                call cemv_energy_3d_vjp_enzyme(N, r, z8, wg8, y, yb)
            case (6)
                call cemv_energy_3d_grad_batch(N, r, z8, y, 1.0_dp, wg8)
            end select
        case ("energy_3d_hess")
            select case (e)
            case (1)
                call cemv_energy_3d(N, r, z8, y)
            case (2)
                call cemv_energy_3d_hess_fortsym(N, r, z8, y, wg8, wh36)
            case (3)
                call sep_hess(N, r, z8, y, wg8, wh36)
            case (4)
                do j = 1, 8
                    wd8 = 0.0_dp
                    wd8(:, j) = 1.0_dp
                    call cemv_energy_3d_hvp(N, r, z8, wd8, y, yd, 1.0_dp, wb8, wh8(:, :, j))
                end do
            case (5)
                do j = 1, 8
                    wd8 = 0.0_dp
                    wd8(:, j) = 1.0_dp
                    call cemv_energy_3d_hvp_enzyme(N, r, z8, wd8, wb8, wh8(:, :, j))
                end do
            case (6)
                call cemv_energy_3d_hess_batch(N, r, z8, y, wg8, wh36)
            end select
        case ("chart_hess")
            select case (e)
            case (1)
                call cemv_energy_chart(N, z16, y)
            case (2)
                call cemv_energy_chart_hess_fortsym(N, z16, y, wg16, wh136)
            case (3)
                call sep_chart(N, z16, y, wg16, wh136)
            case (4)
                do j = 1, 16
                    wd16 = 0.0_dp
                    wd16(:, j) = 1.0_dp
                    call cemv_energy_chart_hvp(N, z16, wd16, y, yd, 1.0_dp, wb16, wh16(:, :, j))
                end do
            case (5)
                do j = 1, 16
                    wd16 = 0.0_dp
                    wd16(:, j) = 1.0_dp
                    call cemv_energy_chart_hvp_enzyme(N, z16, wd16, wb16, wh16(:, :, j))
                end do
            case (6)
                call cemv_energy_chart_hess_batch(N, z16, y, wg16, wh136)
            end select
        end select
    end subroutine apply

end program bench_milca_cemv
