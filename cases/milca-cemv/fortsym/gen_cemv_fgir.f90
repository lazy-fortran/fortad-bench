! Copyright (c) 2026 MILCA contributors
! SPDX-License-Identifier: MIT
! Adapted from MILCA gen/gen_flux_map.f90; see PROVENANCE.md and
! LICENSES/MILCA-MIT.txt.
program gen_cemv_fgir
    !! Write the three CEMV leaves of fortsym/milca_flux_map_kernels.f90 as
    !! FortGen kernel IR, from the same FortSym expressions as MILCA's
    !! generator, so that any FortGen backend (here JAX) emits them.
    !!
    !! usage: gen_cemv_fgir OUTPUT_DIR
    use fortsym_expr, only: expr_t, sym, operator(+), operator(-), operator(*), &
        operator(/), operator(**)
    use fortsym_diff, only: diff
    use fortsym_subs, only: subs_many
    use fortsym_kernel_ir, only: fs_ir_t => kernel_ir_t, lower_kernel_ir
    use fortsym_fortgen_adapter, only: to_fortgen_kernel_ir
    use fortgen_kernel_ir, only: fg_ir_t => kernel_ir_t
    use fortgen_kernel_emit, only: kernel_emit_spec_t
    use fortgen_ir_text, only: write_kernel_ir_file
    use fortgen_string, only: str
    implicit none
    type(expr_t) :: r, x, y, xr, xp, xz, yr, yp, yz, tau, taup, taupp, gp, gpp, gppp, &
        pres, pp, ppp
    type(expr_t) :: v8(8), c3(3), gs3(3), b3(3), dens3, g8(8), h8(36)
    type(expr_t) :: vc(16), cq(8), cu(8), gc(3, 2), ddc, densc, gcc(16), hcc(136)
    character(5), parameter :: vn8(8) = ['x    ', 'y    ', 'x_r  ', 'x_p  ', 'x_z  ', &
        'y_r  ', 'y_p  ', 'y_z  ']
    character(5), parameter :: vnc(16) = ['x    ', 'y    ', 'x_s  ', 'x_t  ', 'x_f  ', &
        'y_s  ', 'y_t  ', 'y_f  ', 'q_r  ', 'q_rs ', 'q_rt ', 'q_rf ', 'q_z  ', 'q_zs ', &
        'q_zt ', 'q_zf ']
    character(5), parameter :: prof(9) = ['tau  ', 'taup ', 'taupp', 'gp   ', 'gpp  ', &
        'gppp ', 'pres ', 'pp   ', 'ppp  ']
    character(16) :: gn8(8), hn8(36), gnc(16), hnc(136)
    character(len=4096) :: outdir
    integer :: i, j, k

    call get_command_argument(1, outdir)
    r = sym('r'); x = sym('x'); y = sym('y')
    xr = sym('x_r'); xz = sym('x_z'); yr = sym('y_r'); yz = sym('y_z')
    xp = sym('x_p'); yp = sym('y_p')
    tau = sym('tau'); taup = sym('taup'); taupp = sym('taupp')
    gp = sym('gp'); gpp = sym('gpp'); gppp = sym('gppp')
    pres = sym('pres'); pp = sym('pp'); ppp = sym('ppp')

    v8 = [x, y, xr, xp, xz, yr, yp, yz]
    c3 = [xp*yz - xz*yp, xz*yr - xr*yz, xr*yp - xp*yr]
    gs3 = [2*(x*xr + y*yr), 2*(x*xp + y*yp), 2*(x*xz + y*yz)]
    b3 = [tau*c3(1) + gp*gs3(3)/r, tau*c3(2), tau*c3(3) - gp*gs3(1)/r]
    dens3 = r*((b3(1)**2 + b3(2)**2 + b3(3)**2)/2 - pres)
    do i = 1, 8
        g8(i) = derivative8(dens3, i)
        gn8(i) = 'w_'//trim(vn8(i))
    end do
    k = 0
    do i = 1, 8
        do j = i, 8
            k = k + 1
            h8(k) = derivative8(g8(i), j)
            hn8(k) = 'h_'//trim(vn8(i))//'_'//trim(vn8(j))
        end do
    end do
    call write_leaf('flux_map_energy_3d', [character(5) :: 'r', vn8, prof], &
        [character(16) :: 'w', gn8, hn8], [dens3, g8, h8])
    call write_leaf('flux_map_energy_3d_gradient', [character(5) :: 'r', vn8, prof], &
        [character(16) :: 'w', gn8], [dens3, g8])

    do i = 1, 8
        cu(i) = sym(trim(vnc(i)))
        cq(i) = sym(trim(vnc(8 + i)))
    end do
    vc = [cu, cq]
    ddc = cq(2)*cq(7) - cq(3)*cq(6)
    do j = 1, 2
        k = 3 + 3*(j - 1)
        gc(1, j) = (cq(7)*cu(k) - cq(6)*cu(k + 1))/ddc
        gc(3, j) = (cq(2)*cu(k + 1) - cq(3)*cu(k))/ddc
        gc(2, j) = (cu(k + 2) + ((cq(8)*cq(3) - cq(4)*cq(7))*cu(k) &
            + (cq(4)*cq(6) - cq(8)*cq(2))*cu(k + 1))/ddc)/cq(1)
    end do
    densc = ddc*subs_many(dens3, [v8, r], [cu(1), cu(2), gc(1, 1), gc(2, 1), gc(3, 1), &
        gc(1, 2), gc(2, 2), gc(3, 2), cq(1)])
    do i = 1, 16
        gcc(i) = derivative16(densc, i)
        gnc(i) = 'w_'//trim(vnc(i))
    end do
    k = 0
    do i = 1, 16
        do j = i, 16
            k = k + 1
            hcc(k) = derivative16(gcc(i), j)
            hnc(k) = 'h_'//trim(vnc(i))//'_'//trim(vnc(j))
        end do
    end do
    call write_leaf('flux_map_energy_chart', [character(5) :: vnc, prof], &
        [character(16) :: 'w', gnc, hnc], [densc, gcc, hcc])

contains

    subroutine write_leaf(name, args, outputs, roots)
        character(*), intent(in) :: name, args(:), outputs(:)
        type(expr_t), intent(in) :: roots(:)
        type(fs_ir_t) :: fs
        type(fg_ir_t) :: fg
        type(kernel_emit_spec_t) :: spec
        character(:), allocatable :: message
        logical :: ok
        integer :: m

        call lower_kernel_ir(roots, fs, ok, message)
        if (.not. ok) error stop message
        call to_fortgen_kernel_ir(fs, fg, ok, message)
        if (.not. ok) error stop message
        spec%name = str(name)
        allocate (spec%args(size(args)), spec%outputs(size(outputs)))
        do m = 1, size(args)
            spec%args(m) = str(trim(args(m)))
        end do
        do m = 1, size(outputs)
            spec%outputs(m) = str(trim(outputs(m)))
        end do
        call write_kernel_ir_file(trim(outdir)//'/'//name//'.fgir', fg, spec, ok, message)
        if (.not. ok) error stop message
        print '(a,1x,i0,a)', name, fg%n_nodes, ' nodes'
    end subroutine write_leaf

    function derivative8(e, i) result(d)
        !! d e/d v8_i with every profile a function of s = x^2 + y^2.
        type(expr_t), intent(in) :: e
        integer, intent(in) :: i
        type(expr_t) :: d

        d = diff(e, v8(i))
        if (i > 2) return
        d = d + 2*v8(i)*(diff(e, tau)*taup + diff(e, taup)*taupp + diff(e, gp)*gpp &
            + diff(e, gpp)*gppp + diff(e, pres)*pp + diff(e, pp)*ppp)
    end function derivative8

    function derivative16(e, i) result(d)
        !! d e/d vc_i with every profile a function of s = x^2 + y^2.
        type(expr_t), intent(in) :: e
        integer, intent(in) :: i
        type(expr_t) :: d

        d = diff(e, vc(i))
        if (i > 2) return
        d = d + 2*vc(i)*(diff(e, tau)*taup + diff(e, taup)*taupp + diff(e, gp)*gpp &
            + diff(e, gpp)*gppp + diff(e, pres)*pp + diff(e, pp)*ppp)
    end function derivative16

end program gen_cemv_fgir
