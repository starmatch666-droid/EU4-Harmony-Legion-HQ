"""Deploy Harmony Legion & HQ to EU4 local mods and enable it in dlc_load.json + launcher-v2.sqlite."""
import json
import pathlib
import shutil
import sqlite3
import time
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[1]
SRC_MOD = ROOT / "mod" / "harmony_legion_hq"

DOCS = pathlib.Path(r"C:\Users\STARM\Documents\Paradox Interactive\Europa Universalis IV")
MODS_DIR = DOCS / "mod"
DST_MOD = MODS_DIR / "harmony_legion_hq"
MOD_FILE = MODS_DIR / "harmony_legion_hq.mod"
MOD_REGISTRY_ID = "mod/harmony_legion_hq.mod"
MOD_NAME = "和鸣附属·军团番号与总部司令部 - Harmony Legion & HQ"
DLC_LOAD = DOCS / "dlc_load.json"
LAUNCHER_DB = DOCS / "launcher-v2.sqlite"


def dir_size(path: pathlib.Path) -> int:
    return sum(f.stat().st_size for f in path.rglob("*") if f.is_file())


def copy_mod():
    if DST_MOD.exists():
        shutil.rmtree(DST_MOD)
    shutil.copytree(SRC_MOD, DST_MOD)
    print(f"[OK] Copied mod files to {DST_MOD} ({dir_size(DST_MOD)} bytes)")

    mod_file_content = (
        'version="1.1.0"\n'
        'tags={\n'
        '\t"Utilities"\n'
        '\t"Military"\n'
        '\t"Interface"\n'
        '}\n'
        f'name="{MOD_NAME}"\n'
        'supported_version="v1.37.*"\n'
        f'path="{str(DST_MOD).replace(chr(92), "/")}"\n'
    )
    MOD_FILE.write_text(mod_file_content, encoding="utf-8")
    print(f"[OK] Wrote {MOD_FILE}")


def backup_once(path: pathlib.Path):
    bak = path.with_name(path.name + ".bak_lhq")
    if not bak.exists():
        shutil.copy2(path, bak)
        print(f"[OK] Backed up {path.name} -> {bak.name}")
    else:
        print(f"[SKIP] Backup already exists: {bak.name}")


def update_dlc_load():
    backup_once(DLC_LOAD)
    data = json.loads(DLC_LOAD.read_text(encoding="utf-8"))
    enabled = data.setdefault("enabled_mods", [])
    if MOD_REGISTRY_ID not in enabled:
        enabled.append(MOD_REGISTRY_ID)
        DLC_LOAD.write_text(json.dumps(data, indent=4, ensure_ascii=False), encoding="utf-8")
        print(f"[OK] Added {MOD_REGISTRY_ID} to dlc_load.json ({len(enabled)} enabled mods)")
    else:
        print(f"[SKIP] {MOD_REGISTRY_ID} already in dlc_load.json")


def update_launcher_db():
    backup_once(LAUNCHER_DB)
    con = sqlite3.connect(str(LAUNCHER_DB), timeout=10)
    try:
        cur = con.cursor()

        # Inspect columns of mods table to satisfy every NOT NULL constraint cleanly
        mods_cols = cur.execute("PRAGMA table_info(mods)").fetchall()
        col_names = {c[1] for c in mods_cols}
        now_ms = int(time.time() * 1000)
        now_s = int(time.time())
        total_size = dir_size(DST_MOD)
        thumb_path = str(DST_MOD / "thumbnail.png")

        existing = cur.execute(
            "SELECT id FROM mods WHERE gameRegistryId = ?", (MOD_REGISTRY_ID,)
        ).fetchone()

        if existing:
            mod_id = existing[0]
            cur.execute(
                """
                UPDATE mods
                SET name = ?, displayName = ?, version = ?, tags = ?, requiredVersion = ?,
                    dirPath = ?, thumbnailPath = ?, status = 'ready_to_play', source = 'local',
                    cause = '', timeUpdated = ?, size = ?
                WHERE id = ?
                """,
                (
                    MOD_NAME,
                    MOD_NAME,
                    "1.1.0",
                    json.dumps(["Utilities", "Military", "Interface"]),
                    "v1.37.*",
                    str(DST_MOD),
                    thumb_path,
                    now_s,
                    total_size,
                    mod_id,
                ),
            )
            print(f"[OK] Updated existing mods row id={mod_id}")
        else:
            mod_id = str(uuid.uuid4())
            defaults = {
                "id": mod_id,
                "gameRegistryId": MOD_REGISTRY_ID,
                "name": MOD_NAME,
                "displayName": MOD_NAME,
                "thumbnailPath": thumb_path,
                "version": "1.1.0",
                "tags": json.dumps(["Utilities", "Military", "Interface"]),
                "requiredVersion": "v1.37.*",
                "dirPath": str(DST_MOD),
                "status": "ready_to_play",
                "source": "local",
                "cause": "",
                "timeUpdated": now_s,
                "isNew": 0,
                "createdDate": now_s,
                "subscribedDate": now_s,
                "size": total_size,
                "isMetadataApplied": 0,
                "metadataStatus": "not_applied",
                "keepLatest": 1,
            }
            # Ensure any unexpected NOT NULL column without default gets a safe value
            for _, cname, ctype, notnull, dflt, pk in mods_cols:
                if notnull and dflt is None and cname not in defaults:
                    defaults[cname] = 0 if "INT" in (ctype or "").upper() else ""
            insert_cols = [k for k in defaults if k in col_names]
            placeholders = ", ".join("?" for _ in insert_cols)
            sql = f"INSERT INTO mods ({', '.join(insert_cols)}) VALUES ({placeholders})"
            cur.execute(sql, [defaults[k] for k in insert_cols])
            print(f"[OK] Inserted new mods row id={mod_id}")

        # Attach & enable in active playset
        active = cur.execute("SELECT id, name FROM playsets WHERE isActive = 1").fetchone()
        if not active:
            raise RuntimeError("No active playset found in launcher-v2.sqlite")
        playset_id, playset_name = active
        existing_link = cur.execute(
            "SELECT enabled, position FROM playsets_mods WHERE playsetId = ? AND modId = ?",
            (playset_id, mod_id),
        ).fetchone()
        if existing_link:
            cur.execute(
                "UPDATE playsets_mods SET enabled = 1 WHERE playsetId = ? AND modId = ?",
                (playset_id, mod_id),
            )
            print(f"[OK] Enabled mod in active playset '{playset_name}' (pos={existing_link[1]})")
        else:
            max_pos = cur.execute(
                "SELECT COALESCE(MAX(position), -1) FROM playsets_mods WHERE playsetId = ?",
                (playset_id,),
            ).fetchone()[0]
            cur.execute(
                "INSERT INTO playsets_mods (playsetId, modId, enabled, position) VALUES (?, ?, 1, ?)",
                (playset_id, mod_id, max_pos + 1),
            )
            print(f"[OK] Added & enabled mod in active playset '{playset_name}' (pos={max_pos + 1})")

        cur.execute("UPDATE playsets SET updatedOn = ? WHERE id = ?", (now_ms, playset_id))
        con.commit()
    finally:
        con.close()


def verify():
    assert (DST_MOD / "eu4-harmony" / "manifest.toml").is_file()
    assert (DST_MOD / "eu4-harmony" / "lua" / "main.lua").is_file()
    assert (DST_MOD / "gfx" / "interface" / "harmony_legion_hq_entry.tga").stat().st_size == 6578
    assert MOD_FILE.is_file()
    dlc = json.loads(DLC_LOAD.read_text(encoding="utf-8"))
    assert MOD_REGISTRY_ID in dlc["enabled_mods"]
    con = sqlite3.connect(str(LAUNCHER_DB))
    try:
        row = con.execute(
            """
            SELECT p.name, m.displayName, m.source, m.status, pm.enabled, pm.position
            FROM playsets_mods pm
            JOIN playsets p ON p.id = pm.playsetId
            JOIN mods m ON m.id = pm.modId
            WHERE p.isActive = 1 AND m.gameRegistryId = ?
            """,
            (MOD_REGISTRY_ID,),
        ).fetchone()
        assert row is not None and row[4] == 1, f"Unexpected launcher row: {row}"
        print(f"[VERIFIED] Active playset={row[0]}, mod={row[1]}, source={row[2]}, status={row[3]}, enabled={row[4]}, pos={row[5]}")
    finally:
        con.close()


def main():
    copy_mod()
    update_dlc_load()
    update_launcher_db()
    verify()
    print("\nDEPLOYMENT COMPLETE")


if __name__ == "__main__":
    main()
