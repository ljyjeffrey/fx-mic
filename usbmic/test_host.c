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
static uint32_t h_ctrl, h_buf, h_sof; static uint32_t h_dpram[1024]; static int missed, bad_len;
// like TinyUSB: enable | interrupt per buffer | isochronous | buffer at 0x3c0 (values read from the mic)
static bool fake_open(uint8_t rh, const void *d) { (void)rh; opened_ep = ((const uint8_t *)d)[2]; h_ctrl = 0xa40003c0u; h_buf = 0; return true; }
static void fake_isr(void) { host_half ^= 1; fake_chain(0, host_out[host_half]); }
#define FW_DMA_ISR ((uintptr_t)&fake_isr)
#define FW_HALF (&host_half)
#define FW_OUTBUF ((uintptr_t)host_out)
#define FW_EDPT_OPEN ((uintptr_t)&fake_open)
#define EP_CTRL (&h_ctrl)
#define EP_BUF (&h_buf)
#define DPRAM ((uintptr_t)h_dpram)
#define USB_SOF (&h_sof)
#define RING ring
#include "usbmic.c"
#ifndef SECS
#define SECS 5
#endif
#define N (48000 * SECS)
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
  long blocks = 0; int fmin = 1 << 30, fmax = -(1 << 30);
  while (ng < N) {
    if (t_audio <= t_usb) { audio_isr(); blocks++; t_audio = blocks * 32 / 56250.0; continue; }
#ifndef PPM    // Mac's USB clock relative to the mic's audio clock, parts per million
#define PPM 0
#endif
    t_usb += 0.001 * (1.0 + PPM * 1e-6);
    if (ng >= 48000 * 4) { int fl = (int)(S->avg >> 8); if (fl < fmin) fmin = fl; if (fl > fmax) fmax = fl; }
    // host polls the endpoint once per frame: takes the packet if it is armed, else the frame is lost
    if (h_buf & 0x400u) { if ((h_buf & 0x3ffu) != 96 || !(h_buf & 0x8000u)) bad_len++;
      const int16_t *p = (const int16_t *)((uint8_t *)h_dpram + (h_ctrl & 0xffc0u)); for (int i = 0; i < 48; i++) got[ng++] = p[i]; h_buf &= ~0x8400u; }
    else missed++;
    h_sof = (h_sof + 1) & 0x7ff;
  }
  // continuity: each sample of a 1 kHz, amplitude ~16383 sine should follow from the previous one
  int maxjump = 0, crossings = 0;
  for (long i = 1; i < N; i++) { int j = abs(got[i] - got[i-1]); if (j > maxjump) maxjump = j; if (got[i-1] < 0 && got[i] >= 0) crossings++; }
  int peak = 0; for (long i = 0; i < N; i++) if (abs(got[i]) > peak) peak = abs(got[i]);
  printf("samples %ld, xfers %u, under %u, skip %u, lost frames %d, bad packets %d, endpoint irq bits off %d\n", ng, S->xfers, S->under, S->skip, missed, bad_len, !(h_ctrl & (3u << 28)));
  printf("1 kHz check: %d rising zero crossings in %d s (want ~%d), peak %d (want ~16383), max step %d (want ~2150)\n", crossings, SECS, 1000 * SECS, peak, maxjump);
  printf("clock offset %d ppm: smoothed fill after 4 s between %d and %d samples (target %d)\n", PPM, fmin, fmax, TARGET);
  bool hw_ok = missed == 0 && bad_len == 0 && !(h_ctrl & (3u << 28)) && abs((int)S->frames - (int)S->xfers) <= 1;
  // the rate loop must hold the fill near the target with no repeated or skipped packet, whatever the clocks do
  bool loop_ok = S->under == 0 && S->skip == 0 && fmin > TARGET - 40 && fmax < TARGET + 40;
  int want = (int)(1000.0 * SECS * (1.0 + PPM * 1e-6) + 0.5);
#if GAIN == 1
  bool ok = abs(crossings - want) <= 2 && peak > 16000 && peak < 16500 && maxjump < 2300 && loop_ok && hw_ok;
#else  // boosted sine must clip flat at full scale, never wrap around (a wrap jumps ~65000)
  bool ok = abs(crossings - want) <= 2 && peak == 32767 && maxjump < 2300 * GAIN && loop_ok && hw_ok;
#endif
  printf(ok ? "HOST TEST PASSED\n" : "HOST TEST FAILED\n");
  return !ok;
}
