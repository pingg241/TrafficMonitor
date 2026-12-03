# TrafficMonitor（Zig 版）

用 Zig 重写的网速悬浮窗。旧的 C++/MFC 代码还在仓库里，没有删除。

## 构建

需要 Zig 0.17.1。在任何系统上都能交叉编译出 Windows 程序：

```
zig build                          # 调试版，带内存泄漏检查
zig build -Doptimize=ReleaseSmall  # 发布版
zig build -Dtest-plugins=true      # 同时构建自检用的测试插件（放到 zig-out/bin/plugins）
```

生成的程序在 `zig-out/bin/TrafficMonitor.exe`。

## 测试

```
zig build test --summary all                                       # 核心逻辑，本机运行
zig build test -Dtest-target=x86_64-windows-gnu -fwine --summary all # 含 Windows 层，用 Wine 运行
zig build test -Dtest-filter=snap                                  # 只跑名字匹配的测试
```

每个源文件编译成单独的测试程序：一个文件编译失败或测试崩溃，其余文件照常运行。

## 和旧版相比

- 网速：改用 64 位计数器（`GetIfTable2`），不再在 4 GB 处回绕；按网卡分别求差，一块网卡重置不会把总数清零；
  “自动”只统计物理网卡，不再把 WFP/QoS 过滤层重复计算；计时用单调时钟，改系统时间不会出现尖峰。
- 界面：圆角半透明面板，跟随系统深浅色和强调色，带最近 60 秒的速度曲线，可选 CPU/内存条，支持每显示器 DPI。
- 贴边：拖动时吸附到屏幕和工作区边缘；停靠在屏幕外侧边缘（没有任务栏、不与其他显示器相邻）时自动收起成一条细线，鼠标移上去滑出。
- 流量统计：月历视图按每天流量深浅着色，悬停看当天上传/下载；年视图每月一根柱（下载+上传叠放），点柱子进入该月。
  方向键/PageUp/PageDown 翻页，Home 回到今天，↑/↓ 切换月/年，Esc 关闭；一周从哪天开始跟随系统区域设置。
- 插件：直接加载旧版的 64 位插件 DLL（放在程序目录的 `plugins` 文件夹里，不用重新编译），支持到插件接口第 8 版。
  按插件声明的版本只调用它有的函数；每次调用插件都在异常保护里进行，插件崩溃（访问违例、C++ 异常等）只会让这个插件被停用，
  程序继续运行，它的行在窗口里消失，菜单里标为“出错已停用”，“关于此插件”里能看到崩在哪个函数。
  插件项目显示在网速下方，每项一行；可在右键菜单“插件”里逐项显示/隐藏、运行插件自己的命令、打开选项、禁用插件。
  禁用列表沿用旧版的 `[config] plugin_disabled`，隐藏的项目记在 `[zig] plugin_hidden_items`。
- 配置：继续读写原来的 `config.ini` 和 `history_traffic.dat`，新增选项放在 `[zig]` 节里。

## 真机 Windows 测试（GitHub Actions）

`.github/workflows/zig-windows.yml` 在 windows-latest 上跑全部单元测试（每个模块单独列出结果）、构建 Debug 和 ReleaseSmall，
再用 `TrafficMonitor.exe --smoke-test <目录>` 启动真实窗口自检（显示、切换详细信息、150% DPI、贴边收起和滑出、切换主题，退出时检查泄漏）。
还会用 MSVC 编译测试插件（正常、访问违例、抛 C++ 异常、第 1 版接口、GDI 绘制）和旧的 PluginDemo，放进 `plugins` 后由自检逐个检查。
前一步失败不影响后面的步骤。只在手动触发或提交信息含 `[windows-ci]`（里程碑完成）时运行。
