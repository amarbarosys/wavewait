// wwp: start the vendor GPU counter producer for Perfetto (gpu.counters), as AGI's cmd/launch_producer does:
// dlopen libgpudataproducer.so, call start(), which blocks while the producer serves. Run it under `timeout`.
#include <dlfcn.h>
#include <stdio.h>

int main(void) {
  void *h = dlopen("libgpudataproducer.so", RTLD_GLOBAL | RTLD_NOW);
  if (!h) { fprintf(stderr, "FAIL dlopen: %s\n", dlerror()); return 1; }
  void (*start)(void) = (void (*)(void))dlsym(h, "start");
  if (!start) { fprintf(stderr, "FAIL dlsym start: %s\n", dlerror()); return 1; }
  start();
  return 0;
}
