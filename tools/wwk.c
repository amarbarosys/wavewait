// wwk: Adreno GPU counter probe for wavewait phone (runs on the phone, no root).
// wwk query                       -> every KGSL perfcounter group: id name slots countables
// wwk run K.cl N MB BIN LIST [ARGS] -> stdout TSV: group countable pass idle_delta run_delta (ARGS: see cl_setup)
//   LIST: lines "kgsl_group_id countable" (scripts/ww-phone makes it from Mesa's register XML)
//   kernel signature: __kernel void k(__global float *a, int n); global size = MB*2^18 floats.
//   Every countable of every group is read: passes reserve as many as the group allows, rotate.
//   idle_delta = an equal window with no kernel (display noise); run_delta = N enqueues + finish.
// ioctls + structs: tinygrad's vendored msm_kgsl.h (build with -I to its dir, see scripts/ww-phone).
#include <dlfcn.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>
#include "msm_kgsl.h"

#define NG 64
#define MR 512
typedef struct kgsl_perfcounter_read_group RG;
static int fd;
static unsigned int *cnt[NG], ncnt[NG], slots[NG];
static void gname(int g, char *o) { sprintf(o, "%d", g); }  // KGSL group id; names on the host (scripts/ww-phone-list)

static void query(void) {
  for (int g = 0; g < NG; g++) {
    // QUERY gives the slot count and the countables IN USE (0xFFFFFFFF = free slot), never the valid list:
    // that comes from Mesa's aNxx_perfcntrs.xml through the list file (wwk run ... LIST).
    struct kgsl_perfcounter_query q = {.groupid = g};
    if (ioctl(fd, IOCTL_KGSL_PERFCOUNTER_QUERY, &q) || !q.max_counters) continue;
    slots[g] = q.max_counters; cnt[g] = calloc(256, sizeof *cnt[g]);
  }
}

// OpenCL through dlopen: the vendor lib has no NDK stub.
typedef void *P;
static int (*cGetPlat)(uint32_t, P *, uint32_t *); static int (*cGetDev)(P, uint64_t, uint32_t, P *, uint32_t *);
static P (*cCtx)(P, uint32_t, P *, P, P, int *); static P (*cQ)(P, P, uint64_t, int *);
static P (*cProg)(P, uint32_t, const char **, P, int *); static int (*cBuild)(P, uint32_t, P *, const char *, P, P);
static P (*cKern)(P, const char *, int *); static P (*cBuf)(P, uint64_t, size_t, P, int *);
static int (*cArg)(P, uint32_t, size_t, const void *); static int (*cRun)(P, P, uint32_t, P, size_t *, P, uint32_t, P, P);
static int (*cFin)(P); static int (*cInfo)(P, uint32_t, size_t, void *, size_t *);
static int (*cLog)(P, P, uint32_t, size_t, void *, size_t *);
static int (*cWr)(P, P, uint32_t, size_t, size_t, const void *, uint32_t, P, P);
static int (*cRd)(P, P, uint32_t, size_t, size_t, void *, uint32_t, P, P);
static int (*cEvt)(P, uint32_t, size_t, void *, size_t *); static int (*cRel)(P);  // OpenCL event profiling
static P (*cImg)(P, uint64_t, const void *, const void *, P, int *);  // clCreateImage: image1d_buffer args
typedef struct { uint32_t type; size_t w, h, d, arr, rp, sp; uint32_t mips, samples; P buf; } ImgDesc;  // cl_image_desc
static P lastb; static size_t lastn; static int chk;  // chk: fill buffers with fixed bytes, print a checksum of the last
static P q_, k_; static size_t gsz[2] = {0, 1}; static uint32_t dims = 1;

static void die(const char *s, int e) { fprintf(stderr, "FAIL %s: %d\n", s, e); exit(1); }
static size_t lsz[2] = {64, 1};  // NULL local size let the Adreno 640 driver pick a tiny group: 0.68 s for 33M FMA
// Kernel args after LIST, in order: buf:MB (zeroed global buffer; chk: byte 0 raw bytes, later ones floats), bufh:MB (fp16
// buffer; chk: halves 0..0.12), img:MB:r32ui|rgba32ui|rgba32f|rgba16f (image1d_buffer over a buf:MB, same fill), f32:V, i32:V,
// u64:V, local:BYTES; options k=NAME g=GLOBAL[,Y] l=LOCAL[,Y] (2D when Y given) chk info sus=SECONDS warm=SECONDS hint=high|normal|low.
// None given = the probe signature k(__global float *a, int n) with a = MB buffer, n = MB*2^18 = global size.
static void cl_setup(const char *path, int mb, const char *bin, int na, char **av) {
  void *h = dlopen("libOpenCL.so", RTLD_NOW); if (!h) h = dlopen("/vendor/lib64/libOpenCL.so", RTLD_NOW);
  if (!h) die("dlopen libOpenCL", 0);
#define S(v, n) *(void **)&v = dlsym(h, n); if (!v) die("dlsym " n, 0)
  S(cGetPlat, "clGetPlatformIDs"); S(cGetDev, "clGetDeviceIDs"); S(cCtx, "clCreateContext");
  S(cQ, "clCreateCommandQueue"); S(cProg, "clCreateProgramWithSource"); S(cBuild, "clBuildProgram");
  S(cKern, "clCreateKernel"); S(cBuf, "clCreateBuffer"); S(cArg, "clSetKernelArg");
  S(cRun, "clEnqueueNDRangeKernel"); S(cFin, "clFinish"); S(cInfo, "clGetProgramInfo"); S(cLog, "clGetProgramBuildInfo");
  S(cWr, "clEnqueueWriteBuffer"); S(cRd, "clEnqueueReadBuffer");
  S(cEvt, "clGetEventProfilingInfo"); S(cRel, "clReleaseEvent"); S(cImg, "clCreateImage");
  P plat, dev; int e = 0;
  cGetPlat(1, &plat, NULL); if ((e = cGetDev(plat, 4, 1, &dev, NULL))) die("device", e);
  for (int i = 0; i < na; i++) if (!strcmp(av[i], "info")) {  // device strings on stderr: version, C version, driver, extensions
    int (*cDev)(P, uint32_t, size_t, void *, size_t *); S(cDev, "clGetDeviceInfo"); static char b[1 << 14];
    const uint32_t id[] = {0x102B, 0x102F, 0x103D, 0x102D, 0x1030}; const char *nm[] = {"name", "version", "c_version", "driver", "extensions"};
    for (int j = 0; j < 5; j++) { b[0] = 0; cDev(dev, id[j], sizeof b, b, NULL); fprintf(stderr, "cl_%s\t%s\n", nm[j], b); }
  }
  intptr_t props[3] = {0x40C2, 0, 0};  // hint=high|normal|low: cl_qcom_perf_hint (CL_CONTEXT_PERF_HINT_QCOM, HIGH 0x40C3 NORMAL 0x40C4 LOW 0x40C5)
  for (int i = 0; i < na; i++) if (!strncmp(av[i], "hint=", 5)) props[1] = av[i][5] == 'h' ? 0x40C3 : av[i][5] == 'n' ? 0x40C4 : 0x40C5;
  P ctx = cCtx(props[1] ? (P)props : NULL, 1, &dev, NULL, NULL, &e); if (e) die("context", e);
  q_ = cQ(ctx, dev, 2, &e); if (e) die("queue", e);  // CL_QUEUE_PROFILING_ENABLE: GPU start/end per kernel
  FILE *f = fopen(path, "rb"); if (!f) die("open kernel", 0);
  static char src[1 << 20]; size_t sl = fread(src, 1, sizeof src - 1, f); src[sl] = 0; fclose(f);  // 64 KB cut a 70 KB kernel
  if (sl == sizeof src - 1) die("kernel source over 1 MB", (int)sl);
  const char *s = src; P pr = cProg(ctx, 1, &s, NULL, &e); if (e) die("program", e);
  static char opts[512] = "";  // o=-cl-std=CL3.0,-cl-mad-enable: build options, commas for spaces (llama.cpp: CL3.0 + fast math)
  for (int i = 0; i < na; i++) if (!strncmp(av[i], "o=", 2)) { snprintf(opts, sizeof opts, "%s", av[i] + 2); for (char *c = opts; *c; c++) if (*c == ',') *c = ' '; }
  if ((e = cBuild(pr, 1, &dev, opts, NULL, NULL))) {
    static char log[1 << 14]; cLog(pr, dev, 0x1183, sizeof log, log, NULL); fprintf(stderr, "%s\n", log); die("build", e);
  }
  if (bin) {  // CL_PROGRAM_BINARY_SIZES 0x1165, CL_PROGRAM_BINARIES 0x1166
    size_t n = 0; cInfo(pr, 0x1165, sizeof n, &n, NULL); unsigned char *b = malloc(n); cInfo(pr, 0x1166, sizeof b, &b, NULL);
    FILE *o = fopen(bin, "wb"); if (o) { fwrite(b, 1, n, o); fclose(o); }
  }
  const char *kn = "k"; gsz[0] = (size_t)mb << 18; char *y;
  for (int i = 0; i < na; i++) {
    if (!strncmp(av[i], "k=", 2)) kn = av[i] + 2;
    else if (!strncmp(av[i], "g=", 2)) { gsz[0] = strtoull(av[i] + 2, &y, 0); if (*y == ',') { gsz[1] = strtoull(y + 1, 0, 0); dims = 2; } }
    else if (!strncmp(av[i], "l=", 2)) { lsz[0] = strtoull(av[i] + 2, &y, 0); if (*y == ',') lsz[1] = strtoull(y + 1, 0, 0); }
    else if (!strcmp(av[i], "chk")) chk = 1;
  }
  k_ = cKern(pr, kn, &e); if (e) die("kernel name", e);
  int ai = 0;
  for (int i = 0; i < na; i++) {
    char *v = strchr(av[i], ':'); if (!v || av[i][1] == '=') continue; v++;
    if (!strncmp(av[i], "buf:", 4) || !strncmp(av[i], "bufh:", 5) || !strncmp(av[i], "img:", 4)) {
      size_t bn = (size_t)(atof(v) * (1 << 20)); P b = cBuf(ctx, 1, bn, NULL, &e); if (e) die("buffer", e);
      if (chk) {  // bytes 0..63 -> small floats and in-range nibbles: same input for every kernel version
        unsigned char *h = malloc(bn); for (size_t j = 0; j < bn; j++) h[j] = (j * 2654435761u >> 13) & 63;
        if (!strncmp(av[i], "bufh:", 5)) for (size_t j = 0; j + 2 <= bn; j += 2) *(_Float16 *)(h + j) = (_Float16)((float)h[j] / 512.0f);  // fp16 scales 0..0.12
        else if (ai) for (size_t j = 0; j + 4 <= bn; j += 4) *(float *)(h + j) = (float)h[j] / 64.0f - 0.5f;
        cWr(q_, b, 1, 0, bn, h, 0, NULL, NULL); free(h);
      }
      lastb = b; lastn = bn;
      if (!strncmp(av[i], "img:", 4)) {  // CL_R/CL_RGBA x CL_UNSIGNED_INT32/CL_FLOAT/CL_HALF_FLOAT, CL_MEM_OBJECT_IMAGE1D_BUFFER
        char *f = strchr(v, ':'); if (!f) die("img:MB:FMT", i); f++;
        int ui = !strcmp(f, "r32ui") || !strcmp(f, "rgba32ui");
        uint32_t fmt[2] = {!strcmp(f, "r32ui") ? 0x10B0 : 0x10B5, ui ? 0x10DC : !strcmp(f, "rgba16f") ? 0x10DD : 0x10DE};
        size_t px = !strcmp(f, "r32ui") ? 4 : !strcmp(f, "rgba16f") ? 8 : 16;
        ImgDesc d = {.type = 0x10F6, .w = bn / px, .buf = b}; b = cImg(ctx, 4, fmt, &d, NULL, &e); if (e) die("image", e);  // CL_MEM_READ_ONLY
      }
      e = cArg(k_, ai++, sizeof b, &b);
    } else if (!strncmp(av[i], "f32:", 4)) { float x = atof(v); e = cArg(k_, ai++, 4, &x); }
    else if (!strncmp(av[i], "i32:", 4)) { int x = atoi(v); e = cArg(k_, ai++, 4, &x); }
    else if (!strncmp(av[i], "u64:", 4)) { unsigned long long x = strtoull(v, 0, 0); e = cArg(k_, ai++, 8, &x); }
    else if (!strncmp(av[i], "local:", 6)) e = cArg(k_, ai++, strtoull(v, 0, 0), NULL);
    else die("arg kind (buf: bufh: img: f32: i32: u64: local:)", i);
    if (e) die("set arg", ai - 1);
  }
  if (!ai) {
    int n = (int)gsz[0]; P buf = cBuf(ctx, 1, gsz[0] * 4, NULL, &e); if (e) die("buffer", e);
    cArg(k_, 0, sizeof buf, &buf); cArg(k_, 1, sizeof n, &n);
  }
  for (int d = 0; d < 2; d++) gsz[d] = (gsz[d] + lsz[d] - 1) / lsz[d] * lsz[d];  // OpenCL 1.2: global a multiple of local
}
// GPU-measured time of n enqueues (no counters needed: works on phones whose counters are closed).
// prints gpu_us = sum of kernel END-START, gpu_span_us = first START to last END (adds launch gaps)
static void work_timed(int n) {
  P *ev = calloc(n, sizeof *ev);
  for (int i = 0; i < n; i++) cRun(q_, k_, dims, NULL, gsz, lsz, 0, NULL, &ev[i]);
  cFin(q_);
  unsigned long long s, t, s0 = 0, tn = 0; double sum = 0;
  for (int i = 0; i < n; i++) {
    cEvt(ev[i], 0x1282, 8, &s, NULL); cEvt(ev[i], 0x1283, 8, &t, NULL);  // CL_PROFILING_COMMAND_START / END, ns
    sum += (double)(t - s); if (!i) s0 = s; if (i == n - 1) tn = t; cRel(ev[i]);
  }
  fprintf(stderr, "gpu_us\t%.1f\ngpu_span_us\t%.1f\n", sum / 1e3, (double)(tn - s0) / 1e3); free(ev);
}
static void work(int n) { for (int i = 0; i < n; i++) cRun(q_, k_, dims, NULL, gsz, lsz, 0, NULL, NULL); cFin(q_); }

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static void readv(RG *r, int n) {
  for (int i = 0; i < n; i += 64) {  // KGSL rejects a large batch with EINVAL (120 failed on Adreno 640)
    struct kgsl_perfcounter_read rd = {.reads = r + i, .count = n - i < 64 ? n - i : 64};
    if (ioctl(fd, IOCTL_KGSL_PERFCOUNTER_READ, &rd)) { perror("read"); die("read", n); }
  }
}

#ifdef WWK_LIB  // tools/wwm.cpp (Mali) reuses the OpenCL setup and the enqueue loop
void wwk_setup(const char *k, int mb, const char *bin, int na, char **av) { cl_setup(k, mb, bin, na, av); }
void wwk_work(int n) { work(n); }
double wwk_now(void) { return now(); }
void wwk_checksum(void) {  // same as wwk run ... chk: sum and sum of squares of the last buffer
  if (!chk || !lastb) return;
  float *h = malloc(lastn); cRd(q_, lastb, 1, 0, lastn, h, 0, NULL, NULL); double s = 0, s2 = 0;
  for (size_t j = 0; j < lastn / 4; j++) { s += h[j]; s2 += (double)h[j] * h[j]; }
  uint32_t fh = 2166136261u; for (size_t j = 0; j < lastn; j++) fh = (fh ^ ((unsigned char *)h)[j]) * 16777619u;  // FNV-1a: byte identity
    fprintf(stderr, "checksum\t%.6g\t%.6g\nhash\t%08x\n", s, s2, fh); free(h);
}
#else
int main(int argc, char **argv) {
  if (argc < 2) { fprintf(stderr, "usage: wwk query | wwk run K.cl N MB [bin]\n"); return 2; }
  if ((fd = open("/dev/kgsl-3d0", O_RDWR)) < 0) die("open /dev/kgsl-3d0", 0);
  query();
  char nm[16];
  if (!strcmp(argv[1], "query")) {
    for (int g = 0; g < NG; g++) if (slots[g]) { gname(g, nm); printf("%d\t%s\t%u\n", g, nm, slots[g]); }
    return 0;
  }
  if (argc < 5) die("args", argc);
  if (argc < 7) die("args: run K.cl N MB BIN LIST", argc);
  FILE *lf = fopen(argv[6], "r"); unsigned int lg, lc; if (!lf) die("open list", 0);
  while (fscanf(lf, "%u %u%*[^\n]", &lg, &lc) == 2) if (lg < NG && slots[lg] && ncnt[lg] < 256) cnt[lg][ncnt[lg]++] = lc;
  fclose(lf);
  int n = atoi(argv[3]); cl_setup(argv[2], atoi(argv[4]), argv[5], argc - 7, argv + 7);
  work(1);  // warm: compile + first touch outside the windows
  for (int i = 7; i < argc; i++) if (!strncmp(argv[i], "warm=", 5))  // warm=S: S seconds of batches before the timed window (GPU clocks idle right after the build)
    for (double S = atof(argv[i] + 5), s0 = now(); now() - s0 < S;) work(n);
  for (int i = 7; i < argc; i++) if (!strncmp(argv[i], "sus=", 4)) {  // sus=S: S seconds of N-enqueue batches, runs/s per second on stderr; no counter is reserved
    double S = atof(argv[i] + 4), s0 = now(), s1 = s0, t; long ops = 0, tot = 0; int sec = 0;
    while (now() - s0 < S) {
      work(n); ops += n; tot += n;
      if ((t = now()) - s1 >= 1.0) { fprintf(stderr, "sus\t%d\t%.1f\n", sec++, ops / (t - s1)); ops = 0; s1 = t; }
    }
    fprintf(stderr, "sus_total\t%ld\t%.3f\n", tot, now() - s0); return 0;
  }
  double t0 = now(); work(n); double tw = now() - t0; fprintf(stderr, "time_us\t%.0f\n", tw * 1e6);
  work_timed(n);  // same n again, timed by the GPU itself
  if (tw > 0.1 && !getenv("WWK_LONG")) die("window over 100 ms (lower N or MB; WWK_LONG=1 overrides)", (int)(tw * 1e3));
  static RG a[MR], b[MR], c[MR], z[MR];
  unsigned int next[NG] = {0}; int pass = 0, left = 1;
  while (left) {
    int m = 0; left = 0;
    for (int g = 0; g < NG; g++) {
      if (g == 0 || g == 1 || g == 12 || g == 27) continue;  // CP RBBM PWR ALWAYSON: driver-owned; taking them hung an Adreno 640
      for (unsigned int got = 0; next[g] < ncnt[g] && m < MR && got < slots[g]; next[g]++) {
        struct kgsl_perfcounter_get pg = {.groupid = g, .countable = cnt[g][next[g]]};
        if (ioctl(fd, IOCTL_KGSL_PERFCOUNTER_GET, &pg)) continue;  // driver-reserved or not countable: skipped
        a[m].groupid = g; a[m].countable = pg.countable; m++; got++;
      }
      if (next[g] < ncnt[g]) left = 1;
    }
    int k = 0;  // a group the driver will not read back (EPERM) fails the whole batch: keep only readable ones
    for (int i = 0; i < m; i++) {
      RG t = a[i]; struct kgsl_perfcounter_read rd = {.reads = &t, .count = 1};
      if (!ioctl(fd, IOCTL_KGSL_PERFCOUNTER_READ, &rd)) { a[k++] = a[i]; continue; }
      gname(a[i].groupid, nm); fprintf(stderr, "unreadable\t%s\t%u\n", nm, a[i].countable);
      struct kgsl_perfcounter_put pp = {.groupid = a[i].groupid, .countable = a[i].countable};
      ioctl(fd, IOCTL_KGSL_PERFCOUNTER_PUT, &pp);
    }
    m = k;
    if (!m) { if (left) continue; break; }
    memcpy(b, a, m * sizeof *a); memcpy(c, a, m * sizeof *a); memcpy(z, a, m * sizeof *a);
    double w0 = now(); readv(z, m); work(n); double w = now() - w0; readv(b, m);
    readv(a, m); struct timespec ts = {(time_t)w, (long)((w - (time_t)w) * 1e9)}; nanosleep(&ts, NULL); readv(c, m);
    for (int i = 0; i < m; i++) {
      gname(a[i].groupid, nm);
      printf("%s\t%u\t%d\t%llu\t%llu\n", nm, a[i].countable, pass,
             (unsigned long long)(c[i].value - a[i].value), (unsigned long long)(b[i].value - z[i].value));
    }
    for (int i = 0; i < m; i++) {
      struct kgsl_perfcounter_put pp = {.groupid = a[i].groupid, .countable = a[i].countable};
      ioctl(fd, IOCTL_KGSL_PERFCOUNTER_PUT, &pp);
    }
    pass++;
  }
  fprintf(stderr, "passes\t%d\n", pass);
  if (chk && lastb) {
    float *h = malloc(lastn); cRd(q_, lastb, 1, 0, lastn, h, 0, NULL, NULL); double s = 0, s2 = 0;
    for (size_t j = 0; j < lastn / 4; j++) { s += h[j]; s2 += (double)h[j] * h[j]; }
    uint32_t fh = 2166136261u; for (size_t j = 0; j < lastn; j++) fh = (fh ^ ((unsigned char *)h)[j]) * 16777619u;  // FNV-1a: byte identity
    fprintf(stderr, "checksum\t%.6g\t%.6g\nhash\t%08x\n", s, s2, fh); free(h);
  }
  return 0;
}
#endif
