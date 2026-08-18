"""Headless test runner: executes the Lua suite under LuaJIT via lupa.

    python tests/run.py              # whole suite
    python tests/run.py tension      # only files whose name contains 'tension'
"""
import os
import sys

try:
    from lupa.luajit21 import LuaRuntime
except ImportError:
    try:
        from lupa.lua51 import LuaRuntime
    except ImportError:
        try:
            from lupa import LuaRuntime
            print("WARNING: LuaJIT/Lua 5.1 not available; running under lupa's default Lua", file=sys.stderr)
        except ImportError:
            sys.exit("run.py needs the 'lupa' package: pip install lupa")

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
lua = LuaRuntime(unpack_returned_tuples=True)
g = lua.globals()
g.__AAD_ROOT = root.replace("\\", "/")
if len(sys.argv) > 1:
    g.__AAD_ONLY = sys.argv[1]

lua.execute('dofile(__AAD_ROOT .. "/tests/run_tests.lua")')

sys.exit(1 if g.__AAD_FAILED else 0)
