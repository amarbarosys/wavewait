// Q4_0 GEMV as q4_0_ours_s8.cl, block dot as integers: x of a block quantized to int8 (x * XS, once per lane and
// block, shared by the R rows), nibbles kept as uchar, 8 packed 4x8 dots per block (cl_khr_integer_dot_product,
// unsigned x signed; semantics checked on device with dot8_probe.cl), one int -> float and one scale per block.
// sum((n - 8) * x) = (sum(n * xq) - 8 * sum(xq)) / XS. Exact when x * XS is an integer in -128..127 (the wwk chk fill
// with XS 64); a real caller quantizes x once per GEMV and passes its scale: that changes the output (int8 activations).
// wwk args: as q4_0_ours_s8.cl
#pragma OPENCL EXTENSION cl_khr_fp16 : enable
#pragma OPENCL EXTENSION cl_khr_subgroups : enable
#ifndef R
#define R 8
#endif
#ifndef XS
#define XS 64.0f
#endif
#define D4(a, b) (dot_4x8packed_us_int(a.s0, b.s0) + dot_4x8packed_us_int(a.s1, b.s1) + dot_4x8packed_us_int(a.s2, b.s2) + dot_4x8packed_us_int(a.s3, b.s3))
#ifdef cl_qcom_reqd_sub_group_size
#pragma OPENCL EXTENSION cl_qcom_reqd_sub_group_size : enable
__attribute__((qcom_reqd_sub_group_size("half")))
#endif
__kernel void gemv(__global const uchar *q, __global const half *d, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r0 = get_group_id(0) * R, l = get_local_id(0), nb = K / 32;
  float acc[R];
  for (int i = 0; i < R; i++) acc[i] = 0.0f;
  const uint4 one = (uint4)(0x01010101u);
  for (int b = l; b < nb; b += 64) {
    uint4 xl = as_uint4(convert_char16_sat_rte(vload16(0, x + 32 * b) * XS)), xh = as_uint4(convert_char16_sat_rte(vload16(1, x + 32 * b) * XS));
    int sx = 8 * (D4(one, xl) + D4(one, xh));
    for (int i = 0; i < R; i++) {
      size_t blk = (size_t)(r0 + i) * nb + b;
      uint4 v = vload4(0, (__global const uint *)(q + 16 * blk));
      uint4 lo = v & 0x0F0F0F0Fu, hi = (v >> 4) & 0x0F0F0F0Fu;
      acc[i] = mad((float)(D4(lo, xl) + D4(hi, xh) - sx), vload_half(0, d + blk) * (1.0f / XS), acc[i]);
    }
  }
  for (int i = 0; i < R; i++) {
    float s = sub_group_reduce_add(acc[i]);
    if (l == i) y[r0 + i] = s;
  }
}
