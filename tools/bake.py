import os,subprocess,hashlib
from build import ROOT,BUILD,SOURCE,JDK,libraries

def bake():
    java = ROOT / 'tools/Bake.java'
    key = ROOT / 'src/main/java/dev/qinglan/metal/Program.java'
    jar = SOURCE / '26.3-Fabric.jar'
    cp = [p for p in libraries() if 'natives-' not in str(p) or 'macos-arm64' in str(p) or '/jtracy/' in str(p)]
    out = BUILD / 'bake'
    out.mkdir(parents=True, exist_ok=True)
    target = out / 'vanilla.json'
    stamp = out / 'stamp'
    digest = hashlib.sha256(java.read_bytes()+key.read_bytes()+jar.read_bytes()).hexdigest()
    if target.exists() and stamp.exists() and stamp.read_text()==digest: return target
    paths = os.pathsep.join(map(str,[out,*cp]))
    subprocess.run([JDK/'bin/javac','-cp',paths,'-proc:none','-d',out,java,key],check=True)
    native = SOURCE / 'natives-macos-arm64/lwjgl/3.4.3-snapshot/arm64'
    subprocess.run([JDK/'bin/java','--enable-native-access=ALL-UNNAMED','-Dorg.lwjgl.librarypath='+str(native),
                    '-cp',paths,'Bake',jar,target],cwd=out,check=True)
    stamp.write_text(digest)
    return target

if __name__=='__main__': bake()
