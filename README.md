# 灵动岛 · DynamicIsland

常驻 MacBook 刘海位置的音乐「灵动岛」：悬停展开，显示封面、歌名、播放进度、七频段律动条和五个播放控制键。

## 三种状态

**A 状态（收起）** 只有状态栏高度，贴在刘海两侧，左边小封面、右边律动条，左右镜像。鼠标移上去即展开。

**B 状态（展开）** 上沿直角贴住屏幕顶部、下沿 26pt 圆角，显示封面、歌名/歌手、播放进度、五个按键。

**C 状态（浮动岛）** 双指下滑从刘海「摘」下来，四角圆角、整体 86% 大小，可拖到任意位置；拖回刘海附近自动吸附回 A。

## 手势与操作

- 鼠标移到岛上 → 展开（B）；移开约 0.2 秒 → 收起（A）
- 双指下滑 → 把岛摘下来（C）
- 双指上滑 → 关闭灵动岛（播完消失动画后只剩刘海位置的一小块热区）
- 关闭后，指针在屏幕顶部 80pt、刘海左右各约 75pt 范围内双指下滑 → 重新打开
- 拖动浮动岛 → 移动位置；靠近刘海（横 50pt、纵 60pt 内）松手 → 吸附回 A
- 右键 → 菜单

右键菜单包含：律动来源 / 重新连接实时频谱 / 打开 Apple Music / 重新对齐到刘海 / 让位时间（1.0–2.3 秒）/ 浮动时始终置顶 / 版本 / 退出。

## 构建与安装

```bash
cd DynamicIsland
./build.sh --install     # 编译并安装到 /Applications
./make-dmg.sh            # 生成 build/DynamicIsland-5.20.dmg
```

也可以双击 `一键安装.command` 或 `一键打包DMG.command`。

构建需要 Xcode 或命令行工具：`xcode-select --install`。

## 权限

首次启动会请求「控制音乐」（自动化）与「录制系统音频」（用于律动条）。

- 自动化被拒：仍能显示部分信息，但播放/随机/收藏无法控制。到「系统设置 → 隐私与安全性 → 自动化」里勾选「音乐」。
- 音频被拒：律动条退回柔和的示意动效。到「隐私与安全性 → 屏幕与系统音频录制」里允许，然后在右键菜单点「重新连接实时频谱」。

## 实现要点

- 纯 AppKit 手绘，无边框 NSPanel 悬浮于菜单栏之上，`LSUIElement` 不占 Dock。
- 收起高度取 `safeAreaInsets.top` / 菜单栏高度；展开 384 × (contentTop + 121)。
- 展开/收起用弹簧积分（刚度 175 / 阻尼 23），带轻微回弹，非匀速。
- 律动条：Core Audio 进程 Tap + 1024 点 FFT，七频段（36–5600Hz），12dB 自动增益窗口，颜色取自封面七段采样。
- 播放信息：AppleScript 优先（音乐 / Spotify，可读写随机与收藏），MediaRemote 兜底所有向系统上报 Now Playing 的播放器（QQ音乐、网易云、酷狗、汽水音乐等）。
- 白名单：右键菜单「上岛的应用」自行选择允许上岛的 App。
- 兜底顺序：系统 Now Playing → 本地 HTTP 接口 → 窗口标题里的「歌名 - 歌手」 → 应用名与图标。白名单里的播放器若不上报 Now Playing（如 Alger Music），先尝试读取它的本地 HTTP 接口（默认端口 30488）获取真实歌名与封面，失败时再用应用名与图标上岛。
- 进度：播放器位置 + 本地时钟插值，只在真实跳变时重对齐。
- 当前版本关闭了「无曲目自动隐藏」：岛始终可见，便于调试。

## 工程结构

```
Sources/
├── main.swift / AppDelegate.swift     入口与生命周期
├── IslandPanel.swift                  悬浮面板
├── ScreenGeometry.swift               刘海与展开尺寸
├── IslandController.swift             状态机、动画、手势、菜单
├── IslandView.swift                   岛体绘制与布局
├── ArtworkView.swift                  封面（模糊过渡）
├── WaveformView.swift                 七根律动条
├── ProgressRowView.swift              播放进度行
├── IslandButton.swift                 图标按钮（滑动/渐变动画）
├── Theme.swift                        颜色与常量
├── NowPlaying.swift                   数据模型
├── NowPlayingService.swift            数据聚合与指令路由
├── ScriptedPlayerBridge.swift         AppleScript 通道
├── MediaRemoteBridge.swift            MediaRemote 通道
├── AudioSpectrumTap.swift             Core Audio 频谱
├── SpectrumProvider.swift             频谱源与回退
└── ArtworkPalette.swift               封面取色
```

## 常见问题

**看不到灵动岛？** 没有音乐在播时会自动隐藏；或者在关闭状态，到刘海位置双指下滑唤醒。

**进度条不走？** 右键看「律动来源」；进度依赖播放器位置信息，Apple Music 走 AppleScript 最完整。

**收藏/随机不生效？** 只对 Apple Music 与 Spotify 生效；流媒体曲目可能不允许修改收藏。
