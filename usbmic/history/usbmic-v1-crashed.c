// USB microphone add-on for TE EP-2350 firmware 1.0.9 (RP2350, MicroPython 1.26, TinyUSB).
// Runs from free flash at 0x100C0000. No relocations: firmware functions and RAM are fixed addresses.
#include <stdint.h>
#include <stdbool.h>

#ifndef HOST  // the host test (test_host.c) supplies its own
// Firmware 1.0.9 addresses (thumb bit set on functions)
#define FW_CHAIN      0x100b0c9d   // effect chain: chain(in, out), 32 stereo int32 frames per block
#define FW_EDPT_OPEN  0x10033db1   // bool usbd_edpt_open(rhport, const tusb_desc_endpoint_t*)
#define FW_EDPT_XFER  0x10033e91   // bool usbd_edpt_xfer(rhport, ep_addr, buf, len)

// 8 KB taken from the top of the MicroPython heap (heap end patched 0x2007f000 -> 0x2007d000)
#define RING   ((int16_t *)0x2007d000)
#endif
#define CH     480                  // samples per USB transfer = 10 ms at 48 kHz (10 packets of 96 bytes)
#define NCH    8                    // chunks in the ring (80 ms)
#define STEP   76800u               // 56250 Hz / 48000 Hz in Q16 (exactly 75/64)
#define MAGIC  0x55534231u          // "USB1"
#define AS_ITF 4                    // our AudioStreaming interface number

typedef struct {
    uint32_t magic, wi, wc, rc, frac;
    int32_t prev;
    uint32_t blocks, xfers, under, skip, starts;
    uint8_t streaming, busy, rhport, ep;
} st_t;
#ifndef HOST
#define S ((volatile st_t *)0x2007ee00)
#else
static st_t host_st;
#define S (&host_st)
#endif

typedef void (*chain_t)(int32_t *, int32_t *);
typedef bool (*open_t)(uint8_t, const void *);
typedef bool (*xfer_t)(uint8_t, uint8_t, void *, uint16_t);

static void reset_state(void) {
    S->wi = 0; S->wc = 0; S->rc = 0; S->frac = 0; S->prev = 0;
    S->blocks = S->xfers = S->under = S->skip = S->starts = 0;
    S->streaming = 0; S->busy = 0; S->ep = 0x84;
    S->magic = MAGIC;
}

// Called from the audio DMA interrupt instead of the effect chain: run the chain, then copy the result.
void tap(int32_t *in, int32_t *out) {
    ((chain_t)FW_CHAIN)(in, out);
    if (S->magic != MAGIC) reset_state();
    uint32_t wi = S->wi, wc = S->wc, frac = S->frac;
    int32_t prev = S->prev;
    if (wi >= CH * NCH) wi = 0;
    for (int i = 0; i < 32; i++) {
        int32_t x = (out[2 * i] >> 17) + (out[2 * i + 1] >> 17);   // L+R average, int16 scale
        while (frac < 65536u) {
            RING[wi] = (int16_t)(prev + (int32_t)(((int64_t)(x - prev) * frac) >> 16));
            wi++;
            if (wi % CH == 0) { wc++; if (wi == CH * NCH) wi = 0; }
            frac += STEP;
        }
        frac -= 65536u;
        prev = x;
    }
    S->wi = wi; S->frac = frac; S->prev = prev; S->wc = wc;
    S->blocks++;
}

static void submit(uint8_t rhport) {
    uint32_t wc = S->wc, rc = S->rc;
    int32_t avail = (int32_t)(wc - rc);
    if (avail > 4 || avail < -NCH) { rc = wc - 2; S->skip++; }       // fell behind (or first start)
    else if (avail <= 0) { rc = wc - 1; S->under++; }                 // ahead of the mic: repeat newest
    S->rc = rc + 1;
    S->busy = 1;
    if (!((xfer_t)FW_EDPT_XFER)(rhport, S->ep, (void *)(RING + (rc % NCH) * CH), CH * 2)) S->busy = 0;
}

void d_init(void) {}

void d_reset(uint8_t rhport) { (void)rhport; S->streaming = 0; S->busy = 0; }

// Claims the AudioControl interface plus the AudioStreaming interface that follows it.
uint16_t d_open(uint8_t rhport, const uint8_t *itf, uint16_t max_len) {
    if (itf[1] != 4 || itf[5] != 1 || itf[6] != 1) return 0;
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
    S->rhport = rhport; S->streaming = 0; S->busy = 0;
    return (uint16_t)(p - itf);
}

// SET_INTERFACE on the streaming interface starts/stops the stream. Returning false lets TinyUSB
// send the standard acknowledgement itself.
bool d_control(uint8_t rhport, uint8_t stage, const uint8_t *req) {
    if (stage == 1 && req[0] == 0x01 && req[1] == 0x0B && req[4] == AS_ITF) {
        S->streaming = req[2];
        if (req[2] && !S->busy) { S->starts++; S->rc = S->wc - 2; submit(rhport); }
    }
    return false;
}

bool d_xfer(uint8_t rhport, uint8_t ep, uint32_t result, uint32_t n) {
    (void)result; (void)n;
    if (ep != S->ep) return false;
    S->busy = 0; S->xfers++;
    if (S->streaming) submit(rhport);
    return true;
}
