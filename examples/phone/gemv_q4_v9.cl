// Q4 GEMV for Adreno 640, R rows per 64-lane group (-DR=2|4|8, default 4), bit-identical to gemv_q4_v6.cl:
// 1. x for a 32-weight block is loaded and split once and used by R rows (v6: 8 x loads per weight load; with the x
//    loads removed the one-row kernel ran 2.3x faster: load-issue bound while the counters said alu 87 %).
// 2. nibbles from 32-bit words: (w >> 4m) & 15 is one `shrm`, the uchar16 form (-DU8) costs shrm + shr + and + and.
// 3. one barrier, lane i reduces row i from local memory in the order of v6's 6-round tree.
// Scalars per row, no private array (float acc[R] goes to memory on this compiler). Local memory stays at R * 256
// bytes: 8 rows and more lose (code size, and local bytes per group cut the groups in flight). Weights as an
// rgba32ui image1d_buffer (one texel per block) lose too: 825 vs 655 us.
// wwk args: buf:8 buf:2 buf:0.016 buf:0.016 i32:4096 local:1024 k=gemv g=65536 l=64   (R=2: local:512 g=131072 o=-DR=2; R=8: local:2048 g=32768 o=-DR=8)
#ifndef R
#define R 4
#endif
#ifdef U8
#define LOHI(i) uchar16 v = vload16(0, qr + (size_t)(i) * (K / 2) + b); \
    float16 lo = convert_float16(v & (uchar)15) - 8.0f, hi = convert_float16(v >> (uchar)4) - 8.0f;
#else
#define N(k, m) (float)((w.s##k >> (4 * m)) & 15u)
#define L(k) N(k, 0), N(k, 2), N(k, 4), N(k, 6)
#define H(k) N(k, 1), N(k, 3), N(k, 5), N(k, 7)
#define LOHI(i) uint4 w = vload4(0, (__global const uint *)(qr + (size_t)(i) * (K / 2) + b)); \
    float16 lo = (float16)(L(0), L(1), L(2), L(3)) - 8.0f, hi = (float16)(H(0), H(1), H(2), H(3)) - 8.0f;
#endif
#define ROW(i) { LOHI(i) \
    float16 p = lo * xl + hi * xh; \
    float8 p8 = p.lo + p.hi; float4 p4 = p8.lo + p8.hi; float2 p2 = p4.lo + p4.hi; \
    a##i = mad(p2.x + p2.y, sr[(i) * (K / 32) + b / 16], a##i); }
__kernel void gemv(__global const uchar *q, __global const float *s, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r = get_group_id(0) * R, l = get_local_id(0);
  __global const uchar *qr = q + (size_t)r * (K / 2);
  __global const float *sr = s + (size_t)r * (K / 32);
  float a0 = 0.0f, a1 = 0.0f, a2 = 0.0f, a3 = 0.0f, a4 = 0.0f, a5 = 0.0f, a6 = 0.0f, a7 = 0.0f;
  for (int b = 16 * l; b < K / 2; b += 1024) {
    float16 xe = vload16(0, x + 2 * b), xo = vload16(1, x + 2 * b);
    float16 xl = (float16)(xe.even, xo.even), xh = (float16)(xe.odd, xo.odd);
    ROW(0) ROW(1)
#if R > 2
    ROW(2) ROW(3)
#endif
#if R > 4
    ROW(4) ROW(5) ROW(6) ROW(7)
#endif
  }
  red[l] = a0; red[64 + l] = a1;
#if R > 2
  red[128 + l] = a2; red[192 + l] = a3;
#endif
#if R > 4
  red[256 + l] = a4; red[320 + l] = a5; red[384 + l] = a6; red[448 + l] = a7;
#endif
#if R != 2 && R != 4 && R != 8
#error "R is 2, 4 or 8"
#endif
  barrier(CLK_LOCAL_MEM_FENCE);
  if (l < R) {
    __local const float *v = red + 64 * l;
    float16 c = (vload16(0, v) + vload16(2, v)) + (vload16(1, v) + vload16(3, v));
    float8 c8 = c.lo + c.hi; float4 c4 = c8.lo + c8.hi; float2 c2 = c4.lo + c4.hi;
    y[r + l] = c2.x + c2.y;
  }
}
