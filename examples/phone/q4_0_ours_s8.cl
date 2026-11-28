// Q4_0 GEMV, flat layout (q: 16 B per block, d: one half per block), R rows per subgroup: each lane takes blocks
// l, l+W, ... of all R rows, x for a block loaded once and used R times (as q4_0_ours_r4.cl), then one
// sub_group_reduce_add per row instead of the local-memory tree and its 6 barriers.
// Build options (wws/wwk o=): -DW=128 full-wave subgroups (local 128); -DNSG rows by subgroup, so the local size can be
// any multiple of W (no barrier: up to 1024); -DH16 products and block sums in fp16 (output differs ~1e-3 relative).
// wwk args (M x K): buf:M*K/2 bufh:M*K/16 buf:4K buf:4M i32:K local:1024 k=gemv g=M/R*W l=W
#pragma OPENCL EXTENSION cl_khr_fp16 : enable
#pragma OPENCL EXTENSION cl_khr_subgroups : enable
#ifndef R
#define R 8
#endif
#ifndef W
#define W 64
#endif
#ifdef H16
#define V16 half16
#define V8 half8
#define V4 half4
#define V2 half2
#define CV convert_half16
#else
#define V16 float16
#define V8 float8
#define V4 float4
#define V2 float2
#define CV convert_float16
#endif
#ifdef cl_qcom_reqd_sub_group_size
#pragma OPENCL EXTENSION cl_qcom_reqd_sub_group_size : enable
#if W == 128
__attribute__((qcom_reqd_sub_group_size("full")))
#else
__attribute__((qcom_reqd_sub_group_size("half")))
#endif
#endif
__kernel void gemv(__global const uchar *q, __global const half *d, __global const float *x, __global float *y, int K,
                   __local float *red) {
#ifdef NSG
  int r0 = (get_group_id(0) * get_num_sub_groups() + get_sub_group_id()) * R, l = get_sub_group_local_id(), nb = K / 32;
#else
  int r0 = get_group_id(0) * R, l = get_local_id(0), nb = K / 32;
#endif
  float acc[R];
  for (int i = 0; i < R; i++) acc[i] = 0.0f;
  for (int b = l; b < nb; b += W) {
    V16 xl = CV(vload16(0, x + 32 * b)), xh = CV(vload16(1, x + 32 * b));
    for (int i = 0; i < R; i++) {
      size_t blk = (size_t)(r0 + i) * nb + b;
      uchar16 v = vload16(0, q + 16 * blk);
      V16 p = (CV(v & (uchar)15) - 8.0f) * xl + (CV(v >> (uchar)4) - 8.0f) * xh;
      V8 p8 = p.lo + p.hi; V4 p4 = p8.lo + p8.hi; V2 p2 = p4.lo + p4.hi;
      acc[i] = mad((float)(p2.x + p2.y), vload_half(0, d + blk), acc[i]);
    }
  }
  for (int i = 0; i < R; i++) {
    float s = sub_group_reduce_add(acc[i]);
    if (l == i) y[r0 + i] = s;
  }
}
