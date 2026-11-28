// examples/saxpy.hip's kernel launched 2000 times after 1 s of other GPU work: the program for tools/att-warm.sh.
// The first dispatch of a kernel is cold (caches, clocks); the 1000th is warm. `spin` is the other work (it is not
// `saxpy`, so ATT_KERNEL=saxpy leaves it out of the capture and out of the iteration count).
#include <hip/hip_runtime.h>
#include <chrono>
#include <cstdio>
#include <cstdlib>
extern "C" __global__ void saxpy(float* out, const float* x, const float* y) {
  __shared__ float t[256];
  int i = blockIdx.x * blockDim.x + threadIdx.x;
  t[threadIdx.x] = x[i];
  __syncthreads();
  out[i] = 2.0f * t[255 - threadIdx.x] + y[i];
}
extern "C" __global__ void spin(float* a, int iters) {
  int i = blockIdx.x * blockDim.x + threadIdx.x;
  float v = a[i];
  for (int k = 0; k < iters; k++) v = v * 1.0001f + 0.5f;
  a[i] = v;
}
int main() {
  const int N = 49152;
  float *dout, *dx, *dy, *dspin;
  hipMalloc(&dout, N*sizeof(float));
  hipMalloc(&dx, N*sizeof(float));
  hipMalloc(&dy, N*sizeof(float));
  hipMalloc(&dspin, N*sizeof(float));
  float *hx = (float*)malloc(N*sizeof(float));
  float *hy = (float*)malloc(N*sizeof(float));
  for (int i=0;i<N;i++){hx[i]=(float)i; hy[i]=(float)(i+1);}
  hipMemcpy(dx,hx,N*sizeof(float),hipMemcpyHostToDevice);
  hipMemcpy(dy,hy,N*sizeof(float),hipMemcpyHostToDevice);
  hipMemcpy(dspin,hx,N*sizeof(float),hipMemcpyHostToDevice);
  auto t0 = std::chrono::steady_clock::now();
  while (std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count() < 1.0) {
    hipLaunchKernelGGL(spin, dim3(192), dim3(256), 0, 0, dspin, 1 << 20);
    hipDeviceSynchronize();
  }
  for (int it = 0; it < 2000; it++)
    hipLaunchKernelGGL(saxpy, dim3(192), dim3(256), 0, 0, dout, dx, dy);
  hipDeviceSynchronize();
  float ho[2];
  hipMemcpy(ho,dout,2*sizeof(float),hipMemcpyDeviceToHost);
  printf("out[0]=%f out[1]=%f\n", ho[0], ho[1]);
  return 0;
}
