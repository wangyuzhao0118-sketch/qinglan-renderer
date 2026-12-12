"""Launch a disposable windowed instance. No launcher credentials or player saves needed."""
import argparse
import fcntl
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path
import re
import time
from build import ROOT, BUILD, GAME, SOURCE, API, NAME, DIST, JDK, archive, libraries, compile_java

parser = argparse.ArgumentParser()
parser.add_argument('--validate',action='store_true',help='Enable the Apple Metal validation layer')
parser.add_argument('--oit',action='store_true',help='Exercise high-quality translucent surfaces')
parser.add_argument('--installed',action='store_true',help='Use isolated HMCL mod files and graphics settings')
parser.add_argument('--large',action='store_true',help='Request a 1920x1080 logical-pixel test window on Retina')
args=parser.parse_args()
env=os.environ.copy()
if args.validate: env['MTL_DEBUG_LAYER']='1'
BUILD.mkdir(exist_ok=True)
lock = (BUILD / 'smoke.lock').open('w')
fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
run = BUILD / 'smoke'
mods = run / 'mods'
mods.mkdir(parents=True,exist_ok=True)
with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
    classes = Path(tmp)
    compile_java(ROOT / 'tests', classes, [DIST / NAME])
    (classes / 'fabric.mod.json').write_text(json.dumps(dict(schemaVersion=1, id='qinglan_metal_check',
        version='1.0.0', environment='client', mixins=['metal-check.mixins.json'],
        entrypoints={'client':['dev.qinglan.check.Probe']})))
    (classes / 'metal-check.mixins.json').write_text(json.dumps(dict(required=True, package='dev.qinglan.check.mixin',
        compatibilityLevel='JAVA_25', client=['ProbeMixin'], injectors={'defaultRequire':1})))
    archive(classes, mods / 'metal-check.jar')
from install import TARGET
inputs = sorted((TARGET/'mods').glob('*.jar')) if args.installed else (API,DIST/NAME)
if args.installed and {mod.name for mod in inputs} != {NAME,API.name}:
    raise SystemExit('The HMCL mod list has changed. Refusing to load additional jars in the test fixture.')
for mod in inputs:
    shutil.copy2(mod, mods / mod.name)
(run / 'mods.json').write_text(json.dumps({p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in mods.glob('*.jar')}, indent=2))
(run / 'config').mkdir(exist_ok=True)
(run / 'config/qinglan-metal.json').write_text('{"enabled":true,"natural":true}\n')
(run / 'options.txt').write_text('version:5023\npreferredGraphicsBackend:"default"\nrenderDistance:12\nsimulationDistance:5\nmaxFps:65\nenableVsync:false\nfullscreen:false\npauseOnLostFocus:false\nlang:zh_cn\nrenderClouds:"true"\ntutorialStep:none\ninactivityFpsLimit:"minimized"\n')
if args.installed:
    # Exercise installed game quality, mip levels and VSync in an isolated test window.
    settings = (TARGET / 'options.txt').read_text().splitlines()
    overrides = dict(fullscreen='false',exclusiveFullscreen='false',pauseOnLostFocus='false',
                     maxFps=65,tutorialStep='none',inactivityFpsLimit='"minimized"')
    lines = [line for line in settings if line.partition(':')[0] not in overrides]
    lines.extend(f'{k}:{v}' for k,v in overrides.items())
    (run/'options.txt').write_text('\n'.join(lines)+'\n')
if args.oit:
    lines=[line for line in (run/'options.txt').read_text().splitlines()
           if not line.startswith(('graphicsPreset:', 'improvedTransparency:'))]
    (run/'options.txt').write_text('\n'.join(lines)+'\ngraphicsPreset:"custom"\nimprovedTransparency:true\n')
world = run / 'saves/Metal-Test'
if not world.exists():
    # Reuse an existing synthetic test fixture and its seed, never a live world.
    fixture = Path(os.environ.get('QINGLAN_TEST_WORLD',
        GAME / 'qinglan-vulkan/build/smoke-instance/saves/Qinglan-Test')).expanduser()
    if not (fixture / 'level.dat').is_file():
        raise SystemExit('Set QINGLAN_TEST_WORLD to a disposable test world with a level.dat file.')
    shutil.copytree(fixture,world,ignore=shutil.ignore_patterns('players','stats','advancements','session.lock','icon.png'))
(run / 'pass.txt').unlink(missing_ok=True)
shots = run / 'screenshots'
if shots.exists():
    shots.rename(BUILD / ('previous-' + str(time.time_ns())))
cp = [str(p) for p in libraries() if 'natives-' not in str(p) or 'macos-arm64' in str(p) or '/jtracy/' in str(p)]
native = SOURCE / 'natives-macos-arm64/lwjgl/3.4.3-snapshot/arm64'
cmd = [str(JDK/'bin/java'), '-XstartOnFirstThread', '-Xmx3G', '--enable-native-access=ALL-UNNAMED',
    '-Djava.library.path=' + str(native), '-Dorg.lwjgl.librarypath=' + str(native),
    '-Dfabric.gameVersion=26.3','-cp',os.pathsep.join(cp),'net.fabricmc.loader.impl.launch.knot.KnotClient',
    '--version','26.3','--gameDir',str(run),'--assetsDir',str(GAME/'assets'),'--assetIndex','34',
    '--username','MetalTest','--uuid','00000000000040008000000000000071','--accessToken','0',
    '--width',('1920' if args.large else '960'),'--height',('1080' if args.large else '600')]
log = BUILD / 'smoke.log'
print('Launching Metal integration check in', run, flush=True)
with log.open('w') as output:
    try:
        p = subprocess.run(cmd,cwd=run,stdout=output,stderr=subprocess.STDOUT,timeout=190,env=env)
    except subprocess.TimeoutExpired:
        raise SystemExit('Game timed out. See build/smoke.log')
if p.returncode or not (run/'pass.txt').exists():
    print(log.read_text(errors='replace')[-4200:])
    raise SystemExit('Integration check failed, code ' + str(p.returncode))
match = re.search(r'Metal shutdown, (\d+) frames submitted, (\d+) completed',log.read_text(errors='replace'))
if not match or match[1] != match[2] or int(match[1]) < 500:
    raise SystemExit('Incomplete GPU work at shutdown')
if len(list(shots.glob('*.png'))) != 24:
    raise SystemExit('One or more screenshots were not saved')
logs=log.read_text(errors='replace')
shutdown=re.search(r'Metal renderer shutdown, GPU=(.+?), draws=(\d+), passes=(\d+), presents=(\d+), completed=(\d+)/(\d+), translationLibraries=\[\]',logs)
if not shutdown or shutdown[5]!=shutdown[6] or int(shutdown[4])<500 or int(shutdown[2])<5000:
    raise SystemExit('Failed native Metal backend verification')
if args.validate and 'Metal API Validation Enabled' not in logs:
    raise SystemExit('Apple validation layer was not active')
if args.oit and 'improvedTransparency:true' not in (run/'options.txt').read_text():
    raise SystemExit('Improved transparency disabled')
if 'Using graphics backend Metal' not in logs or 'GPU error:' in logs or 'failed assertion' in logs:
    raise SystemExit('Metal backend did not pass verification')
fx=re.search(r'MetalFX spatial (\d+)/(\d+), temporal (\d+)/(\d+), actor draws (\d+), solar updates (\d+)',logs)
if not fx or fx[1]!=fx[2] or fx[3]!=fx[4] or min(int(fx[1]),int(fx[3]))<140 or int(fx[5])==0:
    raise SystemExit('Incomplete MetalFX or actor draw work')
for marker in ('INVENTORY_TEST tabs','ACTOR_TEST draws','BLOCK_TEST updates','SUN_TEST updates','PAN_TEST frames'):
    update=re.search(marker+r'=(\d+)',logs)
    if not update or int(update[1])<1:
        raise SystemExit('Missing integration marker: '+marker)
# Pixel windows in the fixture assume the standard 70-degree FOV at 12 chunks.
check = subprocess.check_output([str(JDK/'bin/java'), '-Djava.awt.headless=true',
    str(ROOT/'tools/CheckShadows.java'), str(shots)], text=True)
with (run/'pass.txt').open('a') as report:
    report.write(check)
    report.write(fx[0] + '\n')
    for entry in re.findall(r'(?:INVENTORY_TEST tabs|FX_TEST mode|SUN_TEST updates|BLOCK_TEST updates|PAN_TEST frames|ACTOR_TEST draws)=.*', logs):
        report.write(entry+'\n')
    report.write(shutdown[0] + '\n')
    report.write(match[0] + '\n')
print((run/'pass.txt').read_text())
