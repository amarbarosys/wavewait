// Q4_0 GEMV in llama.cpp's flat layout (as q4_0_ours.cl), 4 rows per 64-lane group for Adreno 640: x for a block is
// loaded once and used by 4 rows (q4_0_ours.cl: 8 x loads per weight load), accumulators are 4 scalars (the float acc[R]
// of q4_0_ours_r4.cl went to private memory on this compiler: 4x slower), one barrier, lane i reduces row i in the
// order of q4_0_ours.cl's local tree. Bit-identical to q4_0_ours.cl.
// wwk args (14336 rows x 4096): buf:28 bufh:3.5 buf:0.016 buf:0.055 i32:4096 local:1024 k=gemv g=229376 l=64
#pragma OPENCL EXTENSION cl_khr_fp16 : enable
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
__kernel void gemv(__global const uchar *q, __global const half *d, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r = get_group_id(0) * 4, l = get_local_id(0), nb = K / 32;
  __global const uchar *qr = q + (size_t)r * nb * 16;
  __global const half *dr = d + (size_t)r * nb;
  float a0 = 0.0f, a1 = 0.0f, a2 = 0.0f, a3 = 0.0f;
  for (int b = l; b < nb; b += 64) {
    float16 xl = vload16(0, x + 32 * b), xh = vload16(1, x + 32 * b);
    ROW(0) ROW(1) ROW(2) ROW(3)
  }
  red[l] = a0; red[64 + l] = a1; red[128 + l] = a2; red[192 + l] = a3;
  barrier(CLK_LOCAL_MEM_FENCE);
  if (l < 4) {
    __local const float *v = red + 64 * l;
    float16 c = (vload16(0, v) + vload16(2, v)) + (vload16(1, v) + vload16(3, v));
    float8 c8 = c.lo + c.hi; float4 c4 = c8.lo + c8.hi; float2 c2 = c4.lo + c4.hi;
    y[r + l] = c2.x + c2.y;
  }
}
