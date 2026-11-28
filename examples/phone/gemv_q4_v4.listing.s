(sy)mov.f32f32 r0.y, c22.x
mov.f32f32 r2.x, (0.000000)
mov.f32f32 r0.z, r51.w
(nop2) absneg.s r0.w, (abs)c22.x
add.s r2.y, c7.x, r0.z
mov.f32f32 r2.z, r0.x
(rpt2)nop
shl.b r2.w, r2.z, 2
shr.b r0.x, r0.w, 5
(nop2) shr.b r0.z, r0.w, 1
sub.s r0.w, 0, r0.x
(nop2) sub.s r1.x, 0, r0.z
sel.s32 r0.x, r0.x, r0.y, r0.w
(nop2) sel.s32 r3.x, r0.z, r0.y, r1.x
mull.u r0.y, r0.x, r2.y
cmps.s.lt p0.x, r2.w, r3.x
(nop1) madsh.m16 r0.y, r0.x, r2.y, r0.y
(nop3) madsh.m16 r3.y, r2.y, r0.x, r0.y
br !p0.x, #l89
mull.u r0.x, r3.x, r2.y
shl.b r3.z, r2.z, 3
madsh.m16 r0.x, r3.x, r2.y, r0.x
mov.f32f32 r2.x, (0.000000)
madsh.m16 r3.w, r2.y, r3.x, r0.x
l24:
(nop2) absneg.s r0.y, (abs)r2.w
add.s r0.x, r2.w, r3.w
shr.b r0.w, r0.y, 4
(nop3) shl.b r0.y, r3.z, 2
mov.s32s32 r0.z, r0.y
sub.s r1.x, 0, r0.w
add.u r0.y, c20.x, r0.x
shr.b r1.y, r0.x, 31
add.u r0.x, c21.x, r0.z
sel.s32 r0.w, r0.w, r2.w, r1.x
shr.b r1.x, r0.z, 31
(nop3) cmps.u.lt r0.z, r0.y, c20.x
sad.s32 r0.z, c20.y, (neg)r1.y, r0.z
(nop3) add.s r0.w, r0.w, r3.y
(nop1) shl.b r0.w, r0.w, 2
ldg.u8 hr0.x, g[r0.y], 4
(rpt1)nop
(ss)mov.s32s32 r0.z, r0.w
(rpt2)nop
add.u r0.y, c20.z, r0.z
(nop2) shr.b r0.z, r0.z, 31
(nop3) cmps.u.lt r0.w, r0.y, c20.z
sad.s32 r0.z, c20.w, (neg)r0.z, r0.w
(rpt5)nop
ldg.f32 r4.x, g[r0.y], 1
(sy)cov.u16u32 r0.z, hr0.x
(rpt2)cov.u16u32 r4.y, (r)hr0.y
(nop3) cmps.u.lt r0.y, r0.x, c21.x
sad.s32 r0.y, c21.y, (neg)r1.x, r0.y
and.b r0.w, r0.z, 15
(nop2) shr.b r0.z, r0.z, 4
cov.s32f32 (even)r5.x, r0.w
cov.s32f32 (even)r5.y, r0.z
ldg.u32 r1.x, g[r0.x], 4
(rpt1)nop
ldg.u32 r0.x, g[r0.x+16], 4
and.b r5.z, r4.y, 15
(nop2) shr.b r4.y, r4.y, 4
cov.s32f32 (even)r5.z, r5.z
cov.s32f32 (even)r4.y, r4.y
(rpt2)add.f r5.x, (r)r5.x, c24.x
(nop1) add.f r4.y, r4.y, c24.x
(sy)(nop1) mul.f r1.y, r1.y, r5.y
(nop1) mad.f32 r1.x, r1.x, r5.x, r1.y
(nop1) mad.f32 r1.x, r1.z, r5.z, r1.x
mad.f32 r1.x, r1.w, r4.y, r1.x
and.b r1.y, r4.z, 15
(nop2) shr.b r1.z, r4.z, 4
(rpt1)cov.s32f32 (even)r1.y, (r)r1.y
and.b r1.w, r4.w, 15
(nop2) shr.b r4.y, r4.w, 4
cov.s32f32 (even)r1.w, r1.w
cov.s32f32 (even)r4.y, r4.y
(rpt2)add.f r1.y, (r)r1.y, c24.x
add.f r4.y, r4.y, c24.x
(nop1) mad.f32 r0.x, r0.x, r1.y, r1.x
(nop1) mad.f32 r0.x, r0.y, r1.z, r0.x
(nop1) mad.f32 r0.x, r0.z, r1.w, r0.x
mad.f32 r0.x, r0.w, r4.y, r0.x
(nop3) add.s r2.w, r2.w, 256
cmps.s.lt p0.x, r2.w, r3.x
mov.s32s32 r0.y, 512
(nop2) mad.f32 r2.x, r0.x, r4.x, r2.x
(nop1) add.s r3.z, r0.y, r3.z
br p0.x, #l24
l89:
(jp)(nop3) shl.b r0.x, r2.z, 2
add.s r0.y, c22.z, r0.x
(rpt5)nop
stl.f32 l[r0.y], r2.x, 1
(ss)mov.s32s32 r0.y, 32
fence.r.w
(ss)nop
(sy)bar
l97:
(rpt2)nop
cmps.s.lt p0.x, r2.z, r0.y
(rpt5)nop
br !p0.x, #l111
(ss)add.s r0.z, r0.y, r2.z
(nop2) add.s r0.w, c22.z, r0.x
(nop3) shl.b r0.z, r0.z, 2
add.s r0.z, c22.z, r0.z
(rpt5)nop
ldl.f32 r0.z, l[r0.z], 1
ldl.f32 r1.x, l[r0.w], 1
(ss)add.f r0.z, r0.z, r1.x
(rpt5)nop
stl.f32 l[r0.w], r0.z, 1
l111:
(jp)fence.r.w
(ss)nop
(sy)bar
(nop3) ashr.b r0.y, r0.y, 1
cmps.s.gt p0.x, r0.y, 0
(rpt5)nop
br p0.x, #l97
(jp)cmps.s.eq p0.x, r2.z, 0
(rpt5)nop
br !p0.x, #l131
mov.f32f32 r0.x, c22.z
shl.b r0.y, r2.y, 2
(rpt4)nop
ldl.f32 r0.z, l[r0.x], 1
(ss)add.u r0.x, c21.z, r0.y
(nop2) shr.b r0.y, r0.y, 31
(nop3) cmps.u.lt r0.w, r0.x, c21.z
sad.s32 r0.y, c21.w, (neg)r0.y, r0.w
(rpt5)nop
stg.f32 g[r0.x], r0.z, 1
l131:
(jp)nop
end
