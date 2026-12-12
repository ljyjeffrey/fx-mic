// USB microphone add-on for TE EP-2350 firmware 1.0.9 (RP2350, MicroPython 1.26, TinyUSB).
// Runs from free flash at 0x100C0000. No relocations: firmware functions and RAM are fixed addresses.
#include <stdint.h>
#include <stdbool.h>

#ifndef HOST  // the host test (test_host.c) supplies its own
// Firmware 1.0.9 addresses (thumb bit set on functions)
// The audio DMA handler and effect chain run from a RAM copy (crt0 copies flash 0x100b06dc.. to 0x20000110..),
// so they are hooked where the handler is registered (an absolute pointer), never by patching their code.
#define FW_DMA_ISR    0x20000215   // TE's audio DMA_IRQ_3 handler (RAM): runs the effect chain on one block
#define FW_HALF       ((volatile uint32_t *)0x200498a8)  // which half of the out buffer that block went to
#define FW_OUTBUF     0x20008c00u  // 2 halves x 32 stereo int32 frames (256 bytes each)
#define FW_EDPT_OPEN  0x10033db1   // bool usbd_edpt_open(rhport, const tusb_desc_endpoint_t*)
// RP2350 USB controller, endpoint 4 IN (our 0x84): control and buffer-control registers, packet memory
#define EP_CTRL       ((volatile uint32_t *)0x50100020)
#define EP_BUF        ((volatile uint32_t *)0x501000a0)
#define DPRAM         0x50100000u
#define USB_SOF       ((volatile uint32_t *)0x50110048)   // SOF_RD: current USB frame number (11 bits)

// 8 KB taken from the top of the MicroPython heap (heap end patched 0x2007f000 -> 0x2007d000)
#ifndef RING_ADDR
#define RING_ADDR 0x2007d000
#endif
#define RING   ((int16_t *)RING_ADDR)
#endif
// Packets are queued straight into the endpoint's hardware buffer from the audio interrupt (every 0.57 ms),
// one 96-byte packet per 1 ms frame. TinyUSB only opens the endpoint. Why: its multi-packet iso transfers are
// broken here (writes buffer 2 at +64, the RP2350 reads iso buffer 2 at +128: v2 lost 1/3 of the audio), and
// re-arming from its completion callback (v4) ran from MicroPython's scheduler, often >1 ms late: 11% lost.
#define CH     48                   // samples per USB transfer = one 1 ms packet at 48 kHz (96 bytes)
#define NCH    64                   // chunks in the ring (64 ms)
#define STEP   76800u               // 56250 Hz / 48000 Hz in Q16 (exactly 75/64)
// The Mac takes exactly 48 samples per USB frame, on its clock; the mic makes them on its own clock
// (measured 2026-12-11: about 50 ppm slower, which ran the ring dry after ~2.5 minutes). So the resampling
// ratio follows the ring's fill level: 2 units of STEP (26 ppm) per sample of error, settling in about 1 s.
#define TARGET 96                   // samples left in the ring after a packet is taken (2 ms)
#define STEP_MAX 768                // largest correction: 1 %
_Static_assert(CH * NCH * 2 <= 0x1800, "ring must end below the interrupt code at 0x2007e800");
// RAM layout (fixed by words outside our flash sector, the same as v4 so that only sector 0xC0000 differs):
//   0x2007d000 ring, 0x2007e800 stage 2 (capture + USB pump, copied from 0x100C0A00 by install()),
//   0x2007ee00 state, 0x2007ee40-0x2007ef60 stage 1 (copied from 0x100C0600 by crt0 at every boot).
#define RAM2_ADDR  0x2007e800u
#define RAM2_SRC   0x100C0A00u
#define RAM2_WORDS (0x600 / 4)
#define RAM2_FLAG  ((volatile uint32_t *)0x2007ef5c)   // last word of stage 1's region: 0 after every boot
#ifndef GAIN
#define GAIN   6                    // TE's normal chain runs ~18 dB below full scale (passthrough is louder)
#endif
#define MAGIC  0x55534235u          // "USB5": new value per build, RAM survives a warm reset
#define AS_ITF 4                    // our AudioStreaming interface number

typedef struct {
    uint32_t magic, wi, wc, rc, frac;
    int32_t prev;
    uint32_t blocks, xfers, under, skip, starts;
    uint8_t streaming, synced, rhport, ep;   // synced: the Mac has taken its first packet of this stream
    uint32_t frames, lastf, pat;        // USB frames seen while streaming (compare with xfers), test counter
    int32_t avg;                        // smoothed fill level, samples * 256
} st_t;
_Static_assert(sizeof(st_t) == 64, "state must end where stage 1 begins (0x2007ee40)");
#ifndef HOST
#ifndef S_ADDR
#define S_ADDR 0x2007ee00
#endif
#define S ((volatile st_t *)S_ADDR)
#else
static st_t host_st;
#define S (&host_st)
#endif

typedef void (*isr_t)(void);
typedef bool (*open_t)(uint8_t, const void *);

#ifndef HOST
#define RAM1 __attribute__((section(".ram1"), noinline))
#define RAM2 __attribute__((section(".ram2"), noinline))
#else
#define RAM1
#define RAM2
#endif
#define INLINE static inline __attribute__((always_inline))

INLINE void reset_state(void) {
    S->wi = 0; S->wc = 0; S->rc = 0; S->frac = 0; S->prev = 0;
    S->blocks = S->xfers = S->under = S->skip = S->starts = 0;
    S->streaming = 0; S->synced = 0; S->ep = 0x84; S->frames = 0; S->lastf = 0; S->pat = 0;
    S->avg = TARGET << 8;
    S->magic = MAGIC;
}

// Resample one finished block (32 stereo int32 frames at 56250 Hz) into the 48 kHz mono int16 ring.
INLINE void capture(const int32_t *out) {
    if (S->magic != MAGIC) reset_state();
    uint32_t wi = S->wi, wc = S->wc, frac = S->frac;
    int32_t prev = S->prev;
    int32_t adj = ((S->avg >> 8) - TARGET) * 2;           // ring too full: larger step = fewer samples made
    adj = adj > STEP_MAX ? STEP_MAX : adj < -STEP_MAX ? -STEP_MAX : adj;
    const uint32_t step = STEP + (uint32_t)adj;
    if (wi >= CH * NCH) wi = 0;
    for (int i = 0; i < 32; i++) {
        int32_t x = ((out[2 * i] >> 17) + (out[2 * i + 1] >> 17)) * GAIN;   // L+R average, int16 scale
        x = x > 32767 ? 32767 : x < -32767 ? -32767 : x;
        while (frac < 65536u) {
#ifdef TESTPATTERN  // diagnostic build: send a sample counter instead of audio
            RING[wi] = (int16_t)(S->pat++);
#else
            RING[wi] = (int16_t)(prev + (int32_t)(((int64_t)(x - prev) * frac) >> 16));
#endif
            wi++;
            if (wi % CH == 0) { wc++; if (wi == CH * NCH) wi = 0; }
            frac += step;
        }
        frac -= 65536u;
        prev = x;
    }
    S->wi = wi; S->frac = frac; S->prev = prev; S->wc = wc;
    S->blocks++;
}

// Registered as the audio DMA interrupt handler in place of TE's: run TE's handler, then copy its output.
// Runs from RAM (copied there at boot, like TE's handler) so it keeps working while flash is being written.
// Queue the next 1 ms packet once the host has taken the previous one.
INLINE void pump(void) {
    uint32_t c = *EP_CTRL;
    if (!(c >> 31) || ((c >> 26) & 3u) != 1u) return;                 // endpoint not open as isochronous
    // No buffer-done interrupts for this endpoint: TinyUSB has no transfer on it and panics
    // ("Can't continue xfer on inactive ep") if the hardware reports one. Tested: with these bits off
    // the hardware does not flag the endpoint.
    if (c & (3u << 28)) *EP_CTRL = c & ~(3u << 28);
    uint32_t f = *USB_SOF & 0x7ffu;
    S->frames += (f - S->lastf) & 0x7ffu; S->lastf = f;
    if (*EP_BUF & 0x400u) return;                                       // previous packet not sent yet
    uint32_t wc = S->wc, rc = S->rc;
    int32_t avail = (int32_t)(wc - rc);
    if (!S->synced) {            // the Mac starts taking packets some ms after selecting the stream: start fresh
        S->synced = 1; rc = wc - 2; S->avg = TARGET << 8;
    }
    else if (avail > 12 || avail < -NCH) { rc = wc - 2; S->skip++; }  // too far behind
    else if (avail <= 0) { rc = wc - 1; S->under++; }                  // ahead of the mic: repeat newest
    S->rc = rc + 1;
    S->avg += (int32_t)(wc - (rc + 1)) * CH + (int32_t)(S->wi % CH) - (S->avg >> 8);
    const uint32_t *src = (const uint32_t *)(RING + (rc % NCH) * CH);
    volatile uint32_t *dst = (volatile uint32_t *)(DPRAM + (c & 0xffc0u));
    for (int i = 0; i < CH / 2; i++) dst[i] = src[i];
    // Same values TinyUSB uses for this endpoint (FULL|LAST|RESET_SEL, DATA0, length), then AVAILABLE
    // after >= 12 cycles, as the RP2350 requires when clk_sys is faster than clk_usb.
    *EP_BUF = 0xd000u | (CH * 2);
    for (volatile int i = 0; i < 6; i++) {}
    *EP_BUF = 0xd400u | (CH * 2);
    S->xfers++;
}

// Stage 2: copy the block TE's handler just finished and keep the USB endpoint fed.
RAM2 void stage2(void) {
    capture((const int32_t *)(FW_OUTBUF + (*FW_HALF & 1u) * 256u));
    if (S->streaming && S->ep == 0x84) pump();
}

// Stage 1: registered as the audio DMA interrupt handler in place of TE's. Runs TE's handler, then stage 2
// once install() has copied it into RAM. Both stages run from RAM, like TE's handler, so audio keeps
// working while flash is being written.
RAM1 void audio_isr(void) {
    ((isr_t)FW_DMA_ISR)();
#ifndef HOST
    if (*RAM2_FLAG == MAGIC) ((isr_t)(RAM2_ADDR | 1u))();
#else
    stage2();
#endif
}

// Copy stage 2 from flash to RAM and switch it on. Called when USB starts (d_init) and again when the
// Mac configures the device (d_open), whichever comes first.
static void install(void) {
#ifndef HOST
    if (*RAM2_FLAG == MAGIC) return;
    const uint32_t *s = (const uint32_t *)RAM2_SRC;
    volatile uint32_t *d = (volatile uint32_t *)RAM2_ADDR;
    for (int i = 0; i < RAM2_WORDS; i++) d[i] = s[i];
    reset_state();
    *RAM2_FLAG = MAGIC;
#endif
}

void d_init(void) { install(); }

void d_reset(uint8_t rhport) { (void)rhport; S->streaming = 0; S->synced = 0; }

// Claims the AudioControl interface plus the AudioStreaming interface that follows it.
uint16_t d_open(uint8_t rhport, const uint8_t *itf, uint16_t max_len) {
    if (itf[1] != 4 || itf[5] != 1 || itf[6] != 1) return 0;
    install();
    if (S->magic != MAGIC) reset_state();
    const uint8_t *p = itf + itf[0], *end = itf + max_len;
    while (p < end && p[0]) {
        if (p[1] == 4 && !(p[5] == 1 && p[6] == 2)) break;   // next interface is not ours
        if (p[1] == 11) break;                                // next function's IAD
        if (p[1] == 5) {
            if (!((open_t)FW_EDPT_OPEN)(rhport, p)) return 0;
            S->ep = p[2];
        }
        p += p[0];
    }
    S->rhport = rhport; S->streaming = 0; S->synced = 0;
    return (uint16_t)(p - itf);
}

// SET_INTERFACE on the streaming interface starts/stops the stream. Returning false lets TinyUSB
// send the standard acknowledgement itself.
bool d_control(uint8_t rhport, uint8_t stage, const uint8_t *req) {
    (void)rhport;
    if (stage == 1 && req[0] == 0x01 && req[1] == 0x0B && req[4] == AS_ITF) {
        if (req[2] && !S->streaming) { S->starts++; S->synced = 0; S->rc = S->wc - 2; S->lastf = *USB_SOF & 0x7ffu; }
        S->streaming = req[2];
    }
    return false;
}

// Never called: TinyUSB never runs a transfer on our endpoint.
bool d_xfer(uint8_t rhport, uint8_t ep, uint32_t result, uint32_t n) {
    (void)rhport; (void)ep; (void)result; (void)n;
    return false;
}
