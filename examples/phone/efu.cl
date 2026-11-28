// EFU-bound: dependent native_exp / native_rsqrt chain (special-function unit), one load and one store.
__kernel void k(__global float *a, int n) {
  int i = get_global_id(0); float x = a[i] * 1e-3f + 0.5f;
  for (int j = 0; j < 64; j++) x = native_rsqrt(native_exp(x) + 1.0f);
  a[i] = x;
}
