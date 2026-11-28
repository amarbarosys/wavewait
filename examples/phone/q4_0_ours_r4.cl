// Q4_0 GEMV, llama.cpp flat layout (as q4_0_ours.cl), 4 rows per 64-lane group: each lane loads x for a block once and
// uses it for 4 rows (q4_0_ours.cl reloaded 128 bytes of x per 16 bytes of q per row; llama's 8x_flat shares x over 8 rows).
// wwk args (4096 x 14336): buf:28 bufh:3.5 buf:0.016 buf:0.055 i32:4096 local:1024 k=gemv g=229376 l=64
#pragma OPENCL EXTENSION cl_khr_fp16 : enable
#define R 4
__kernel void gemv(__global const uchar *q, __global const half *d, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r0 = get_group_id(0) * R, l = get_local_id(0), nb = K / 32;
  float acc[R] = {0.0f};
  for (int b = l; b < nb; b += 64) {
    float16 xl = vload16(0, x + 32 * b), xh = vload16(1, x + 32 * b);
    for (int i = 0; i < R; i++) {
      size_t blk = (size_t)(r0 + i) * nb + b;
      uchar16 v = vload16(0, q + 16 * blk);
      float16 p = (convert_float16(v & (uchar)15) - 8.0f) * xl + (convert_float16(v >> (uchar)4) - 8.0f) * xh;
      float8 p8 = p.lo + p.hi; float4 p4 = p8.lo + p8.hi; float2 p2 = p4.lo + p4.hi;
      acc[i] = mad(p2.x + p2.y, vload_half(0, d + blk), acc[i]);
    }
  }
  for (int i = 0; i < R; i++) red[i * 64 + l] = acc[i];
  barrier(CLK_LOCAL_MEM_FENCE);
  for (int w = 32; w > 0; w >>= 1) {
    if (l < w) for (int i = 0; i < R; i++) red[i * 64 + l] += red[i * 64 + l + w];
    barrier(CLK_LOCAL_MEM_FENCE);
  }
  if (l < R) y[r0 + l] = red[l * 64];
}
