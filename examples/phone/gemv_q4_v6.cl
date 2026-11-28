// Q4 GEMV, 64-lane group per row, uchar16 per lane (32 weights = exactly one scale): 4x fewer, 4x larger loads
// than v4, for Mali where v4 stayed memory-latency bound (wait 74 % class). Local reduction as in v4.
// wwk args: buf:8 buf:2 buf:0.016 buf:0.016 i32:4096 local:256 k=gemv g=262144 l=64
__kernel void gemv(__global const uchar *q, __global const float *s, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r = get_group_id(0), l = get_local_id(0);
  __global const uchar *qr = q + (size_t)r * (K / 2);
  __global const float *sr = s + (size_t)r * (K / 32);
  float acc = 0.0f;
  for (int b = 16 * l; b < K / 2; b += 1024) {
    uchar16 v = vload16(0, qr + b);
    float16 lo = convert_float16(v & (uchar)15) - 8.0f, hi = convert_float16(v >> (uchar)4) - 8.0f;
    float16 xe = vload16(0, x + 2 * b), xo = vload16(1, x + 2 * b);  // x[2b..2b+31]: even/odd split below
    float16 xl = (float16)(xe.even, xo.even), xh = (float16)(xe.odd, xo.odd);
    float16 p = lo * xl + hi * xh;
    float8 p8 = p.lo + p.hi; float4 p4 = p8.lo + p8.hi; float2 p2 = p4.lo + p4.hi;
    acc = mad(p2.x + p2.y, sr[b / 16], acc);
  }
  red[l] = acc;
  barrier(CLK_LOCAL_MEM_FENCE);
  for (int w = 32; w > 0; w >>= 1) {
    if (l < w) red[l] += red[l + w];
    barrier(CLK_LOCAL_MEM_FENCE);
  }
  if (l == 0) y[r] = red[0];
}
