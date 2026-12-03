# TrafficMonitor（Zig 版）

用 Zig 重写的网速悬浮窗。旧的 C++/MFC 代码还在仓库里，没有删除。

## 构建

需要 Zig 0.17.1。在任何系统上都能交叉编译出 Windows 程序：

```
zig build                          # 调试版，带内存泄漏检查
zig build -Doptimize=ReleaseSmall  # 发布版
zig build -Dtest-plugins=true      # 同时构建自检用的测试插件（放到 zig-out/bin/plugins）
zig build -Dversion=2.1.0          # 指定写进程序的版本号（默认取 build.zig.zon），格式不对时直接报错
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
- 界面：圆角半透明面板，带柔和阴影和一圈细微高光（Win10/11 都一样，靠逐像素透明画出来，不依赖系统的圆角），
  跟随系统深浅色和强调色；上下行前面是带颜色的小标签，最近 60 秒的速度画成平滑曲线，可选 CPU/内存条，支持每显示器 DPI。
- 贴边：拖到屏幕边缘附近松手，窗口带一点弹性地吸过去（碰到屏幕边缘会弹回，不会冲出屏幕）；往屏幕外拖时有橡皮筋阻力，松手弹回。
  停靠在屏幕外侧边缘（没有任务栏、不与其他显示器相邻）后，面板缩成贴在边上的“半个点”（一个胶囊，一半在屏幕外），
  胶囊上的小竖条在有流量时变成下载/上传的颜色，流量状态变化时亮一下就停，平时不跑任何动画计时器。
  鼠标在胶囊上停 0.15 秒，胶囊先鼓一下再展开成面板；鼠标离开 0.6 秒后再收起。拖到边上松手会直接收起。
  面板和胶囊之间的变形每一帧都是一次 `UpdateLayeredWindow`（位置、大小、内容一起换），不会闪黑框。
  动画按经过的时间计算位置，计时器晚到只会少一帧、不会变慢；Windows 关掉“动画效果”时直接跳到结束位置。
  拖到另一块 DPI 不同的屏幕上时，松手后才换成那块屏幕的大小。
- 预览图：`TrafficMonitor.exe --render-preview <目录>` 用假数据把面板（深浅色）、收起过程和胶囊的几种状态画成 PNG。
- 流量统计：月历视图按每天流量深浅着色，悬停看当天上传/下载；年视图每月一根柱（下载+上传叠放），点柱子进入该月。
  方向键/PageUp/PageDown 翻页，Home 回到今天，↑/↓ 切换月/年，Esc 关闭；一周从哪天开始跟随系统区域设置。
- 插件：直接加载旧版的 64 位插件 DLL（放在程序目录的 `plugins` 文件夹里，不用重新编译），支持到插件接口第 8 版。
  按插件声明的版本只调用它有的函数；每次调用插件都在异常保护里进行，插件崩溃（访问违例、C++ 异常等）只会让这个插件被停用，
  程序继续运行，它的行在窗口里消失，菜单里标为“出错已停用”，“关于此插件”里能看到崩在哪个函数。
  插件项目显示在网速下方，每项一行；可在右键菜单“插件”里逐项显示/隐藏、运行插件自己的命令、打开选项、禁用插件。
  禁用列表沿用旧版的 `[config] plugin_disabled`，隐藏的项目记在 `[zig] plugin_hidden_items`。
- 插件保护：同一个插件连续栈溢出也能接住（每次溢出后重新设置线程栈的保护页）；出过错的插件之后任何函数都不再调用，退出时也一样。
  Wine 不支持接住栈溢出（第一次就会结束进程），所以本地用 Wine 跑自检时不要放栈溢出测试插件，这项只在真机 CI 上验证。
- 崩溃报告：程序自己的代码出错时，在配置目录写 `crash.log`（时间、异常代码、出错的模块和偏移）和 `TrafficMonitor.dmp`（可用调试器打开的转储）。
- 任务栏窗口：右键菜单“任务栏窗口”里打开。Windows 10 及更早的任务栏上嵌在任务按钮区右侧（把按钮区缩短让出位置，
  资源管理器重新排布按钮后会再缩一次，关闭时恢复原宽度）；Windows 11 上放在通知区左边，或在图标居中时放在最左侧/开始按钮旁。
  资源管理器重启后自动回到新的任务栏；找不到任务栏或嵌入失败时变成右下角的小浮窗。
  可显示上传、下载、总速度、CPU、内存、今日流量和任意插件项目，文字颜色跟随任务栏的深浅色。
  沿用旧版 `[task_bar]` 里的显示项目、左侧显示、单行排列、间距、偏移、Win11 小组件/时钟留空和双击动作等设置。
- CPU 温度：右键菜单“CPU 温度”里打开，显示在 CPU 条后面（如 `23%  47°C`），也可加到任务栏窗口；超过设定温度时托盘提醒
  （降温后再超过、且间隔 10 分钟以上才再提醒）。沿用旧版 `[general] hardware_monitor_item` 和 `[notify_tip] cpu_temperature_tip_*`。
  读 CPU 温度要用驱动，用的是 [PawnIO](https://pawnio.eu)（签名驱动，只运行签名的小模块，没有旧版 WinRing0 那种任意读写物理内存的漏洞）：
  - 驱动由用户自己安装：没装时菜单里是“获取 PawnIO 驱动…”，只是打开 pawnio.eu，程序不下载、不安装驱动。
  - 装好后点一次“允许读取温度…”：弹一次 UAC，建一个计划任务 `TrafficMonitor\SensorHelper-<用户SID>`，
    以后程序不用管理员权限，用 `schtasks /Run` 启动这个任务，由它以管理员身份运行 `TrafficMonitor.exe --sensor-helper`。
    “不再读取温度”删除这个任务（同样一次 UAC）。程序换了位置时菜单提示重新允许。
  - 助手和程序之间用命名管道 `\\.\pipe\TrafficMonitorSensor-<SID>` 传固定 32 字节的请求和回复，管道只允许本用户和 SYSTEM 打开、
    拒绝远程连接、只有一个实例；程序连上后核对管道另一端就是同一个 exe；格式不对的请求直接断开那个连接。助手空闲 1 分钟自己退出。
  - 助手只加载 `pawnio` 文件夹里的 `IntelMSR.bin`（Intel，读温度 MSR）或 `AMDFamily17.bin`（AMD 17h 及以后，读 SMN 温度寄存器），
    加载前核对 SHA-256（写死在 `src/core/sensor.zig`）。这些模块来自 PawnIO.Modules 0.2.11 发布包，LGPL 2.1，
    原样放在 `third_party/pawnio-modules`（含许可证和源码地址）。驱动本身不随程序分发，程序只通过它公开的 IOCTL 接口调用。
  - 没有驱动或读取失败时，退而读 ACPI 热区（`\Thermal Zone Information(*)\Temperature`，很多机器上不准或没有），菜单里会注明。
- 在线更新：查的是本项目 pingg241/TrafficMonitor 在 GitHub 上的最新正式版本（`api.github.com/repos/pingg241/TrafficMonitor/releases/latest`），
  在后台线程里查，不卡界面；版本号按 `主.次.修订` 比较（如 `v2.1.0`），版本号默认取 `build.zig.zon`，发布时由标签决定（见下面“发布”）。
  右键菜单“更新”里可以立即检查、开关“启动时自动检查”（沿用旧版 `[general] check_update_when_start`，每天最多查一次）。
  有新版本时：自动检查只在托盘提示一次（同一个版本不重复提示，点提示打开下载页），菜单里多出“下载新版本 …”；手动检查弹窗询问是否打开下载页。
  程序不下载、不替换自己，只用浏览器打开发布页面，并且只打开 `https://github.com/pingg241/TrafficMonitor/releases/...` 这样的地址，
  别的地址（被篡改的回复等）一律不打开。还没发布过版本时提示“还没有发布过新版本”。
- 配置：继续读写原来的 `config.ini` 和 `history_traffic.dat`，新增选项放在 `[zig]` 节里。

## 真机 Windows 测试（GitHub Actions）

`.github/workflows/zig-windows.yml` 在 windows-latest（Windows 11 式任务栏）和 windows-2022（经典任务栏）上各跑一遍：全部单元测试（每个模块单独列出结果）、构建 Debug 和 ReleaseSmall，
再用 `TrafficMonitor.exe --smoke-test <目录>` 启动真实窗口自检（显示、切换详细信息、150% DPI、贴边收起和滑出、切换主题，退出时检查泄漏）。
还会用 MSVC 编译测试插件（正常、访问违例、抛 C++ 异常、两个栈溢出、第 1 版接口、GDI 绘制）和旧的 PluginDemo，放进 `plugins` 后由自检逐个检查。
自检也打开任务栏窗口，检查它嵌进任务栏、任务按钮区让出位置、靠左和单行布局，Debug 那一轮还会结束资源管理器，
检查窗口回到新的任务栏（只在 CI 里这样做，环境变量 `TM_SMOKE_RESTART_EXPLORER=1`）。
自检 60 秒没有进展时自己打印主线程调用栈并退出（退出码 4），每轮最多跑 5 分钟。
自检还会打开 CPU 温度：程序启动假的助手（`--sensor-helper --fake-sensor`，固定 42.5°C）并通过管道读到温度，再发一个格式错误的请求，
检查助手只断开这个连接、接着照常服务下一个。
“Sensor helper access”一步建一个临时本地用户，检查它连不上 runner 用户的助手管道，而 runner 自己能读到（`--sensor-probe <SID>`）。
“CPU temperature through PawnIO”一步在 CI 虚拟机上静默安装 PawnIO（只在 CI 里，用户的机器上从不由程序安装），
用 `--pawnio-test` 检查驱动能运行签名的 Echo 模块，再用 `--register-sensor-task` 走一遍菜单里的建任务流程、启动任务、读温度，
最后 `--remove-sensor-task` 删除。虚拟机可能不开放温度寄存器，读不到时只记警告。
“Update check”一步用 `--update-test <owner>/<repo>` 真的去问 GitHub：本项目（没发布版本时返回 404 也算正常）和原项目（读出它的最新版本，应判断为不比本版新）；
GitHub 对共享 IP 限流（403）只记警告。自检里也会模拟“有新版本”“地址不可信”“没有版本”几种回复，并真的发起一次检查、再取消一次。
自检里的贴边部分：收起成胶囊、再展开、松手吸附到边上并收起，各检查窗口最终位置和大小；
然后在收起状态下每 0.4 秒改变一次流量，量 4 秒内进程用了多少 CPU（要求低于 10%），再量空闲时的 CPU（低于 5%），
并确认收起后没有动画计时器在跑；最后模拟关掉系统动画，检查收起和展开都直接到位。
“Render preview and capsule CPU”一步用 `--render-preview` 出预览图（放进构建产物），并把自检量到的 CPU 打印出来。
`TrafficMonitor.exe --crash-test <目录>` 故意崩溃一次，CI 检查 `crash.log` 和转储都写出来了。
前一步失败不影响后面的步骤。只在手动触发或提交信息含 `[windows-ci]`（里程碑完成）时运行。

## 发布（GitHub Actions）

`.github/workflows/zig-release.yml` 负责发布，只用工作流自带的 `GITHUB_TOKEN`：

- 推送 `v*` 标签（如 `git tag v2.1.0 && git push origin v2.1.0`）就发布这个版本，并标为最新版本（latest），
  在线更新查的正是它；带后缀的标签（如 `v2.1.0-beta.1`）发成预发布版本，在线更新不会提示。
- 也可以在 Actions 页选 “Zig release” → “Run workflow”，填一个已经存在的标签；默认只建草稿，取消勾选 draft 才正式发布。
- 先检查标签：格式必须是在线更新能比较的版本号（`v` 加 1 到 4 段数字，可带 `-后缀`），每段不超过 65535；
  这个标签还没有任何发布（包括草稿），已有就直接失败，不会覆盖。同一个标签同时只跑一次。
- 然后在标签指向的提交上完整跑一遍上面的 Windows 测试（两种 runner，版本号用标签的），每一步都会跑完，任何一步失败就不发布。
- 测试全过后构建 ReleaseSmall x64，核对 exe 的文件版本就是标签的版本，打包成 `TrafficMonitor-<标签>-x64.zip`
  （程序、`pawnio` 模块及其 LGPL 许可证、项目许可证、说明），另附 `SHA256SUMS.txt`。
  发布说明取 `.github/release-notes/<标签>.md`（没有就用一句默认说明），后面附上 SHA-256。
- 正式发布后再把附件下载回来核对 SHA-256，确认 GitHub 的最新版本就是这个标签，
  并编一个 1.0.0 版的程序真的去检查更新，必须提示有新版本（被限流只记警告）。
- 写进程序的版本号来自 `-Dversion`，同时写进 exe 的文件版本信息和插件看到的版本（`GetVersion`）。
