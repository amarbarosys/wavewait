// Subgroup probe: what does sub_group_reduce_add cover in a 64-lane work group on this driver?
// Run: wws sg_probe.cl 0 1 buf:0.001 i32:0 k=probe g=64 l=64 dump=64 o=-cl-std=CL3.0[,-DHALF|-DFULL]
// out[0..7]   reduce of 1.0 seen by lanes 0..7 (64 = the whole group)     out[8..15]  reduce of the lane id (2016)
// out[16..23] get_sub_group_size                                           out[24..31] get_sub_group_local_id
// out[32..39] get_max_sub_group_size                                       out[40..47] get_num_sub_groups
// out[48..55] reduce of 1.0 seen by lanes 56..63                           out[56..63] reduce of the lane id, lanes 56..63
#pragma OPENCL EXTENSION cl_khr_subgroups : enable
#if defined(HALF) || defined(FULL)
#pragma OPENCL EXTENSION cl_qcom_reqd_sub_group_size : enable
#ifdef HALF
__attribute__((qcom_reqd_sub_group_size("half")))
#else
__attribute__((qcom_reqd_sub_group_size("full")))
#endif
#endif
__kernel void probe(__global float *out, int z) {
  int l = get_local_id(0);
  float one = sub_group_reduce_add(1.0f + z), sl = sub_group_reduce_add((float)(l + z));
  if (get_group_id(0) != 0) return;
  if (l < 8) {
    out[l] = one; out[8 + l] = sl; out[16 + l] = get_sub_group_size(); out[24 + l] = get_sub_group_local_id();
    out[32 + l] = get_max_sub_group_size(); out[40 + l] = get_num_sub_groups();
  }
  if (l >= 56) { out[l - 8] = one; out[l] = sl; }
}
