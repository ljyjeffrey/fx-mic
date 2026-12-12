"""repl.py: send lines to the mic's MicroPython prompt and print everything it answers (tracebacks included).
Usage: repl.py 'line' 'line' ...   (pauses fxmic-ptt, resumes after)"""
import importlib.machinery, os, sys, time, termios, tty
m = importlib.machinery.SourceFileLoader('fc', os.path.expanduser('~/.local/bin/fxmic-config')).load_module()
def raw(lines, wait=6.0):
    port = next(("/dev/" + n for n in os.listdir("/dev") if n.startswith("cu.usbmodemEP")), None)
    if not port: raise OSError("no serial port")
    fd = os.open(port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK); out = b""
    def drain():
        nonlocal out
        try:
            while True: out += os.read(fd, 4096)
        except BlockingIOError: pass
    try:
        tty.setraw(fd); os.write(fd, b"\x03\r\n"); time.sleep(0.3); termios.tcflush(fd, termios.TCIFLUSH)
        for line in list(lines) + ["print('DO'+'NE')"]:
            os.write(fd, line.encode() + b"\r\n"); time.sleep(0.06); drain()
        end = time.time() + wait
        while time.time() < end and b"DONE\r" not in out: time.sleep(0.05); drain()
    finally: os.close(fd)
    return out.decode(errors="replace")
if __name__ == "__main__":
    m.ptt(False)
    try: print(raw(sys.argv[1:]))
    finally: m.ptt(True)
