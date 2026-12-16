# Uranus (天王星)

原生 macOS 顶部状态栏 AI Agent 启动器（纯 Swift + SwiftUI + AppKit，零第三方依赖）。

## 功能特点

- 驻留 macOS 顶部菜单栏（`LSUIElement`，不占 Dock 栏），点击展开悬浮面板
- 统一管理 `.zsh` 脚本启动（如 Claude / Antigravity 的 VIRCS 代理脚本）与原生 `.app` 启动（如 ChatGPT / DeepSeek Harness）
- 实时感知运行状态与运行时长：点击已运行项直接置顶聚焦；悬停支持**安全重启**（先优雅退出待进程释放再重拉）与**优雅退出**
- 内置 VIRCS 本地代理探活与链路测速抽屉（支持美国出口与 Google 204 延迟检测）
- 应用内可视化**偏好设置**（原生文件选择、`.app` Bundle ID 自动识别、新增/编辑/排序/删除）与内嵌**启动日志查看器**
- 面板内快捷键 `1`–`9` / `↑ ↓ + Enter` / `Esc`，支持开机自启

## 目录结构

```text
Uranus/
├── Package.swift                        # SwiftPM 清单（macOS 14+）
├── Sources/Uranus/
│   ├── UranusApp.swift                  # 应用入口与单实例保护
│   ├── StatusBarController.swift        # 顶部状态栏图标、悬浮 NSPanel 与快捷键
│   ├── UranusPanelView.swift            # 主面板、Agent 卡片与 VIRCS 遥测抽屉
│   ├── SettingsAndLogsViews.swift       # 应用内可视化偏好设置与日志查看器
│   ├── ProcessEngine.swift              # 进程监测、统一启动/安全重启与代理探活
│   ├── AgentIcons.swift                 # 矢量星环状态栏图标与单色几何图标
│   ├── Models.swift                     # 配置模型与路径定义
│   └── Theme.swift                      # 三色极简视觉主题与触觉反馈
└── scripts/
    ├── make_icon.swift                  # 生成 AppIcon.icns
    ├── bundle.sh                        # 快速本地编译打包为 build/Uranus.app
    └── package_release.sh               # 编译 Universal 双架构版并生成 dist/ 分发包
```

## 环境要求

- macOS 14.0+
- Xcode Command Line Tools（`xcode-select --install`）

## 本地构建与安装

在项目根目录下执行：

```zsh
# 编译并生成 build/Uranus.app
zsh scripts/bundle.sh

# 安装到应用程序并启动
rm -rf /Applications/Uranus.app && cp -R build/Uranus.app /Applications/Uranus.app
open /Applications/Uranus.app
```

如需打包 Apple Silicon + Intel 通用分发包（输出到 `dist/`）：

```zsh
zsh scripts/package_release.sh
```

## 运行时数据目录

- 配置文件：`~/Library/Application Support/Uranus/config.json`（推荐直接在应用内「设置」修改）
- 启动日志：`~/Library/Logs/Uranus/<agent-id>.log`（可在应用内「日志」查看）
