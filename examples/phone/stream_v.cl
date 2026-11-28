// stream.cl with V floats per work item (one vload/vstore): the same bytes and the same result with 1/V of the
// threads. -DV=4|8|16 (default 16). wwk args (32 MB): buf:32 i32:8388608 g=8388608/V l=64 k=k
#ifndef V
#define V 16
#endif
#define CAT_(a, b) a##b
#define CAT(a, b) CAT_(a, b)
__kernel void k(__global float *a, int n) { int i = get_global_id(0); CAT(vstore, V)(CAT(vload, V)(i, a) * 1.0001f + 1.0f, i, a); }
