#!/usr/bin/env python3
"""Enhanced Stealth AI :: headless test launcher.

Runs tests/run.lua under a real LuaJIT 2.1 (Lua 5.1 semantics -- exactly what
PAYDAY 2 uses) bundled with the `lupa` package, so the suite can run anywhere
Python + lupa are available without a native Lua toolchain.

    pip install lupa
    python tests/run.py

If you have a native LuaJIT, you can instead run from the mod root:

    luajit tests/run.lua

Provides SavePath, which the game supplies and Config:save/load need; without it
persistence silently no-ops and every settings test would be vacuous.
"""
import os
import sys
import tempfile

try:
    from lupa.luajit21 import LuaRuntime
except Exception as exc:  # pragma: no cover - environment guard
    sys.stderr.write(
        "This launcher needs 'lupa' with a bundled LuaJIT 2.1 (pip install lupa).\n"
        "Alternatively run natively:  luajit tests/run.lua\n"
        f"import error: {exc}\n"
    )
    sys.exit(2)

HERE = os.path.dirname(os.path.abspath(__file__))
MOD_ROOT = os.path.dirname(HERE)


def main() -> int:
    save_dir = tempfile.mkdtemp(prefix="esai_tests_")
    lua = LuaRuntime(unpack_returned_tuples=True)
    g = lua.globals()

    # run.lua joins this with "tests/..." and "lua/...", so it needs the slash.
    g["ESAI_TEST_ROOT"] = MOD_ROOT.replace("\\", "/").rstrip("/") + "/"
    g["SavePath"] = save_dir.replace("\\", "/").rstrip("/") + "/"

    with open(os.path.join(HERE, "run.lua"), "r", encoding="utf-8") as fh:
        code = fh.read()

    try:
        lua.execute(code)
    except Exception as exc:  # pragma: no cover - surfaced to the console
        sys.stderr.write(f"LUA EXECUTION ERROR: {exc}\n")
        return 1

    failed = g["ESAI_TEST_FAILED"]
    return 1 if (failed and int(failed) > 0) else 0


if __name__ == "__main__":
    sys.exit(main())
