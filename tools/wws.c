// wws: timed and sustained OpenCL runs for phones whose counters are closed (xiaomi Adreno 840). wwk's setup and
// kernel args (tools/wwk.c cl_setup), no KGSL fd, so a 60 s window is safe (the 100 ms guard protects counter slots).
//   wws K.cl SECS BATCH [wwk ARGS] [hint=high|normal|low] [duty=0.1..1] [dump=N]
// dump=N prints the first N floats of the last buffer on stderr (a semantics probe writes its answers there).
// duty=D sleeps after every batch so the GPU is busy a fraction D of the time (power against duty: the charger knee).
// Batches of BATCH enqueues, each timed by OpenCL events, until SECS passed (SECS 0 = one batch: the A/B timing run).
// stdout: `start_boot_ms T`, per ~1 s `boot_ms ops gpu_us_per_op` (a rise = throttling), then end_boot_ms, ops,
// gpu_us_per_op, wall_s; stderr: checksum (chk). boot_ms is CLOCK_BOOTTIME, the clock of the power monitor readings
// (tools/wwe.java), so energy samples cut to [start, end] belong to the kernel.
// hint= calls clSetPerfHintQCOM (cl_qcom_perf_hint: HIGH 0x40C3, NORMAL 0x40C4, LOW 0x40C5) on the queue's context.
// Build: NDK clang -O2 -I assets/adreno tools/wws.c -o build/wws -ldl
#define WWK_LIB
#include "wwk.c"

static double boot_ms(void) { struct timespec t; clock_gettime(CLOCK_BOOTTIME, &t); return t.tv_sec * 1e3 + t.tv_nsec * 1e-6; }
static double batch(int n) {  // GPU us of n enqueues (sum of END - START)
  P *ev = calloc(n, sizeof *ev); unsigned long long s, t; double sum = 0;
  for (int i = 0; i < n; i++) cRun(q_, k_, dims, NULL, gsz, lsz, 0, NULL, &ev[i]);
  cFin(q_);
  for (int i = 0; i < n; i++) { cEvt(ev[i], 0x1282, 8, &s, NULL); cEvt(ev[i], 0x1283, 8, &t, NULL); sum += (double)(t - s); cRel(ev[i]); }
  free(ev); return sum / 1e3;
}

int main(int argc, char **argv) {
  if (argc < 4) die("args: wws K.cl SECS BATCH [ARGS]", argc);
  double secs = atof(argv[2]), us = 0, lu = 0, duty = 1; int bn = atoi(argv[3]); long ops = 0, lo = 0;
  for (int i = 4; i < argc; i++) if (!strncmp(argv[i], "duty=", 5)) duty = atof(argv[i] + 5);
  cl_setup(argv[1], 1, NULL, argc - 4, argv + 4);
  for (int i = 4; i < argc; i++) if (!strncmp(argv[i], "hint=", 5)) {
    void *h = dlopen("libOpenCL.so", RTLD_NOW); if (!h) h = dlopen("/vendor/lib64/libOpenCL.so", RTLD_NOW);
    int (*qi)(P, uint32_t, size_t, void *, size_t *) = dlsym(h, "clGetCommandQueueInfo"); int (*ph)(P, uint32_t) = dlsym(h, "clSetPerfHintQCOM");
    if (!qi || !ph) die("dlsym clSetPerfHintQCOM", 0);
    P ctx = NULL; qi(q_, 0x1090, sizeof ctx, &ctx, NULL);  // CL_QUEUE_CONTEXT
    int e = ph(ctx, argv[i][5] == 'l' ? 0x40C5 : argv[i][5] == 'n' ? 0x40C4 : 0x40C3); if (e) die("perf hint", e);
  }
  work(1);  // warm: compile + first touch
  double t0 = now(), tl = t0; printf("start_boot_ms\t%.0f\n", boot_ms());
  do {
    double b0 = now(); us += batch(bn); ops += bn;
    if (duty < 1) usleep((useconds_t)((now() - b0) * (1 - duty) / duty * 1e6));
    if (now() - tl >= 1.0) { printf("%.0f\t%ld\t%.2f\n", boot_ms(), ops - lo, (us - lu) / (ops - lo)); lo = ops; lu = us; tl = now(); }
  } while (now() - t0 < secs);
  printf("end_boot_ms\t%.0f\nops\t%ld\ngpu_us_per_op\t%.2f\nwall_s\t%.3f\n", boot_ms(), ops, us / ops, now() - t0);
  wwk_checksum();
  for (int i = 4; i < argc; i++) if (!strncmp(argv[i], "dump=", 5) && lastb) {
    int n = atoi(argv[i] + 5); float *h = malloc(n * 4); cRd(q_, lastb, 1, 0, n * 4, h, 0, NULL, NULL);
    for (int j = 0; j < n; j++) fprintf(stderr, "dump\t%d\t%.9g\n", j, h[j]); free(h);
  }
  return 0;
}
