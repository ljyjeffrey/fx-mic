# Added by fxmic-config on 2026-12-10. TE's startup code (built into the firmware, module 'teenage') imports os
# first, and MicroPython lets a file in /rom extend a built-in module. This is the normal os plus one thing: once
# TE's startup registers its button handler, /fat/banks.py runs (two preset banks, hold orange to flip).
# Any failure leaves the mic as TE made it (banks_error says why). TE's original image: ~/.local/share/fxmic/romfs/
import sys
_p = sys.path
sys.path = ()
try:
    from os import *
finally:
    sys.path = _p
    del _p

_real_chdir = chdir
_armed = True

class _UI:
    pass

def _hook(M):
    # TE's startup does: import ui ... examine_drive() (calls chdir) ... ui.callback(python_callback). Between
    # the last two, its global 'ui' is a copy whose callback() also starts the banks, then puts the real ui back.
    u = M.ui
    p = _UI()
    for n in dir(u):
        if not n.startswith('__'):
            setattr(p, n, getattr(u, n))
    def callback(f):
        M.ui = u
        u.callback(f)
        if f and f is M.__dict__.get('python_callback'):
            try:
                exec(open('/fat/banks.py').read(), M.__dict__)
                M.banks_boot = 1
            except Exception as e:
                M.banks_error = repr(e)
                u.callback(f)
    p.callback = callback
    M.ui = p

def chdir(path):
    global _armed
    if _armed:
        try:
            import __main__ as M
            if 'examine_drive' in M.__dict__ and 'ui' in M.__dict__ and 'python_callback' not in M.__dict__:
                _armed = False
                _hook(M)
        except Exception:
            pass
    return _real_chdir(path)
