"""tonecheck.py <file.s16>: check a recording of the mic's test tone (48 kHz mono s16le) for dropped,
repeated or zeroed samples by comparing every sample with the one a period earlier."""
import array, sys, math
a = array.array("h", open(sys.argv[1], "rb").read()); n = len(a)
nz = [i for i, x in enumerate(a) if x]
print("samples %d (%.2f s), nonzero %d, peak %d" % (n, n / 48000, len(nz), max(abs(x) for x in a) if n else 0))
if len(nz) < 48000: sys.exit("too little signal")
s, e = nz[0] + 2400, nz[-1] - 2400       # skip the start and end of the stream
# period from upward zero crossings
zc = [i + a[i] / (a[i] - a[i + 1]) for i in range(s, e - 1) if a[i] < 0 <= a[i + 1]]
P = (zc[-1] - zc[0]) / (len(zc) - 1)
per = [zc[k + 1] - zc[k] for k in range(len(zc) - 1)]
print("tone %.2f Hz, %d cycles, period %.3f samples, shortest %.2f longest %.2f" % (48000 / P, len(per), P, min(per), max(per)))
at = lambda x: a[int(x)] * (1 - (x - int(x))) + a[int(x) + 1] * (x - int(x))
bad = [i for i in range(s + 100, e) if abs(a[i] - at(i - P)) > 6000]
runs = []
for i in bad:
    if runs and i - runs[-1][1] <= 3: runs[-1][1] = i
    else: runs.append([i, i])
zero_runs = sum(1 for i in range(s, e - 8) if a[i] == 0 and a[i + 1] == 0 and a[i + 2] == 0 and a[i + 3] == 0)
rms = math.sqrt(sum(x * x for x in a[s:e]) / (e - s))
print("places where the wave breaks its own pattern: %d %s" % (len(runs), runs[:8]))
print("runs of 4+ zero samples: %d; level %.1f dBFS RMS" % (zero_runs, 20 * math.log10(rms / 32768)))
print("RESULT:", "CLEAN" if not runs and not zero_runs and max(per) - min(per) < 1.0 else "GLITCHES")
