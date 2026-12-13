"""Wrap the local build in an offline installer. Never publish dist/ or game libraries."""
from pathlib import Path
import hashlib, os, subprocess, tempfile, zipfile
from build import ROOT, GAME, SOURCE, JDK, BUILD, NAME, DIST

TOOLS = ROOT / 'tools'
OUTPUT = ROOT / 'release'
SETUP = NAME.removesuffix('.jar').replace('+','-') + '-setup.jar'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    mod = DIST / NAME
    if digest(mod) != (DIST / 'SHA256SUMS').read_text().split()[0]:
        raise ValueError('Local mod checksum mismatch')
    client = SOURCE / '26.3-Fabric.jar'
    dependencies = TOOLS / 'setup-dependencies.sha256'
    cp = []
    for entry in dependencies.read_text().splitlines():
        expected, path = entry.split('  ', 1)
        file = client if path == 'CLIENT' else GAME / 'libraries' / path
        if digest(file) != expected:
            raise ValueError(f'Unexpected dependency {file.name}')
        cp.append(file)
    OUTPUT.mkdir(exist_ok=True)
    BUILD.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as temp:
        tmp = Path(temp)
        classes = tmp / 'classes'
        subprocess.run([JDK / 'bin/javac', '--release', '25', '-encoding', 'UTF-8', '-proc:none',
                        '-cp', os.pathsep.join(map(str, cp)), '-d', classes,
                        TOOLS / 'Setup.java', TOOLS / 'Bake.java',
                        ROOT / 'src/main/java/dev/qinglan/metal/Program.java'], check=True)
        setup = tmp / SETUP
        with zipfile.ZipFile(mod) as original, zipfile.ZipFile(setup, 'w', zipfile.ZIP_DEFLATED) as out:
            out.writestr('META-INF/MANIFEST.MF', 'Manifest-Version: 1.0\r\nMain-Class: Setup\r\n\r\n')
            if original.read('LICENSE') != (ROOT / 'LICENSE').read_bytes():
                raise ValueError('Rebuild the mod with the current license before packaging')
            out.writestr('LICENSE', original.read('LICENSE'))
            out.writestr('package-info.txt', f'{NAME}\n{client.stat().st_size}\n')
            out.write(dependencies, dependencies.name)
            for entry in sorted(classes.rglob('*.class')):
                out.write(entry, entry.relative_to(classes))
            resources = {'LICENSE', 'fabric.mod.json', 'qinglan-metal.mixins.json', 'metal/Motion.metal',
                         'metal/Qinglan.metal', 'metal/libQinglanMetal.dylib',
                         'assets/qinglan_metal/lang/en_us.json', 'assets/qinglan_metal/lang/zh_cn.json'}
            for name in original.namelist():
                if name == 'metal/vanilla.json':
                    continue
                if name not in resources and not (name.startswith('dev/qinglan/metal/') and name.endswith('.class')):
                    raise ValueError(f'Unexpected file in local build: {name}')
                out.writestr('payload/' + name, original.read(name))
        # Require the packaged tool to regenerate every file of the tested mod before release.
        verify = tmp / 'offline check'
        subprocess.run([JDK / 'bin/java', '-jar', setup, GAME, verify], check=True)
        with zipfile.ZipFile(mod) as original, zipfile.ZipFile(verify / NAME) as generated:
            if sorted(original.namelist()) != sorted(generated.namelist()):
                raise ValueError('Unexpected file list')
            for name in original.namelist():
                if original.read(name) != generated.read(name):
                    raise ValueError(f'Local and packaged builds differ: {name}')
            print(f'PASS all {len(original.namelist())} mod entries match')
        setup.replace(OUTPUT / SETUP)
    checksum = f'{digest(OUTPUT / SETUP)}  {SETUP}\n'
    (OUTPUT / 'SHA256SUMS').write_text(checksum)
    print(checksum, end='')


if __name__ == '__main__':
    main()
