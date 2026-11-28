// Q4 GEMV (the gemv_q4_v6.cl buffers) for Adreno 730: gemv_q4_v9.cl (R rows per 64-lane group share the x loads,
// scalar accumulators, nibbles from 32-bit words) with one sub_group_reduce_add per row instead of local memory and
// its barrier. -DR=4|8 (default 8). All reduces come before the first lane-dependent branch (driver E031.38
// returns wrong sums after one, see q4_0_a730_sg.cl).
// -DD8: block dot as integers through qcom_dot8_acc (a signed, b unsigned, dot8_probe.cl -DQCOM=8): x * XS as int8,
// once per lane and block. Byte-identical to v6 when x * XS is an integer in -128..127 (the wwk chk fill, XS 64);
// on real activations the output changes.
// wwk args: buf:8 buf:2 buf:0.016 buf:0.016 i32:4096 local:1024 k=gemv g=4096/R*64 l=64 o=-cl-std=CL3.0
#pragma OPENCL EXTENSION cl_khr_subgroups : enable
#ifndef R
#define R 8
#endif
#if R != 4 && R != 8
#error R must be 4 or 8
#endif
#ifndef XS
#define XS 64.0f
#endif
#define WORDS(i) uint4 w = vload4(0, (__global const uint *)(qr + (size_t)(i) * (K / 2) + b));
#ifdef D8
#pragma OPENCL EXTENSION cl_qcom_dot_product8 : enable
#define D4(a, b, t) qcom_dot8_acc(a.s3, b.s3, qcom_dot8_acc(a.s2, b.s2, qcom_dot8_acc(a.s1, b.s1, qcom_dot8_acc(a.s0, b.s0, t))))
#define ROW(i) { WORDS(i) uint4 lo = w & 0x0F0F0F0Fu, hi = (w >> 4) & 0x0F0F0F0Fu; \
    a##i = mad((float)D4(xh, hi, D4(xl, lo, sx)), sr[(i) * (K / 32) + b / 16] * (1.0f / XS), a##i); }
#else
#define N(k, m) (float)((w.s##k >> (4 * m)) & 15u)
#define L(k) N(k, 0), N(k, 2), N(k, 4), N(k, 6)
#define H(k) N(k, 1), N(k, 3), N(k, 5), N(k, 7)
#define ROW(i) { WORDS(i) \
    float16 lo = (float16)(L(0), L(1), L(2), L(3)) - 8.0f, hi = (float16)(H(0), H(1), H(2), H(3)) - 8.0f; \
    float16 p = lo * xl + hi * xh; \
    float8 p8 = p.lo + p.hi; float4 p4 = p8.lo + p8.hi; float2 p2 = p4.lo + p4.hi; \
    a##i = mad(p2.x + p2.y, sr[(i) * (K / 32) + b / 16], a##i); }
#endif
#define SUM(i) float s##i = sub_group_reduce_add(a##i);
#ifdef cl_qcom_reqd_sub_group_size
#pragma OPENCL EXTENSION cl_qcom_reqd_sub_group_size : enable
__attribute__((qcom_reqd_sub_group_size("half")))
#endif
__kernel void gemv(__global const uchar *q, __global const float *s, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r = get_group_id(0) * R, l = get_local_id(0);
  __global const uchar *qr = q + (size_t)r * (K / 2);
  __global const float *sr = s + (size_t)r * (K / 32);
  float a0 = 0.0f, a1 = 0.0f, a2 = 0.0f, a3 = 0.0f;
#if R == 8
  float a4 = 0.0f, a5 = 0.0f, a6 = 0.0f, a7 = 0.0f;
#endif
  for (int b = 16 * l; b < K / 2; b += 1024) {
    float16 xe = vload16(0, x + 2 * b), xo = vload16(1, x + 2 * b);
#ifdef D8
    const uint4 one = (uint4)(0x01010101u);
    uint4 xl = as_uint4(convert_char16_sat_rte((float16)(xe.even, xo.even) * XS)), xh = as_uint4(convert_char16_sat_rte((float16)(xe.odd, xo.odd) * XS));
    int sx = -8 * D4(xh, one, D4(xl, one, 0));
#else
    float16 xl = (float16)(xe.even, xo.even), xh = (float16)(xe.odd, xo.odd);
#endif
    ROW(0) ROW(1) ROW(2) ROW(3)
#if R == 8
    ROW(4) ROW(5) ROW(6) ROW(7)
#endif
  }
  SUM(0) SUM(1) SUM(2) SUM(3)
  float t = l == 0 ? s0 : l == 1 ? s1 : l == 2 ? s2 : s3;
#if R == 8
  SUM(4) SUM(5) SUM(6) SUM(7)
  t = l < 4 ? t : l == 4 ? s4 : l == 5 ? s5 : l == 6 ? s6 : s7;
#endif
  if (l < R) y[r + l] = t;
}
