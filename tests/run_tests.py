"""Static validator + AST check + real Lua 5.4 test runner (via lupa) for Harmony Legion & HQ."""
import pathlib
import re
import struct

from luaparser import ast
from lupa.lua54 import LuaRuntime

ROOT = pathlib.Path(__file__).resolve().parents[1]
MOD_DIR = ROOT / "mod" / "harmony_legion_hq"
LUA_DIR = MOD_DIR / "eu4-harmony" / "lua"
LOC_DIR = MOD_DIR / "eu4-harmony" / "localisation"


def assert_ok(cond, msg):
    if not cond:
        raise AssertionError(msg)
    print(f"[PASS] {msg}")


def check_tga():
    p = MOD_DIR / "gfx" / "interface" / "harmony_legion_hq_entry.tga"
    data = p.read_bytes()
    id_len, cmap_type, img_type, _, _, _, _, _, w, h, bpp, desc = struct.unpack("<BBBHHBHHHHBB", data[:18])
    assert_ok(img_type == 2, f"TGA image_type == 2 (got {img_type})")
    assert_ok(cmap_type == 0, f"TGA color_map_type == 0 (got {cmap_type})")
    assert_ok(w == 41 and h == 40, f"TGA dimensions == 41x40 (got {w}x{h})")
    assert_ok(bpp in (24, 32), f"TGA bpp == 24 or 32 (got {bpp})")
    expected_len = 18 + id_len + w * h * (bpp // 8)
    assert_ok(len(data) == expected_len and len(data) <= 1024 * 1024, f"TGA exact byte size ({len(data)} == {expected_len})")


def check_png():
    p = MOD_DIR / "thumbnail.png"
    data = p.read_bytes()
    assert_ok(data[:8] == b"\x89PNG\r\n\x1a\n" and len(data) > 1000, f"thumbnail.png valid header ({len(data)} bytes)")


def check_manifest_and_gui():
    manifest = (MOD_DIR / "eu4-harmony" / "manifest.toml").read_text(encoding="utf-8")
    assert_ok('id = "legion-hq"' in manifest, "manifest.toml declares id = legion-hq")
    assert_ok('api_version = "0.4"' in manifest, "manifest.toml declares api_version = 0.4")
    gui = (MOD_DIR / "eu4-harmony" / "ui" / "single_unitpanel" / "buttons" / "legion_hq.gui").read_text(encoding="utf-8")
    assert_ok('name = "legion_btn"' in gui and 'name = "legion_glow"' in gui, "legion_hq.gui declares legion_btn and legion_glow")


def check_localisation():
    files = {
        "simp_chinese": LOC_DIR / "lh_l_simp_chinese.yml",
        "trad_chinese": LOC_DIR / "lh_l_trad_chinese.yml",
        "english": LOC_DIR / "lh_l_english.yml",
    }
    key_sets = {}
    for lang, path in files.items():
        raw = path.read_bytes()
        assert_ok(raw.startswith(b"\xef\xbb\xbf"), f"{path.name} has UTF-8 BOM")
        text = raw.decode("utf-8-sig")
        lines = [l for l in text.splitlines() if l.strip()]
        assert_ok(lines[0] == f"l_{lang}:", f"{path.name} starts with l_{lang}:")
        keys = set()
        for line in lines[1:]:
            m = re.match(r'^\s+([A-Z0-9_]+):0 "(.*)"$', line)
            assert m, f"Bad localisation line in {path.name}: {line}"
            keys.add(m.group(1))
        key_sets[lang] = keys
    assert_ok(
        key_sets["simp_chinese"] == key_sets["trad_chinese"] == key_sets["english"],
        f"All 3 localisation files have identical key sets ({len(key_sets['simp_chinese'])} keys)",
    )
    lua_refs = set()
    for lp in LUA_DIR.glob("*.lua"):
        lua_refs.update(re.findall(r'"(LHQ_[A-Z0-9_]+)"', lp.read_text(encoding="utf-8")))
    missing = sorted(lua_refs - key_sets["simp_chinese"])
    assert_ok(not missing, f"All Lua LHQ_* keys present in localisation (missing={missing})")
    assert_ok("LHQ_DESCRIPTION" in key_sets["simp_chinese"], "LHQ_DESCRIPTION present in localisation")

    # Check EU4 triggered_modifiers + standard localisation
    tm_path = MOD_DIR / "common" / "triggered_modifiers" / "lhq_leader_cap.txt"
    assert_ok(tm_path.is_file(), "lhq_leader_cap.txt exists")
    tm_txt = tm_path.read_text(encoding="utf-8")
    assert_ok("free_land_leader_pool" in tm_txt and "free_navy_leader_pool" in tm_txt, "lhq_leader_cap.txt defines land & naval leader pools")
    assert_ok("ai = no" in tm_txt, "lhq_leader_cap.txt restricted to player (ai = no)")
    for lname, header in [("lhq_modifiers_l_simp_chinese.yml", "l_simp_chinese:"), ("lhq_modifiers_l_english.yml", "l_english:")]:
        lp = MOD_DIR / "localisation" / lname
        raw = lp.read_bytes()
        assert_ok(raw.startswith(b"\xef\xbb\xbf"), f"EU4 {lname} has UTF-8 BOM")
        assert_ok(raw.decode("utf-8-sig").splitlines()[0] == header, f"EU4 {lname} starts with {header}")


def check_lua_static_compat():
    for lp in sorted(LUA_DIR.glob("*.lua")):
        src = lp.read_text(encoding="utf-8")
        tree = ast.parse(src)
        assert_ok(tree is not None, f"{lp.name} AST parsed cleanly")
        assert_ok("math.type(" not in src, f"{lp.name} does not use Lua 5.4 math.type()")
        code_lines = [l for l in src.splitlines() if not l.strip().startswith("--")]
        has_idiv = any(re.search(r'[^:/"\']//[^/]', l) for l in code_lines)
        assert_ok(not has_idiv, f"{lp.name} has no Lua 5.4 // operator")
    test_suite = ROOT / "tests" / "test_suite.lua"
    assert_ok(ast.parse(test_suite.read_text(encoding="utf-8")) is not None, "test_suite.lua AST parsed cleanly")

    main_src = (LUA_DIR / "main.lua").read_text(encoding="utf-8")
    top_part = main_src.split("return {", 1)[0]
    top_lines = [
        l for l in top_part.splitlines()
        if l.startswith("game.") or l.startswith("local _ = game.")
    ]
    assert_ok(not top_lines, "main.lua has no top-level game.* calls")


def run_lua_tests():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.globals()["MOD_LUA_DIR"] = str(LUA_DIR).replace("\\", "/")
    suite_src = (ROOT / "tests" / "test_suite.lua").read_text(encoding="utf-8")
    lua.execute(suite_src)


def main():
    print("=== STATIC & AST CHECKS ===")
    check_tga()
    check_png()
    check_manifest_and_gui()
    check_localisation()
    check_lua_static_compat()
    print("\n=== LUA 5.4 BEHAVIORAL & LAYOUT SUITE (lupa) ===")
    run_lua_tests()
    print("\nALL CHECKS PASSED")


if __name__ == "__main__":
    main()
