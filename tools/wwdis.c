// wwdis PROGRAM.bin GPU_ID [OFF SIZE]: disassemble the Adreno shader code inside a Qualcomm OpenCL program binary
// (clGetProgramInfo CL_PROGRAM_BINARIES, saved by wwk as OUT/program.bin) with Mesa's ir3 decoder from the tinymesa
// wheel (libtinymesa.so, `pip install tinymesa`). Without OFF SIZE the code section is the first section-table entry
// (offset, bytes, count) with bytes = 8 x count (Adreno 640: alu 0x5c8/200/25, stream 0x5c8/112/14; ends in `end`).
// Build: cc -O2 tools/wwdis.c -L$TM -ltinymesa -Wl,-rpath,$TM -o build/wwdis
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void ir3_isa_disasm(void *bin, int sz, FILE *out, void *options);

int main(int argc, char **argv) {
  if (argc < 3) { fprintf(stderr, "usage: wwdis PROGRAM.bin GPU_ID [OFF SIZE]\n"); return 2; }
  FILE *f = fopen(argv[1], "rb"); if (!f) { fprintf(stderr, "FAIL open %s\n", argv[1]); return 1; }
  static uint8_t b[1 << 20]; size_t n = fread(b, 1, sizeof b, f); fclose(f);
  uint32_t off = 0, size = 0;
  if (argc > 4) { off = strtoul(argv[3], 0, 0); size = strtoul(argv[4], 0, 0); }
  else for (size_t p = 0x30; p + 12 <= n && p < 0x400; p += 4) {  // (offset, bytes, count): code = count 8-byte words
    uint32_t *w = (uint32_t *)(b + p);
    if (w[2] >= 2 && w[1] == w[2] * 8 && w[0] >= 0x30 && w[0] + w[1] <= n) { off = w[0]; size = w[1]; break; }
  }
  if (!size) { fprintf(stderr, "FAIL section: no code section (pass OFF SIZE)\n"); return 1; }
  uint8_t opt[256] = {0};
  *(uint32_t *)opt = strtoul(argv[2], 0, 0);  // gpu_id
  opt[4] = 1; *(uint32_t *)(opt + 8) = 5;      // show_errors, max_errors
  opt[12] = 1;                                 // branch_labels
  fprintf(stderr, "code\t0x%x\t%u bytes\t%u instructions\n", off, size, size / 8);
  ir3_isa_disasm(b + off, size, stdout, opt);
  return 0;
}
