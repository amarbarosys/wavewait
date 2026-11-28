// wwv: list the GPU counters an app may read through VK_KHR_performance_query (no root, read-only: nothing acquired).
// Prints: extension present?, then per queue family "uuid-prefix unit storage name | category | description".
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <vulkan/vulkan.h>

int main(void) {
  VkApplicationInfo ai = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_1};
  VkInstanceCreateInfo ici = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &ai};
  VkInstance inst; if (vkCreateInstance(&ici, NULL, &inst)) { fprintf(stderr, "FAIL instance\n"); return 1; }
  uint32_t n = 1; VkPhysicalDevice pd; vkEnumeratePhysicalDevices(inst, &n, &pd);
  if (!n) { fprintf(stderr, "FAIL no device\n"); return 1; }
  VkPhysicalDeviceProperties p; vkGetPhysicalDeviceProperties(pd, &p);
  printf("device\t%s\tdriver\t%u\n", p.deviceName, p.driverVersion);
  uint32_t ne = 0; vkEnumerateDeviceExtensionProperties(pd, NULL, &ne, NULL);
  VkExtensionProperties *ex = calloc(ne, sizeof *ex); vkEnumerateDeviceExtensionProperties(pd, NULL, &ne, ex);
  int has = 0; for (uint32_t i = 0; i < ne; i++) if (!strcmp(ex[i].extensionName, "VK_KHR_performance_query")) has = 1;
  printf("VK_KHR_performance_query\t%s\n", has ? "yes" : "no");
  if (!has) return 0;
  PFN_vkEnumeratePhysicalDeviceQueueFamilyPerformanceQueryCountersKHR en = (void *)vkGetInstanceProcAddr(
      inst, "vkEnumeratePhysicalDeviceQueueFamilyPerformanceQueryCountersKHR");
  if (!en) { fprintf(stderr, "FAIL proc\n"); return 1; }
  uint32_t nq = 0; vkGetPhysicalDeviceQueueFamilyProperties(pd, &nq, NULL);
  for (uint32_t q = 0; q < nq; q++) {
    uint32_t nc = 0; en(pd, q, &nc, NULL, NULL);
    VkPerformanceCounterKHR *c = calloc(nc, sizeof *c); VkPerformanceCounterDescriptionKHR *d = calloc(nc, sizeof *d);
    for (uint32_t i = 0; i < nc; i++) { c[i].sType = VK_STRUCTURE_TYPE_PERFORMANCE_COUNTER_KHR; d[i].sType = VK_STRUCTURE_TYPE_PERFORMANCE_COUNTER_DESCRIPTION_KHR; }
    en(pd, q, &nc, c, d);
    printf("queue\t%u\tcounters\t%u\n", q, nc);
    for (uint32_t i = 0; i < nc; i++) printf("%u\t%u\t%u\t%s | %s | %s\n", q, c[i].unit, c[i].storage, d[i].name, d[i].category, d[i].description);
  }
  return 0;
}
