#!/usr/bin/env python3
"""Stacker And Collector :: headless test launcher.

Runs tests/run_tests.lua under a real LuaJIT 2.1 (Lua 5.1 semantics -- exactly
what PAYDAY 2 uses) bundled with the `lupa` package, so the suite runs anywhere
Python is available without a native Lua toolchain.

    pip install lupa
    python tests/run.py

With a native LuaJIT you can instead run from the mod directory:

    luajit tests/run_tests.lua
"""
import os
import sys
import tempfile

try:
    from lupa.luajit21 import LuaRuntime
except Exception as exc:  # pragma: no cover - environment guard
    sys.stderr.write(
        "This launcher needs 'lupa' with a bundled LuaJIT 2.1 (pip install lupa).\n"
        "Alternatively run natively:  luajit tests/run_tests.lua\n"
        f"import error: {exc}\n"
    )
    sys.exit(2)

HERE = os.path.dirname(os.path.abspath(__file__))
MOD_ROOT = os.path.dirname(HERE)


def main() -> int:
    save_dir = tempfile.mkdtemp(prefix="snc_tests_")
    lua = LuaRuntime(unpack_returned_tuples=True)
    g = lua.globals()
    g["__SNC_ROOT"] = MOD_ROOT.replace("\\", "/")
    g["__SNC_SAVEPATH"] = save_dir.replace("\\", "/").rstrip("/") + "/"
    g["__SNC_NO_EXIT"] = True
    g["__SNC_COVERAGE"] = "--coverage" in sys.argv

    with open(os.path.join(HERE, "run_tests.lua"), "r", encoding="utf-8") as fh:
        code = fh.read()

    try:
        lua.execute(code)
    except Exception as exc:  # pragma: no cover - surfaced to the console
        sys.stderr.write(f"LUA EXECUTION ERROR: {exc}\n")
        return 1

    failed = g["__SNC_FAILED"]

    return 1 if (failed and int(failed) > 0) else 0


if __name__ == "__main__":
    sys.exit(main())
