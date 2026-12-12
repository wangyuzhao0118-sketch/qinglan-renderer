import java.awt.FileDialog;
import java.awt.Frame;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.*;
import java.util.zip.*;
import javax.swing.JOptionPane;

/** Standalone offline packager. Only the rendered mod payload goes into the output. */
public final class Setup {
    private static final String TITLE = "Qinglan Metal · Minecraft 26.3";
    private static final Path SELF = locate();
    private static Path locate() {
        try { return Path.of(Setup.class.getProtectionDomain().getCodeSource().getLocation().toURI()); }
        catch (Exception e) { throw new IllegalStateException(e); }
    }
    private static String resource(String name) throws IOException {
        try (var in = Setup.class.getResourceAsStream("/"+name)) {
            if (in==null) throw new IOException("Missing package entry " + name);
            return new String(in.readAllBytes(), StandardCharsets.UTF_8).strip();
        }
    }
    private static String digest(Path file) throws Exception {
        var hash=MessageDigest.getInstance("SHA-256");
        try (var input=new java.security.DigestInputStream(Files.newInputStream(file),hash)) {
            input.transferTo(OutputStream.nullOutputStream());
        }
        return HexFormat.of().formatHex(hash.digest());
    }
    private static Path findClient(Path game,String hash,long size) throws Exception {
        var versions=game.resolve("versions");
        if (Files.isDirectory(versions)) try(var dirs=Files.list(versions)) {
            for(var dir:dirs.toList()) {
                Path file=dir.resolve(dir.getFileName()+".jar");
                if(Files.isRegularFile(file) && Files.size(file)==size && digest(file).equals(hash))return file;
            }
        }
        throw new IOException("未找到原版 26.3 客户端。请先启动游戏一次，再选择包含 versions 和 libraries 的目录。");
    }
    private static void add(ZipOutputStream out,String name,InputStream in) throws IOException {
        try(in) {
            var entry=new ZipEntry(name);
            entry.setTime(946684800000L);
            out.putNextEntry(entry);
            in.transferTo(out);
            out.closeEntry();
        }
    }
    private static Path generate(Path game,Path output) throws Exception {
        if(!System.getProperty("os.name").startsWith("Mac") || !"aarch64".equals(System.getProperty("os.arch")))
            throw new IOException("需要 Apple Silicon Mac 和 arm64 Java 25 或更新版本。");
        var info=resource("package-info.txt").lines().toList();
        Path target=output.resolve(info.getFirst());
        if(Files.exists(target,LinkOption.NOFOLLOW_LINKS))
            throw new IOException("文件已经存在，请更换输出目录。\n" + target);
        var entries=resource("setup-dependencies.sha256").lines().toList();
        var client=findClient(game,entries.getFirst().substring(0,64),Long.parseLong(info.get(1)));
        List<Path> paths=new ArrayList<>(List.of(SELF,client));
        for(String entry:entries.subList(1,entries.size())) {
            var lib=game.resolve("libraries").resolve(entry.substring(66));
            if(!Files.isRegularFile(lib) || !digest(lib).equals(entry.substring(0,64)))
                throw new IOException("依赖文件缺失或版本不匹配，请用启动器补全 26.3 依赖。\n" + lib);
            paths.add(lib);
        }
        StringJoiner cp=new StringJoiner(File.pathSeparator);
        for(Path p:paths) {
            if(p.toString().contains(File.pathSeparator))throw new IOException("Java 类路径不能含有冒号。\n"+p);
            cp.add(p.toString());
        }
        Files.createDirectories(output);
        var scratch=Files.createTempDirectory(output,".qinglan-");
        try {
            var table=scratch.resolve("vanilla.json");
            var java=Path.of(System.getProperty("java.home"),"bin","java");
            var child=new ProcessBuilder(java.toString(),"--enable-native-access=ALL-UNNAMED",
                "-cp",cp.toString(),"Bake",client.toString(),table.toString())
                .directory(scratch.toFile()).inheritIO().start();
            if(child.waitFor()!=0 || !Files.isRegularFile(table))
                throw new IOException("本机着色器生成失败，请从终端运行打包工具查看错误。");
            var tmp=scratch.resolve("output.jar");
            try(var in=new ZipFile(SELF.toFile());
                var out=new ZipOutputStream(Files.newOutputStream(tmp,StandardOpenOption.CREATE_NEW))) {
                for(var entry:in.stream().filter(e->e.getName().startsWith("payload/") && !e.isDirectory()).toList())
                    add(out,entry.getName().substring(8),in.getInputStream(entry));
                add(out,"metal/vanilla.json",Files.newInputStream(table));
            }
            Files.move(tmp,target);
            return target;
        } finally {
            try(var files=Files.walk(scratch)) {
                for(var p:files.sorted(Comparator.reverseOrder()).toList())Files.deleteIfExists(p);
            }
        }
    }
    public static void main(String[] args) {
        if(args.length>2 || (args.length>0 && args[0].equals("--help"))) {
            System.out.println("java -jar "+SELF.getFileName()+" <minecraft-directory> [output-directory]");
            return;
        }
        boolean gui=args.length==0;
        try {
            Path game, output;
            if(gui) {
                System.setProperty("apple.awt.fileDialogForDirectories","true");
                var chooser=new FileDialog((Frame)null,"选择包含 versions 和 libraries 的 Minecraft 目录",FileDialog.LOAD);
                chooser.setDirectory(System.getProperty("user.home")+"/Library/Application Support");
                chooser.setVisible(true);
                chooser.dispose();
                if(chooser.getFile()==null)return;
                game=Path.of(chooser.getDirectory(),chooser.getFile());
                output=SELF.getParent();
            } else {
                game=Path.of(args[0]);
                output=args.length>1 ? Path.of(args[1]) : SELF.getParent();
            }
            var result=generate(game.toAbsolutePath().normalize(),output.toAbsolutePath().normalize());
            var message="已生成模组，和 Fabric API 一起放入 26.3 Fabric 实例的 mods 目录。\n"+result;
            System.out.println(message);
            if(gui)JOptionPane.showMessageDialog(null,message,TITLE,JOptionPane.INFORMATION_MESSAGE);
        } catch (Exception e) {
            System.err.println(e);
            if(gui)JOptionPane.showMessageDialog(null,e.getMessage(),TITLE,JOptionPane.ERROR_MESSAGE);
            System.exit(1);
        }
    }
}
