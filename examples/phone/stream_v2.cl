// stream.cl with W floats per thread (-DW=4|8|16, default 4): one read and one write per element as before, but
// 1/W of the threads (stream.cl: idle 22 %, one 4-byte load and store per thread) and one 16-byte transaction per
// 4 floats. W = 4, 8 and 16 run the same on Adreno 640 (4 MB read + 4 MB written in 265 us = the 30 GB/s the bus
// gives); W = 16 with local size 128 loses. Same arithmetic per element: the checksum equals stream.cl's.
// wwk args (4 MB): buf:4 i32:1048576 k=k g=262144 l=64
#ifndef W
#define W 4
#endif
#if W == 16
#define VT float16
#define LD vload16
#define ST vstore16
#elif W == 8
#define VT float8
#define LD vload8
#define ST vstore8
#else
#define VT float4
#define LD vload4
#define ST vstore4
#endif
__kernel void k(__global float *a, int n) {
  int i = get_global_id(0);
  VT v = LD(i, a);
  ST(v * 1.0001f + 1.0f, i, a);
}
