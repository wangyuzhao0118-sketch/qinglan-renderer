"""Make a new self-contained local HMCL version without touching existing profiles."""
import hashlib
import json
import shutil
import tempfile
from pathlib import Path

from build import GAME, SOURCE, DIST, NAME, API

VERSION = '26.3-Qinglan-Renderer'
TARGET = GAME / 'versions' / VERSION


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    if TARGET.exists():
        raise SystemExit(f'Instance already exists, leaving it untouched: {TARGET}')
    meta = json.loads((SOURCE / '26.3-Fabric.json').read_text())
    meta.update(id=VERSION, jar=VERSION)
    files = [API, DIST / NAME]
    expected = (DIST / 'SHA256SUMS').read_text().split()[0]
    if digest(DIST / NAME) != expected:
        raise SystemExit('Local Metal build checksum mismatch')
    with tempfile.TemporaryDirectory(dir=GAME / 'versions') as temp:
        staging = Path(temp) / VERSION
        (staging / 'mods').mkdir(parents=True)
        (staging / 'config').mkdir()
        (staging / (VERSION + '.json')).write_text(json.dumps(meta, indent=2) + '\n')
        game_jar = staging / (VERSION + '.jar')
        shutil.copy2(SOURCE / '26.3-Fabric.jar', game_jar)
        if hashlib.sha1(game_jar.read_bytes()).hexdigest() != meta['downloads']['client']['sha1']:
            raise SystemExit('Unexpected Minecraft client checksum')
        for src in files:
            dest = staging / 'mods' / src.name
            shutil.copy2(src, dest)
            if digest(src) != digest(dest):
                raise SystemExit('Copy failed for ' + src.name)
        hmcl = Path('.hmcl/config/instance-game-settings.json')
        (staging / hmcl.parent).mkdir(parents=True)
        shutil.copy2(SOURCE / hmcl, staging / hmcl)
        options = (SOURCE / 'options.txt').read_text().splitlines()
        options = [line for line in options if not line.startswith(('key_key.vitrail.', 'key_iris.', 'preferredGraphicsBackend:', 'key_key.qinglan.'))]
        options.append('preferredGraphicsBackend:"default"')
        (staging / 'options.txt').write_text('\n'.join(options) + '\n')
        (staging / 'config/qinglan-metal.json').write_text(json.dumps({'enabled':True,'natural':True},indent=2)+'\n')
        staging.rename(TARGET)
    print('Installed', TARGET)


if __name__ == '__main__':
    main()
