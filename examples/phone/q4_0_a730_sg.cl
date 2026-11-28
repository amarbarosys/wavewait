// Q4_0 GEMV, llama.cpp flat layout, for Adreno 730: q4_0_ours_x4.cl (R rows per 64-lane group share the x loads,
// scalar accumulators, nibbles from 32-bit words) with the reduce as one sub_group_reduce_add per row: no local
// memory, no barrier. -DR=4|8 (default 8: 860 us against 917 at R=4 and 920 for x4), -DU8 = nibbles from uchar16.
// The sum order of sub_group_reduce_add is the driver's: compare the output hash with q4_0_ours.cl before use.
// The global size is rows / R * 64: an arm that passes the R=4 size must also pass -DR=4, or it reads past the rows.
// wwk args (14336 rows x 4096): buf:28 bufh:3.5 buf:0.016 buf:0.055 i32:4096 local:1024 k=gemv g=114688 l=64 o=-cl-std=CL3.0   (R=4: g=229376 o=-cl-std=CL3.0,-DR=4)
#pragma OPENCL EXTENSION cl_khr_fp16 : enable
#pragma OPENCL EXTENSION cl_khr_subgroups : enable
#ifndef R
#define R 8
#endif
#if R != 4 && R != 8
#error R must be 4 or 8
#endif
#ifdef U8
#define LOHI(i) uchar16 v = vload16(0, qr + ((size_t)(i) * nb + b) * 16); \
    float16 lo = convert_float16(v & (uchar)15) - 8.0f, hi = convert_float16(v >> (uchar)4) - 8.0f;
#else
#define N(k, m) (float)((w.s##k >> (4 * m)) & 15u)
#define L(k) N(k, 0), N(k, 2), N(k, 4), N(k, 6)
#define H(k) N(k, 1), N(k, 3), N(k, 5), N(k, 7)
#define LOHI(i) uint4 w = vload4(0, (__global const uint *)(qr + ((size_t)(i) * nb + b) * 16)); \
    float16 lo = (float16)(L(0), L(1), L(2), L(3)) - 8.0f, hi = (float16)(H(0), H(1), H(2), H(3)) - 8.0f;
#endif
#define ROW(i) { LOHI(i) \
    float16 p = lo * xl + hi * xh; \
    float8 p8 = p.lo + p.hi; float4 p4 = p8.lo + p8.hi; float2 p2 = p4.lo + p4.hi; \
    a##i = mad(p2.x + p2.y, vload_half(0, dr + (size_t)(i) * nb + b), a##i); }
// All reduces come before the first lane-dependent branch: on the Adreno 730 driver (E031.38) a reduce placed after
// `if (l == i)` returned a wrong sum for every row but the first of a group (sg_probe.cl is right, this was not).
#define SUM(i) float s##i = sub_group_reduce_add(a##i);
#ifdef cl_qcom_reqd_sub_group_size
#pragma OPENCL EXTENSION cl_qcom_reqd_sub_group_size : enable
__attribute__((qcom_reqd_sub_group_size("half")))
#endif
__kernel void gemv(__global const uchar *q, __global const half *d, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r = get_group_id(0) * R, l = get_local_id(0), nb = K / 32;
  __global const uchar *qr = q + (size_t)r * nb * 16;
  __global const half *dr = d + (size_t)r * nb;
  float a0 = 0.0f, a1 = 0.0f, a2 = 0.0f, a3 = 0.0f;
#if R == 8
  float a4 = 0.0f, a5 = 0.0f, a6 = 0.0f, a7 = 0.0f;
#endif
  for (int b = l; b < nb; b += 64) {
    float16 xl = vload16(0, x + 32 * b), xh = vload16(1, x + 32 * b);
    ROW(0) ROW(1) ROW(2) ROW(3)
#if R == 8
    ROW(4) ROW(5) ROW(6) ROW(7)
#endif
  }
  SUM(0) SUM(1) SUM(2) SUM(3)
  float s = l == 0 ? s0 : l == 1 ? s1 : l == 2 ? s2 : s3;
#if R == 8
  SUM(4) SUM(5) SUM(6) SUM(7)
  s = l < 4 ? s : l == 4 ? s4 : l == 5 ? s5 : l == 6 ? s6 : s7;
#endif
  if (l < R) y[r + l] = s;
}
