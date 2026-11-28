// Q4_0 GEMV, llama.cpp flat layout, for Adreno 730: q4_0_a730_sg.cl with the block dot as integers through
// cl_qcom_dot_product8 (this driver has no cl_khr_integer_dot_product). Checked with dot8_probe.cl -DQCOM=8:
// int qcom_dot8_acc(uint a, uint b, int acc) = acc + sum of 4 products, a's bytes signed, b's bytes unsigned,
// saturating; qcom_udot8_acc is unsigned x unsigned.
// x of a block is quantized to int8 (x * XS) once per lane and block and shared by the R rows; nibbles stay
// unsigned: sum((n - 8) * x) = (sum(n * xq) - 8 * sum(xq)) / XS. Exact, and byte-identical to q4_0_ours.cl, when
// x * XS is an integer in -128..127 (the wwk chk fill with XS 64). On real activations the output changes.
// -DR=4|8 (default 8). wwk args (14336 rows x 4096): as q4_0_a730_sg.cl, o=-cl-std=CL3.0
#pragma OPENCL EXTENSION cl_khr_fp16 : enable
#pragma OPENCL EXTENSION cl_khr_subgroups : enable
#pragma OPENCL EXTENSION cl_qcom_dot_product8 : enable
#ifndef R
#define R 8
#endif
#if R != 4 && R != 8
#error R must be 4 or 8
#endif
#ifndef XS
#define XS 64.0f
#endif
#define D4(a, b, t) qcom_dot8_acc(a.s3, b.s3, qcom_dot8_acc(a.s2, b.s2, qcom_dot8_acc(a.s1, b.s1, qcom_dot8_acc(a.s0, b.s0, t))))
#define ROW(i) { uint4 w = vload4(0, (__global const uint *)(qr + ((size_t)(i) * nb + b) * 16)); \
    uint4 lo = w & 0x0F0F0F0Fu, hi = (w >> 4) & 0x0F0F0F0Fu; \
    int t = D4(xh, hi, D4(xl, lo, sx)); \
    a##i = mad((float)t, vload_half(0, dr + (size_t)(i) * nb + b) * (1.0f / XS), a##i); }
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
  const uint4 one = (uint4)(0x01010101u);
  float a0 = 0.0f, a1 = 0.0f, a2 = 0.0f, a3 = 0.0f;
#if R == 8
  float a4 = 0.0f, a5 = 0.0f, a6 = 0.0f, a7 = 0.0f;
#endif
  for (int b = l; b < nb; b += 64) {
    uint4 xl = as_uint4(convert_char16_sat_rte(vload16(0, x + 32 * b) * XS)), xh = as_uint4(convert_char16_sat_rte(vload16(1, x + 32 * b) * XS));
    int sx = -8 * D4(xh, one, D4(xl, one, 0));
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
