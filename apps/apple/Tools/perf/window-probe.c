// Waits for <pid> to show an on-screen window taller than 200 pt (or lists them with --list).
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

typedef struct {
  long id;
  double x, y, width, height;
} Window;

static double number(CFDictionaryRef dict, CFStringRef key) {
  double value = 0;
  CFNumberRef ref = CFDictionaryGetValue(dict, key);
  if (ref) CFNumberGetValue(ref, kCFNumberDoubleType, &value);
  return value;
}

static int windows(int pid, Window *out, int cap) {
  CFArrayRef all = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
  int n = 0;
  for (CFIndex i = 0; all && i < CFArrayGetCount(all) && n < cap; i++) {
    CFDictionaryRef info = CFArrayGetValueAtIndex(all, i);
    if ((int)number(info, kCGWindowOwnerPID) != pid || number(info, kCGWindowLayer) != 0) continue;
    CGRect b = CGRectZero;
    CFDictionaryRef rect = CFDictionaryGetValue(info, kCGWindowBounds);
    if (rect) CGRectMakeWithDictionaryRepresentation(rect, &b);
    out[n++] = (Window){(long)number(info, kCGWindowNumber), b.origin.x, b.origin.y, b.size.width,
                        b.size.height};
  }
  if (all) CFRelease(all);
  return n;
}

static int larger_first(const void *l, const void *r) {
  double a = ((const Window *)l)->width * ((const Window *)l)->height;
  double b = ((const Window *)r)->width * ((const Window *)r)->height;
  return (a < b) - (a > b);
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: window-probe <pid> [--list]\n");
    return 2;
  }
  int pid = atoi(argv[1]);
  Window found[64];
  if (argc > 2 && strcmp(argv[2], "--list") == 0) {
    int n = windows(pid, found, 64);
    qsort(found, n, sizeof(Window), larger_first);
    for (int i = 0; i < n; i++) {
      printf("%ld %.0f %.0f %.0f %.0f\n", found[i].id, found[i].x, found[i].y, found[i].width,
             found[i].height);
    }
    return 0;
  }
  for (int attempt = 0; attempt < 12000; attempt++) {
    for (int i = 0, n = windows(pid, found, 64); i < n; i++) {
      if (found[i].height > 200) {
        struct timeval now;
        gettimeofday(&now, NULL);
        printf("%.0f\n", now.tv_sec * 1000.0 + now.tv_usec / 1000.0);
        return 0;
      }
    }
    usleep(5000);
  }
  return 1;
}
