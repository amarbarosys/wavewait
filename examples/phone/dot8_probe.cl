// Semantics probe for the 8-bit dot builtins on Adreno (cl_qcom_dot_product8 has no public spec; the vectors follow
// a8nova/adreno-llms dot8_probe.cl). Inputs go through the kernel arg z (0) so the compiler cannot fold them.
// Run: wws dot8_probe.cl 0 1 buf:0.001 i32:0 k=probe g=64 l=64 dump=12 o=-cl-std=CL3.0[,-DQCOM[=N]]
// Default: the cl_khr_integer_dot_product builtins (out[8..11]). -DQCOM: the first N qcom_dot8_acc vectors
// (out[0..7], default all). Without -cl-std the compiler rejects the qcom pragma as an unsupported extension.
#ifdef QCOM
#pragma OPENCL EXTENSION cl_qcom_dot_product8 : enable
#if QCOM + 0 == 0
#undef QCOM
#define QCOM 8
#endif
#endif
__kernel void probe(__global float *out, int z) {
  if (get_global_id(0) != 0) return;
  uint u = (uint)z;
#ifdef QCOM
  out[0] = qcom_dot8_acc(0x04030201u + u, 0x01010101u + u, z);          // 10 on every reading
#if QCOM > 1
  out[1] = qcom_dot8_acc(0x000000FFu + u, 0x00000001u + u, z);          // a signed -1, a unsigned 255
  out[2] = qcom_dot8_acc(0x00000001u + u, 0x000000FFu + u, z);          // b signed -1, b unsigned 255
  out[3] = qcom_dot8_acc(0x000000FFu + u, 0x000000FFu + u, z);          // ss 1, uu 65025, mixed -255
  out[4] = qcom_dot8_acc(0x00000001u + u, 0x00000001u + u, 100 + z);    // accumulator: 101
  out[5] = qcom_dot8_acc(0x00000021u + u, 0x00000011u + u, z);          // bytes 561, nibbles 3
  out[6] = qcom_dot8_acc(0x02000000u + u, 0x03000000u + u, z);          // lanes aligned: 6
  out[7] = qcom_dot8_acc(0x7F7F7F7Fu + u, 0x7F7F7F7Fu + u, 0x7FFFFFF0 + z);  // +64516: saturates 2147483647, wraps < 0
#endif
#else
  out[8] = dot_4x8packed_us_int(0x000000FFu + u, 0x000000FFu + u);      // unsigned x signed: -255
  out[9] = dot_4x8packed_ss_int(0x000000FFu + u, 0x000000FFu + u);      // signed x signed: 1
  out[10] = dot_4x8packed_uu_uint(0x000000FFu + u, 0x000000FFu + u);    // unsigned x unsigned: 65025
  out[11] = dot_acc_sat_4x8packed_us_int(0x04030201u + u, 0xFF010101u + u, 100 + z);  // 1 + 2 + 3 - 4 + 100 = 102
#endif
}
