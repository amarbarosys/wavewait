// Q4 GEMV, one 64-lane work-group per row, uchar4 per lane (8 weights): lane l reads bytes 4l, 4l+256, ... (adjacent lanes, adjacent bytes),
// then local reduction. Step after gemv_q4_wg.cl (wavewait: alu 70 %, vectorize).
// wwk args: buf:8 buf:2 buf:0.016 buf:0.016 i32:4096 local:256 k=gemv g=262144 l=64
__kernel void gemv(__global const uchar *q, __global const float *s, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r = get_group_id(0), l = get_local_id(0);
  __global const uchar *qr = q + (size_t)r * (K / 2);
  __global const float *sr = s + (size_t)r * (K / 32);
  float acc = 0.0f;
  for (int b = 4 * l; b < K / 2; b += 256) {
    uchar4 v = vload4(0, qr + b);
    float sc = sr[b / 16];
    float8 xv = vload8(0, x + 2 * b);
    float8 w = (float8)((float)(v.x & 15), (float)(v.x >> 4), (float)(v.y & 15), (float)(v.y >> 4), (float)(v.z & 15), (float)(v.z >> 4), (float)(v.w & 15), (float)(v.w >> 4)) - 8.0f;
    float8 p = w * xv;
    acc = mad(p.s0 + p.s1 + p.s2 + p.s3 + p.s4 + p.s5 + p.s6 + p.s7, sc, acc);
  }
  red[l] = acc;
  barrier(CLK_LOCAL_MEM_FENCE);
  for (int w = 32; w > 0; w >>= 1) {
    if (l < w) red[l] += red[l + w];
    barrier(CLK_LOCAL_MEM_FENCE);
  }
  if (l == 0) y[r] = red[0];
}
