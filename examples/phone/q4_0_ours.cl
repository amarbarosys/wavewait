// Q4_0 GEMV in llama.cpp's flat layout (same buffers as kernel_mul_mat_q4_0_f32_8x_flat):
// q: 16 bytes per 32-weight block, low nibble of byte j = weight j, high nibble = weight j+16; d: one half per block.
// One 64-lane group per row, one block per lane per step (the gemv_q4_v6 shape), local reduction.
// wwk args (4096 x 14336): buf:28 bufh:3.5 buf:0.016 buf:0.055 i32:4096 local:256 k=gemv g=917504 l=64
#pragma OPENCL EXTENSION cl_khr_fp16 : enable
__kernel void gemv(__global const uchar *q, __global const half *d, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r = get_group_id(0), l = get_local_id(0), nb = K / 32;
  __global const uchar *qr = q + (size_t)r * nb * 16;
  __global const half *dr = d + (size_t)r * nb;
  float acc = 0.0f;
  for (int b = l; b < nb; b += 64) {
    uchar16 v = vload16(0, qr + 16 * b);
    float16 lo = convert_float16(v & (uchar)15) - 8.0f, hi = convert_float16(v >> (uchar)4) - 8.0f;
    float16 xl = vload16(0, x + 32 * b), xh = vload16(1, x + 32 * b);
    float16 p = lo * xl + hi * xh;
    float8 p8 = p.lo + p.hi; float4 p4 = p8.lo + p8.hi; float2 p2 = p4.lo + p4.hi;
    acc = mad(p2.x + p2.y, vload_half(0, dr + b), acc);
  }
  red[l] = acc;
  barrier(CLK_LOCAL_MEM_FENCE);
  for (int w = 32; w > 0; w >>= 1) {
    if (l < w) red[l] += red[l + w];
    barrier(CLK_LOCAL_MEM_FENCE);
  }
  if (l == 0) y[r] = red[0];
}
