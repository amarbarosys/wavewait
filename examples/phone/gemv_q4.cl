// Naive Q4 GEMV, one work-item per row: y[r] = sum_k (nibble(q[r,k]) - 8) * s[r, k/32] * x[k].
// wwk args: buf:8 buf:2 buf:0.016 buf:0.016 i32:4096 k=gemv g=4096   (4096 x 4096 weights, 8 MB packed)
__kernel void gemv(__global const uchar *q, __global const float *s, __global const float *x, __global float *y, int K) {
  int r = get_global_id(0);
  __global const uchar *qr = q + (size_t)r * (K / 2);
  __global const float *sr = s + (size_t)r * (K / 32);
  float acc = 0.0f;
  for (int k = 0; k < K; k += 2) {
    uchar b = qr[k / 2];
    float sc = sr[k / 32];
    acc = mad((float)((b & 15) - 8) * sc, x[k], acc);
    acc = mad((float)((b >> 4) - 8) * sc, x[k + 1], acc);
  }
  y[r] = acc;
}
