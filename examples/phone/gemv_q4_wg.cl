// Q4 GEMV, one 64-lane work-group per row: lane l reads bytes l, l+64, ... (adjacent lanes, adjacent bytes),
// then a local-memory tree reduction. Same math as gemv_q4.cl; wavewait showed idle 31 % + mem 25 % there.
// wwk args: buf:8 buf:2 buf:0.016 buf:0.016 i32:4096 local:256 k=gemv g=262144 l=64
__kernel void gemv(__global const uchar *q, __global const float *s, __global const float *x, __global float *y, int K,
                   __local float *red) {
  int r = get_group_id(0), l = get_local_id(0);
  __global const uchar *qr = q + (size_t)r * (K / 2);
  __global const float *sr = s + (size_t)r * (K / 32);
  float acc = 0.0f;
  for (int b = l; b < K / 2; b += 64) {
    uchar v = qr[b];
    float sc = sr[b / 16];
    acc = mad((float)((v & 15) - 8) * sc, x[2 * b], acc);
    acc = mad((float)((v >> 4) - 8) * sc, x[2 * b + 1], acc);
  }
  red[l] = acc;
  barrier(CLK_LOCAL_MEM_FENCE);
  for (int w = 32; w > 0; w >>= 1) {
    if (l < w) red[l] += red[l + w];
    barrier(CLK_LOCAL_MEM_FENCE);
  }
  if (l == 0) y[r] = red[0];
}
