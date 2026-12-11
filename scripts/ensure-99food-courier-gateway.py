#!/usr/bin/env python3
"""Check/restore the dedicated self-hosted 99Food courier JWT registration.

Does not restart services, change Cloudflare, or enable the sandbox pilot.
Run with --apply only in an approved maintenance procedure.
"""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import stat
import tempfile
from datetime import datetime, timezone

KEY = "pitacco-99food-courier-code"
ANCHOR = '"integration-99food-sandbox-admin": true,'
DEFAULT = "/opt/pitacco-supabase/volumes/functions/main/index.ts"

def updated_source(source):
    match = re.search(r"const PITACCO_AUTH:\s*Record<string,\s*boolean>\s*=\s*(\{[^}]*\})\s*;", source)
    if not match:
        raise ValueError("Unrecognized runtime registration format")
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result or type(value) is not bool:
                raise ValueError("Invalid or duplicate runtime registration")
            result[key] = value
        return result
    mapping = json.loads(match.group(1), object_pairs_hook=unique)
    if KEY in mapping:
        if mapping[KEY] is not True:
            raise ValueError("Existing courier entry does not require JWT; review manually")
        return source
    if mapping.get("integration-99food-sandbox-admin") is not True or match.group(1).count(ANCHOR) != 1:
        raise ValueError("Expected sandbox admin registration not found")
    new_map = match.group(1).replace(ANCHOR, ANCHOR + '\n  "' + KEY + '": true,', 1)
    assert json.loads(new_map, object_pairs_hook=unique) == {**mapping, KEY: True}
    return source[:match.start(1)] + new_map + source[match.end(1):]

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", type=Path, default=Path(DEFAULT))
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--backup-dir", type=Path, default=Path("/root/pitacco-migration"))
    args = parser.parse_args()
    file = args.file
    if file.is_symlink() or not file.is_file():
        parser.exit(2, "Runtime registration file missing or unsafe\n")
    try:
        original = file.read_text()
        replacement = updated_source(original)
    except (ValueError, OSError) as error:
        parser.exit(2, f"Registration check failed: {error}\n")
    if original == replacement:
        print("99FOOD_COURIER_GATEWAY_JWT_OK")
        return
    if not args.apply:
        parser.exit(1, "99FOOD_COURIER_GATEWAY_REGISTRATION_MISSING\n")
    meta = file.stat()
    os.umask(0o077)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = args.backup_dir / ("backup-99food-courier-gateway-" + stamp)
    backup.mkdir(parents=True, mode=0o700)
    shutil.copy2(file, backup / "index.ts")
    temp = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", dir=file.parent, delete=False) as out:
            temp = Path(out.name)
            out.write(replacement)
            out.flush()
            os.fsync(out.fileno())
        os.chmod(temp, stat.S_IMODE(meta.st_mode))
        os.chown(temp, meta.st_uid, meta.st_gid)
        if file.read_text() != original:
            raise RuntimeError("Runtime registration changed concurrently; aborted")
        os.replace(temp, file)
    finally:
        if temp is not None:
            temp.unlink(missing_ok=True)
    print("99FOOD_COURIER_GATEWAY_FILE_UPDATED")
    print("Backup:", backup)
    print("Restart Edge Runtime only during approved maintenance; verify live requests.")

if __name__ == "__main__":
    main()
