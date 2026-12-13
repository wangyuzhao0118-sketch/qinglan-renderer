# 清岚 · Metal Renderer 1.2.1

> ✨ **许愿使编程** · 本项目的代码由 GPT 完成。我负责许愿，偶尔也负责把创造背包点崩。😂

适用于 Apple Silicon Mac 上的 Minecraft Java 版 26.3。这个 Fabric 客户端模组接管 RenderPearl 图形后端，并包含清岚光影。游戏仍使用原来的世界、逻辑、网络、声音和存档格式。

## 安装

**[下载 1.2.1 离线打包工具](https://github.com/wangyuzhao0118-sketch/qinglan-renderer/releases/tag/v1.2.1)** · [测试结果](VALIDATION.md) · [Build from source](#build-from-source)

![清岚光影实机截图，夕阳与水面反射](docs/07-water.jpg)

需要 Apple Silicon Mac、macOS 14 或更高版本和 arm64 Java 25 或更高版本。已测试 Minecraft Java 26.3、Fabric Loader 0.20.0 和 Fabric API 0.164.0。

1. 用启动器准备 26.3 Fabric 实例，并运行一次，确认客户端和依赖已下载。建议使用单独的实例。
2. 从 Release 下载以 `-setup.jar` 结尾的打包工具，在可写目录中双击打开。选择同时包含 `versions` 和 `libraries` 的 Minecraft 根目录。工具会验证客户端和依赖，在本机生成着色器表。也可在终端运行下方命令。
3. 把生成的 **`qinglan-renderer-1.2.1+mc26.3.jar`** 和 Fabric API 放进实例的 `mods` 目录。打包工具留在外面。升级时先移出旧版清岚。
4. 启动游戏。视频设置中会显示 **Metal · 清岚**，可在 `logs/latest.log` 中查找 `Using graphics backend Metal`。

终端示例假设打包工具位于下载目录，Minecraft 安装在 macOS 默认位置。使用 HMCL 或自定义目录时，替换第二行的路径。

```sh
cd ~/Downloads
java -jar qinglan-renderer-1.2.1-mc26.3-setup.jar "$HOME/Library/Application Support/minecraft"
```

打包工具只需运行一次。默认输出到打包工具所在目录，也可以追加第二个参数指定输出目录。已有同名文件时会停止，不会覆盖存档、设置或现有模组。公开包只含清岚代码和依赖校验值。原版着色器在本机预处理，游戏渲染阶段直接调用 Metal。

## 游戏内控制

| 按键 | 效果 |
| --- | --- |
| K | 开关清岚光影，游戏继续使用 Metal |
| J | 切换自然和流畅画质，开启光影 |
| U | 依次选择原生分辨率、MetalFX 空间超分和 MetalFX 时域超分 |

自然模式提供方块日影、树叶透光、环境遮蔽、雾、泛光和屏幕空间水面反射。反射只使用屏幕上可见的场景，屏幕外物体可能缺失。光影设置自动保存到实例的 `config/qinglan-metal.json`。

## 创造背包修复

1.2.1 修复了打开创造物品栏或翻页显示带附魔闪光的物品时可能发生的闪退。末地水晶等物品使用的普通闪光着色器现已随模组打包。无需关闭闪光、切换画质或修改存档。

[实机物品栏截图](docs/inventory-foil.jpg) · [创造物品栏测试](VALIDATION.md)

## 动态阴影

自然模式按太阳当前角度计算阴影边缘。光照网格记录相邻两个角度下的遮挡方块，按实际方块边界计算明暗并在两次采样之间平滑过渡。镜头在区块交界处走动时，采样范围保留缓冲距离，减少反复切换。树影随风轻动，建筑不会跟着风摆动。

在 32 至 52 格间，近处的三维方块数据逐渐过渡到远处的地形和树冠高度图。低太阳角度下，远处的山体和建筑也能向近景投影。只读取客户端已加载的区块，并分批处理地形变化。

自然模式按有效视距确定光照范围，上限 232 格。在 12 区块视距下，约 152 格开始渐隐，192 格时完全淡出。远景按每列地表和树冠高度估算，悬空平台、桥洞和多层结构可能出现额外遮挡。新加载的地形或大量方块变化可能需要几帧才能补齐阴影。

| 关闭光影 | 自然模式 |
| --- | --- |
| ![关闭光影](docs/distance-off.jpg) | ![自然模式](docs/distance-on.jpg) |

生物投影复用本帧交给渲染器的实体模型、姿态和贴图透明度。标准实体使用 1536×1536 深度图，覆盖镜头附近约 64 格宽的光照区域。游戏未提交的屏幕外模型、第一人称隐藏的玩家身体、部分透明和特殊渲染模型不在此范围内。流畅模式保留基础光影，关闭额外太阳投影。

## MetalFX

默认原生分辨率。U 只切换世界画面的分辨率，手持物品、菜单和 HUD 都在超分完成后按窗口原始尺寸绘制。K 只影响清岚光影。三个选项对应配置文件里的数字 `metalFX`，旧配置缺少该字段时保持原生分辨率。模组保存设置后下次启动仍会记住上次选择。

| 选项 | 世界宽高比例 | 适用场景 |
| --- | --- | --- |
| 0 原生 | 100% | 保留像素细节，默认建议 |
| 1 [空间超分](https://developer.apple.com/documentation/metalfx/mtlfxspatialscaler) | 75% | 高分辨率，避免引入历史帧 |
| 2 [时域超分](https://developer.apple.com/documentation/metalfx/mtlfxtemporalscaler) | 约 67% | 希望减轻细小边缘闪烁，可以接受额外 GPU 开销 |

两种超分直接调用 Apple MetalFX，按设备能力启用。时域模式使用 16 个子像素采样位置、反向深度、相机运动向量和变化区域遮罩。传送、镜头突变、画质变化、跨世界和调整窗口时会重置历史。逐个生物的独立速度没有单独写入，快速移动、透明物和水面可能出现短暂拖影或模糊。此版本没有插帧。时域模式需要 macOS 14.4 或更新版本。

## 卸载与回退

退出游戏，将清岚 JAR 移出 `mods` 即可停用。回退时再放回之前的模组，确保同一实例内只有一个清岚渲染器。切换模组组合前请备份世界。

## 兼容范围

- 目标环境为 arm64 macOS 14 及以上、arm64 JDK 25 及以上、Minecraft 26.3、Fabric Loader 0.20.0 和 Fabric API 0.164.0。实测机型及版本见验证记录。
- 不要与旧清岚光影、Vitrail 等另一个后端一起安装。未测试与 Sodium 或 Iris 并用。依赖 OpenGL、Vulkan 或自定义渲染管线的模组需要单独验证和适配。
- 运行时只加载预先生成的原版 MSL 变体和手写的清岚 MSL。原版贴图和 UI 仍由资源管理器加载。不会执行资源包提供的 GLSL 覆盖，也不支持 Iris 光影包或未收录的自定义着色器。遇到未知管线会报告名称。
- 安装该模组后图形后端固定为 Metal。没有 Vulkan 或 OpenGL 自动回退。显卡统计使用命令缓冲区的起止时间，不能精确区分同一批次内的每个绘制步骤。
- 原版 MSL 由本机游戏文件生成。分享时请使用 Release 中的离线工具。客户端游戏 JAR、贴图、账号和测试世界均未放入发布包。

## 图形路径

1. Fabric Mixin 替换图形设备候选列表并跳过旧后端的预加载。SDL3 建立 Metal 视图，CAMetalLayer 负责显示。
2. `MetalBackend.java` 提供 RenderPearl 设备，`Resources.java`、`Commands.java` 和 `Arena.java` 管理纹理、缓冲区、绘制与回读。游戏多重绘制走原版支持的逐次提交路径。
3. `WorldPass.java` 管理世界、HUD 和超分顺序。`SunGrid.m` 管理近景和地形光照，`Horizon.java` 从客户端区块提取地表高度，`Actors.m` 负责实体阴影，`Scale.m` 和 `Motion.metal` 负责 MetalFX。
4. `src/main/native/Backend.m` 直接使用 Metal 渲染与复制命令，按实际颜色和深度附件缓存管线状态。同一队列在世界绘制后、手持物品和 HUD 之前执行 `Renderer.m` 与 `Qinglan.metal` 的计算和合成。
5. `tools/Bake.java` 在构建时枚举注册表和同名管线的不同变体，利用本地原版的管线定义、着色器编译器和 SPIRV-Cross 生成 MSL 与绑定表。游戏启动时由 Apple Metal 编译器编译 MSL。游戏进程不需要把 OpenGL 或 Vulkan 指令转成 Metal。

## Build from source

Qinglan replaces the RenderPearl backend with native Metal on Apple Silicon. The [release](https://github.com/wangyuzhao0118-sketch/qinglan-renderer/releases/latest) contains an offline packager. Run it with arm64 Java 25+ and point it to the Minecraft root with a local 26.3 client and libraries. Put the resulting mod and Fabric API in a dedicated Fabric instance.

For development, use Python 3.9+, an arm64 JDK 25+ and macOS Command Line Tools with the MetalFX SDK. Set `QINGLAN_GAME_DIR` to your Minecraft root. The build expects the following HMCL layout.

```text
libraries/
versions/26.3-Fabric/
  26.3-Fabric.jar
  26.3-Fabric.json
  mods/fabric-api-0.164.0+26.3.jar
```

```sh
export QINGLAN_GAME_DIR="$HOME/Library/Application Support/minecraft"
python3 tools/build.py
sh tools/test-metal.sh
python3 tools/release.py
```

The local mod is written to `dist/`. The public packager and SHA-256 checksum go to `release/`. The release task runs the packager and compares each generated entry with the local mod. It stops if a file differs.

The optional integration test needs an active macOS graphics session and a disposable 26.3 test world. Set `QINGLAN_TEST_WORLD` to a world directory containing `level.dat` before running `python3 tools/smoke.py --validate --oit`. It works in a local copy under `build/smoke`. The test changes blocks, teleports the test player and takes screenshots. See [validation](VALIDATION.md) for test conditions.

## 许可证

清岚的原创代码和文档采用 [MIT 许可证](LICENSE)，包括已发布的 v1.2.1。Minecraft 的游戏文件、原版着色器及其转换产物和其他第三方内容仍适用各自的许可条款。

本项目由社区独立开发，与 Mojang 或 Microsoft 无隶属关系。
