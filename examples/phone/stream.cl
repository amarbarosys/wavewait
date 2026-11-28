// memory-bound: one read and one write per element, no reuse.
__kernel void k(__global float *a, int n) { int i = get_global_id(0); a[i] = a[i] * 1.0001f + 1.0f; }
