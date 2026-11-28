// wwm: Mali GPU counter probe for wavewait phone (runs on the phone, no root): Arm libGPUCounters (hwcpipe) samples
// every counter the GPU supports around N OpenCL enqueues and around an equal idle window, through /dev/mali0.
// wwm run K.cl N MB BIN [ARGS]  -> stdout TSV: counter-name idle run   (ARGS and kernel setup: tools/wwk.c cl_setup)
// stderr: time_us, counters. Mali dumps all counters at once, so there is one pass (KGSL needs slot rotation).
// Build (host): Arm libGPUCounters (gh api repos/ARM-software/libGPUCounters/tarball) with the NDK cmake toolchain
// (HWCPIPE_WERROR=OFF), wwk.c with -DWWK_LIB -c, then clang++ -std=c++17 -fno-exceptions -fno-rtti wwm.cpp wwk_lib.o
// libhwcpipe.a libdevice.a -ldl -static-libstdc++ (-I hwcpipe/include backend/device/include backend/device/src).
#include <hwcpipe/counter_database.hpp>
#include <hwcpipe/gpu.hpp>
#include <hwcpipe/sampler.hpp>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <time.h>
#include <vector>

extern "C" void wwk_setup(const char *k, int mb, const char *bin, int na, char **av);
extern "C" void wwk_work(int n);
extern "C" double wwk_now(void);
extern "C" void wwk_checksum(void);

static double val(hwcpipe::sampler<> &s, hwcpipe_counter c) {
  hwcpipe::counter_sample v;
  if (s.get_counter_value(c, v)) return -1;
  return v.type == hwcpipe::counter_sample::type::uint64 ? (double)v.value.uint64 : v.value.float64;
}

int main(int argc, char **argv) {
  if (argc < 6 || std::string(argv[1]) != "run") { fprintf(stderr, "usage: wwm run K.cl N MB BIN [ARGS]\n"); return 2; }
  auto gpu = hwcpipe::gpu(0);
  if (!gpu) { fprintf(stderr, "FAIL mali: no GPU 0 (/dev/mali0)\n"); return 1; }
  int n = atoi(argv[3]);
  wwk_setup(argv[2], atoi(argv[4]), argv[5], argc - 6, argv + 6);
  wwk_work(1);  // warm: compile + first touch outside the windows
  double t0 = wwk_now(); wwk_work(n); double w = wwk_now() - t0;
  fprintf(stderr, "time_us\t%.0f\n", w * 1e6);
  if (w > 0.1 && !getenv("WWK_LONG")) { fprintf(stderr, "FAIL window over 100 ms (lower N or MB; WWK_LONG=1 overrides): %d\n", (int)(w * 1e3)); return 1; }
  auto db = hwcpipe::counter_database{};
  auto cfg = hwcpipe::sampler_config(gpu);
  std::vector<std::pair<hwcpipe_counter, std::string>> cs;
  hwcpipe::counter_metadata meta;
  for (hwcpipe_counter c : db.counters_for_gpu(gpu))
    if (!cfg.add_counter(c) && !db.describe_counter(c, meta)) cs.push_back({c, meta.name});
  auto s = hwcpipe::sampler<>(cfg);
  if (auto ec = s.start_sampling()) { fprintf(stderr, "FAIL mali sampling: %s\n", ec.message().c_str()); return 1; }
  struct timespec ts = {(time_t)w, (long)((w - (time_t)w) * 1e9)};
  s.sample_now(); nanosleep(&ts, nullptr); s.sample_now();  // idle window: same length as the kernel window
  std::vector<double> idle; for (auto &c : cs) idle.push_back(val(s, c.first));
  s.sample_now(); wwk_work(n); s.sample_now();                // kernel window
  for (size_t i = 0; i < cs.size(); i++) printf("%s\t%.6g\t%.6g\n", cs[i].second.c_str(), idle[i], val(s, cs[i].first));
  fprintf(stderr, "counters\t%zu\n", cs.size());
  wwk_checksum();
  return 0;
}
