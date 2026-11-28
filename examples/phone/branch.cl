// divergent: odd and even lanes take different 32-step chains, so every wave runs both paths.
__kernel void k(__global float *a, int n) {
  int i = get_global_id(0); float x = a[i];
  for (int j = 0; j < 16; j++) {
    if ((i + j) & 1) { for (int t = 0; t < 8; t++) x = mad(x, 1.0001f, 0.5f); }
    else { for (int t = 0; t < 8; t++) x = mad(x, 0.9999f, -0.25f); }
  }
  a[i] = x;
}
