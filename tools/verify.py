"""Compare the fresh HMCL instance, local release and the integration test."""
import json
import zipfile
import subprocess
import tempfile
from build import BUILD, ROOT, SOURCE, NAME, API, DIST
from install import TARGET, VERSION, digest

meta = json.loads((TARGET / (VERSION + '.json')).read_text())
reference = json.loads((SOURCE / '26.3-Fabric.json').read_text())
assert dict(reference, id=VERSION, jar=VERSION) == meta
assert digest(TARGET / (VERSION + '.jar')) == digest(SOURCE / '26.3-Fabric.jar')
assert set(f.name for f in (TARGET / 'mods').glob('*.jar')) == {NAME, API.name}
manifest = json.loads((BUILD / 'smoke/mods.json').read_text())
report=(BUILD / 'smoke/pass.txt').read_text()
assert report.startswith('PASS') and 'translationLibraries=[]' in report
assert 'Metal renderer shutdown' in report
assert all(f'DISTANCE_TEST z={z} ' in report for z in (96,128,160))
assert 'Using graphics backend Metal' in (BUILD/'smoke.log').read_text()
assert len(list((BUILD/'smoke/screenshots').glob('*.png')))==24
assert (BUILD/'smoke/screenshots/inventory-foil.png').is_file()
assert 'INVENTORY_TEST tabs=' in report and 'foilSlots=' in report
assert all(manifest[p.name] == digest(p) for p in (TARGET / 'mods').glob('*.jar'))
assert digest(DIST / NAME) == digest(TARGET / 'mods' / NAME)
saved=json.loads((TARGET / 'config/qinglan-metal.json').read_text())
assert isinstance(saved['enabled'],bool) and isinstance(saved['natural'],bool) and saved.get('metalFX',0) in [0,1,2]
assert 'MetalFX spatial' in report and 'temporal' in report
assert 'preferredGraphicsBackend:"default"' in (TARGET / 'options.txt').read_text()
assert 'runningDirectory' in json.loads((TARGET / '.hmcl/config/instance-game-settings.json').read_text())['overrideProperties']
with zipfile.ZipFile(TARGET / 'mods' / NAME) as jar:
    assert jar.testzip() is None
    assert json.loads(jar.read('fabric.mod.json'))['id']=='qinglan_renderer'
    programs=json.loads(jar.read('metal/vanilla.json'))
    # The game registers GLINT and GLINT_SPECIAL under the same location.
    # Check both input layouts and the binding, not only the program count.
    item='minecraft:core/item|minecraft:core/item|{ALPHA_CUTOUT=0.1}|'
    suffix='[VertexFormat[Position, Color, UV0, UV1, UV2, Normal]' + ', null'*15 + ']|0'
    plain=programs[item+'[]|'+suffix]
    foil=programs[item+'[GLINT]|'+suffix]
    special=programs[item+'[GLINT, GLINT_SPECIAL]|'+suffix.replace('UV2, Normal','UV2, UV3, Normal')]
    assert 'GlintSampler' not in plain['bindings']
    assert all('GlintSampler' in p['bindings'] and 'GlintSampler' in p['fragment'] for p in (foil,special))
    assert plain['attributes']==foil['attributes']!=special['attributes']
    assert len(programs)==135 and all('vertex main0_out' in p['vertex'] and 'fragment ' in p['fragment'] for p in programs.values())
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        library=jar.extract('metal/libQinglanMetal.dylib',tmp)
        subprocess.run(['codesign','--verify',library],check=True)
        deps=subprocess.check_output(['otool','-L',library],text=True)
        assert 'MetalFX.framework' in deps and 'Metal.framework' in deps and 'QuartzCore.framework' in deps
        assert not any(name in deps.lower() for name in ('opengl.framework','moltenvk','vulkan','spirv','shaderc','spvc'))
        symbols=subprocess.check_output(['nm','-gU',library],text=True)
        import re
        for cls in ['NativeMetal','Mtl']:
            source=(ROOT/'src/main/java/dev/qinglan/metal'/(cls+'.java')).read_text()
            for method in re.findall(r'static native \w+ (\w+)\(',source):
                assert '_Java_dev_qinglan_metal_'+cls+'_'+method+'\n' in symbols, method
    print('PASS native links, signature, JNI entry points, generated MSL programs', len(programs))
    assert not any(x.endswith(('.vsh', '.fsh', '.glsl', '.spv')) or 'Probe' in x for x in jar.namelist())
    assert jar.read('metal/Motion.metal') == (ROOT / 'src/main/resources/metal/Motion.metal').read_bytes()
    assert jar.read('metal/Qinglan.metal') == (ROOT / 'src/main/resources/metal/Qinglan.metal').read_bytes()
print('PASS installed instance, version metadata, isolation, mod hashes, shader source and native settings')
print(digest(TARGET / 'mods' / NAME), NAME)
