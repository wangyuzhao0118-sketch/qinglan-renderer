"""Upgrade only our known 1.2.0 release, preserving the original JAR outside mods."""
from pathlib import Path
import shutil
import tempfile

from build import DIST, NAME
from install import TARGET, digest

old=TARGET/'mods/qinglan-renderer-1.2.0+mc26.3.jar'
previous='0cb760dae1fbdf0b74ab13bdeab46ccb41ab3e70154425481deecba3a8e8c709'
dest=TARGET/'mods'/NAME
backup=TARGET/'qinglan-backups'/old.name
if not old.is_file() or old.is_symlink() or digest(old)!=previous or backup.exists() or dest.exists():
    raise SystemExit('Expected a single known Qinglan 1.2.0 installation. Nothing changed.')
if not (TARGET/'mods').resolve().is_relative_to(TARGET.resolve()):
    raise SystemExit('Unexpected mods location')
expected=(DIST/'SHA256SUMS').read_text().split()[0]
if digest(DIST/NAME)!=expected: raise SystemExit('Release checksum mismatch')
backup.parent.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(dir=TARGET) as tmp:
    staged=Path(tmp)/NAME
    shutil.copy2(DIST/NAME,staged)
    if digest(staged)!=expected: raise SystemExit('Staging failed')
    old.rename(backup)
    try:
        staged.rename(dest)
    except BaseException:
        backup.rename(old)
        raise
print('Upgraded',dest)
print('Original',backup)
