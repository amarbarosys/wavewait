// ALU-bound: 64 dependent mads (fma() is emulated on Adreno 640: 350 ms) per element, one load and one store.
__kernel void k(__global float *a, int n) {
  int i = get_global_id(0); float x = a[i], y = 1.0001f;
  for (int j = 0; j < 64; j++) { x = mad(x, y, 0.5f); y = mad(y, x, -0.25f); }
  a[i] = x + y;
}
