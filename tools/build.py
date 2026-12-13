"""Offline build with the locally installed game, JDK and macOS SDK."""
from pathlib import Path
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
GAME = Path(os.environ.get('QINGLAN_GAME_DIR', ROOT.parent)).expanduser().resolve()
SOURCE = GAME / 'versions/26.3-Fabric'
BUILD = ROOT / 'build'
DIST = ROOT / 'dist'
NAME = 'qinglan-renderer-1.2.1+mc26.3.jar'
API = SOURCE / 'mods/fabric-api-0.164.0+26.3.jar'
JDK = Path(os.environ.get('JAVA_HOME') or subprocess.check_output(['/usr/libexec/java_home'], text=True).strip())


def libraries():
    paths = [SOURCE / '26.3-Fabric.jar']
    for lib in json.loads((SOURCE / '26.3-Fabric.json').read_text())['libraries']:
        path = lib.get('downloads', {}).get('artifact', {}).get('path')
        if not path:
            group, artifact, version, *extra = lib['name'].split(':')
            path = '/'.join([group.replace('.', '/'), artifact, version,
                             '-'.join([artifact, version] + extra) + '.jar'])
        target = GAME / 'libraries' / path
        if target.is_file() and target not in paths:
            paths.append(target)
    return paths


def compile_java(source, output, extra=()):
    deps = BUILD / 'deps'
    deps.mkdir(parents=True, exist_ok=True)
    paths = libraries() + list(extra)
    with zipfile.ZipFile(API) as jar:
        for name in jar.namelist():
            if name.startswith('META-INF/jars/') and name.endswith('.jar'):
                target = deps / Path(name).name
                target.write_bytes(jar.read(name))
                paths.append(target)
    subprocess.run([str(JDK / 'bin/javac'), '--release', '25', '-encoding', 'UTF-8', '-proc:none',
                    '-cp', os.pathsep.join(map(str, paths)), '-d', str(output),
                    *map(str, sorted(source.rglob('*.java')))], check=True)


def archive(source, output):
    with zipfile.ZipFile(output, 'w', compression=zipfile.ZIP_DEFLATED) as jar:
        for path in sorted(source.rglob('*')):
            if path.is_file() and not path.name.startswith('.'):
                jar.write(path, path.relative_to(source).as_posix())


def main():
    src = ROOT / 'src/main'
    BUILD.mkdir(exist_ok=True)
    DIST.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        classes = Path(tmp) / 'classes'
        shutil.copytree(src / 'resources', classes)
        shutil.copy2(ROOT / 'LICENSE', classes / 'LICENSE')
        from bake import bake
        shutil.copy2(bake(), classes / "metal/vanilla.json")
        compile_java(src / 'java', classes)
        dylib = classes / 'metal/libQinglanMetal.dylib'
        subprocess.run(['xcrun', 'clang', '-arch', 'arm64', '-mmacosx-version-min=14.0',
                        '-O3', '-dynamiclib', '-fobjc-arc', '-fvisibility=hidden', '-Wall', '-Wextra',
                        '-I' + str(JDK / 'include'), '-I' + str(JDK / 'include/darwin'),
                        '-framework', 'Foundation', '-framework', 'Metal', '-framework', 'MetalFX', '-framework', 'QuartzCore', '-install_name', '@rpath/' + dylib.name,
                        str(src / 'native/Backend.m'), '-o', str(dylib)], check=True)
        subprocess.run(['codesign', '--force', '--sign', '-', str(dylib)], check=True)
        archive(classes, Path(tmp) / NAME)
        (Path(tmp) / NAME).replace(DIST / NAME)
    digest = hashlib.sha256((DIST / NAME).read_bytes()).hexdigest()
    (DIST / 'SHA256SUMS').write_text(f'{digest}  {NAME}\n')
    print(digest, NAME)


if __name__ == '__main__':
    main()
