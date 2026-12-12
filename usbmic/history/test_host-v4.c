// Host test for usbmic.c: fake effect chain (1 kHz sine at 56250 Hz) and fake TinyUSB, 5 simulated seconds.
#include <stdio.h>
#include <stdint.h>
#include <stdbool.h>
#include <math.h>
#include <stdlib.h>
#define HOST
static int16_t ring[48 * 64];
static double ph; static int opened_ep = -1;
static int32_t host_out[2][64]; static uint32_t host_half;
static void fake_chain(int32_t *in, int32_t *out) {
  (void)in;
  for (int i = 0; i < 32; i++) { int32_t v = (int32_t)(0.5 * 2147483647.0 * sin(ph)); out[2*i] = v; out[2*i+1] = v; ph += 2 * M_PI * 1000.0 / 56250.0; }
}
static int16_t *xbuf; static int xlen, pending, rejected;
static bool fake_open(uint8_t rh, const void *d) { (void)rh; opened_ep = ((const uint8_t *)d)[2]; return true; }
static bool fake_xfer(uint8_t rh, uint8_t ep, void *b, uint16_t n) { (void)rh; (void)ep; if (pending) { rejected++; return false; } xbuf = b; xlen = n; pending = 1; return true; }
static void fake_isr(void) { host_half ^= 1; fake_chain(0, host_out[host_half]); }
#define FW_DMA_ISR ((uintptr_t)&fake_isr)
#define FW_HALF (&host_half)
#define FW_OUTBUF ((uintptr_t)host_out)
#define FW_EDPT_OPEN ((uintptr_t)&fake_open)
#define FW_EDPT_XFER ((uintptr_t)&fake_xfer)
#define RING ring
#include "usbmic.c"
#define N (48000 * 5)
static int16_t got[N + 1000]; static long ng;
int main(int argc, char **argv) {
  // descriptor from build.py, starting at the audio control interface (after the IAD)
  unsigned char d[256]; int dl = 0; FILE *f = fopen(argv[1], "rb"); dl = fread(d, 1, sizeof d, f); fclose(f);
  uint16_t used = d_open(0, d, dl);
  printf("open claimed %u of %d bytes, endpoint %#x\n", used, dl, opened_ep);
  if (used != dl || opened_ep != 0x84) return 1;
  for (int k = 0; k < 40; k++) audio_isr();           // audio runs before the Mac selects the stream
  uint8_t set_itf[8] = {0x01, 0x0B, 1, 0, 4, 0, 0, 0};
  d_control(0, 1, set_itf);
  double t_audio = 0, t_usb = 0;                        // seconds; USB finishes one 10 ms transfer per 10 ms
  long blocks = 0;
  while (ng < N) {
    if (t_audio <= t_usb) { audio_isr(); blocks++; t_audio = blocks * 32 / 56250.0; continue; }
    t_usb += 0.001;
#ifdef JITTER  // every 97th frame the callback comes 3 ms late (Python busy): those frames are lost
    if (S->xfers % 97 == 96) t_usb += 0.003;
#endif
    if (pending) { for (int i = 0; i < xlen / 2; i++) got[ng++] = xbuf[i]; pending = 0; d_xfer(0, 0x84, 0, xlen); }
  }
  // continuity: each sample of a 1 kHz, amplitude ~16383 sine should follow from the previous one
  int maxjump = 0, crossings = 0;
  for (long i = 1; i < N; i++) { int j = abs(got[i] - got[i-1]); if (j > maxjump) maxjump = j; if (got[i-1] < 0 && got[i] >= 0) crossings++; }
  int peak = 0; for (long i = 0; i < N; i++) if (abs(got[i]) > peak) peak = abs(got[i]);
  printf("samples %ld, xfers %u, under %u, skip %u, rejected %d\n", ng, S->xfers, S->under, S->skip, rejected);
  printf("1 kHz check: %d rising zero crossings in 5 s (want ~5000), peak %d (want ~16383), max step %d (want ~2150)\n", crossings, peak, maxjump);
#ifdef JITTER  // late callbacks: must catch up by skipping, never underrun or double-submit
  bool ok = S->skip > 0 && S->skip < 30 && S->under == 0 && rejected == 0 && ng == N;
#elif GAIN == 1
  bool ok = abs(crossings - 5000) <= 2 && peak > 16000 && peak < 16500 && maxjump < 2300 && S->under == 0 && rejected == 0;
#else  // boosted sine must clip flat at full scale, never wrap around (a wrap jumps ~65000)
  bool ok = abs(crossings - 5000) <= 2 && peak == 32767 && maxjump < 2300 * GAIN && S->under == 0 && rejected == 0;
#endif
  printf(ok ? "HOST TEST PASSED\n" : "HOST TEST FAILED\n");
  return !ok;
}
