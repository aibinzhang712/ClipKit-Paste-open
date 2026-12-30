<div align="center">

<img src="docs/assets/app-icon.png" width="96" height="96" alt="ClipKit Paste 图标" />

# ClipKit Paste

**原生 macOS 27 Liquid Glass 剪贴板历史、长久记忆片段与灵动岛接力粘贴工具**

100% Apple 系统原生框架（`Swift 6.4` + `SwiftUI` + 极小范围 `AppKit`），零第三方依赖，专为高频办公与开发工作流打造。

[![Platform](https://img.shields.io/badge/macOS-27.0%2B%20(Apple%20Silicon)-000000?logo=apple&logoColor=white)](https://github.com/aibinzhang712/ClipKit-Paste-open/releases)
[![Swift](https://img.shields.io/badge/Swift-6.4-F05138?logo=swift&logoColor=white)](Package.swift)
[![Dependencies](https://img.shields.io/badge/Dependencies-Zero-34C759)](Package.swift)
[![Release](https://img.shields.io/badge/Release-v1.17.6-2ea44f)](https://github.com/aibinzhang712/ClipKit-Paste-open/releases/latest)
[![License](https://img.shields.io/badge/License-Apache--2.0-blue.svg)](LICENSE)

**简体中文** · [English](README.en.md)

<br />

<img src="docs/screenshots/panel-dark.png" width="270" alt="ClipKit Paste 深色面板预览" />
&nbsp;&nbsp;&nbsp;&nbsp;
<img src="docs/screenshots/panel-light.png" width="270" alt="ClipKit Paste 浅色面板预览" />

</div>

---

## 界面预览

> 以下全部 15 张界面预览均由离线合成测试夹具原生渲染生成，100% 真实呈现应用界面，不包含任何真实剪贴板或个人隐私数据。

### 智能检索、OCR 摘录、批量粘贴与快捷槽位

| 拼音首字母模糊检索（`fbq` 命中文本、代码与截图 OCR） | Vision 离线 OCR 2 行原生黄色高亮摘录（`SHA-256`） |
| :---: | :---: |
| <img src="docs/screenshots/panel-search.png" width="280" alt="ClipKit Paste 拼音首字母搜索预览" /> | <img src="docs/screenshots/panel-ocr-search.png" width="280" alt="ClipKit Paste Vision OCR 黄色高亮摘录搜索预览" /> |

| 60fps 滑动批量多选与原子拼接粘贴 | 右 `⌘ + 1~9` 面板快捷盲打 3×3 槽位盘 |
| :---: | :---: |
| <img src="docs/screenshots/panel-batch.png" width="280" alt="ClipKit Paste 批量多选与原子粘贴预览" /> | <img src="docs/screenshots/panel-quick-slots.png" width="280" alt="ClipKit Paste 右 Command 快捷盲打槽位盘预览" /> |

### MacBook 刘海屏灵动岛 HUD 四形态全景

<div align="center">
  <img src="docs/screenshots/notch-dynamic-island.png" width="760" alt="ClipKit Paste MacBook 刘海屏灵动岛四形态全景：复制提示、暂停监听恢复、多步接力抽屉与 3x3 快捷槽位盘" />
</div>

### 多步跟进接力（Follow-Up Relay）编辑器与外接屏悬浮浮窗

<div align="center">
  <img src="docs/screenshots/panel-relay-workflow.png" width="760" alt="ClipKit Paste 多步跟进接力编辑器与外接屏悬浮胶囊/卡片预览" />
</div>

### macOS 27 原生 8 页签设置中心

| 外观 · 实时玻璃材质预览与 3 种呼出位置 | 通知与声音 · 刘海通知、9 套提示音与 Force Touch 4 档震动 |
| :---: | :---: |
| <img src="docs/screenshots/settings-appearance.png" width="420" alt="ClipKit Paste 外观与实时玻璃材质预览设置" /> | <img src="docs/screenshots/settings-notifications.png" width="420" alt="ClipKit Paste 刘海通知、提示音与 Force Touch 震动设置" /> |

| 通用 · 开机启动、状态栏开关、热键与接力策略 | 分组 · 永久记忆分组、文件副本保护与 `.clipkitbackup` 备份 |
| :---: | :---: |
| <img src="docs/screenshots/settings-general.png" width="420" alt="ClipKit Paste 通用与多步接力设置" /> | <img src="docs/screenshots/settings-groups.png" width="420" alt="ClipKit Paste 永久记忆分组与本地备份设置" /> |

| iCloud · 免证书 iCloud 云盘原子同步与附件上限 | 隐私与权限 · macOS 权限矩阵、敏感内容过滤与忽略应用 |
| :---: | :---: |
| <img src="docs/screenshots/settings-icloud.png" width="420" alt="ClipKit Paste 免证书 iCloud Drive 同步设置" /> | <img src="docs/screenshots/settings-privacy.png" width="420" alt="ClipKit Paste 系统权限与隐私过滤设置" /> |

<div align="center">
  <img src="docs/screenshots/settings-about.png" width="540" alt="ClipKit Paste 关于页与原创 macOS 27 Liquid Glass 图标" />
</div>

---

## 核心特性

- **纯原生 macOS 27 Liquid Glass 设计**：采用整窗连续 `NSGlassEffectView` 动态光学材质与可调玻璃透明度（`0%–100%`），自动适配深浅色模式、系统强调色、减弱透明度与减弱动态效果；支持鼠标旁 / 输入光标旁 / 记住上次位置三种呼出定位；默认隐藏状态栏图标（设置中可随时一键开启），保持菜单栏清爽无扰。
- **拼音简写 / 全拼 / 多音字 / 标题优先模糊搜索**：逐字切分汉字与数字/英文段，毫秒级命中拼音首字母（如 `jtid` → `集团ID`、`qf1903` → `清风1903`）、全拼、高频多音字（如 `tbd`/`dbd` → `调拨单`）与多词组合查询；支持 **`⌘E` 行内编辑自定义标题**（检索权重最高），内置零增高类型 / 时间 / 来源应用筛选器。
- **长久记忆分组 + 嵌入式 Touch ID 强保护 + 免证书 iCloud 云盘同步**：
  - 临时剪贴板历史支持按小时/天数（`1–365` 天）或条数上限自动清理，归入长久记忆分组或置顶的记录**永久免疫自动清除**。
  - 删除永久分组或移除/删除组内条目时，触发嵌入式 **Touch ID** 校验（自动兜底 Apple Watch / 系统登录密码）。
  - 基于 `NSFileCoordinator` 的 iCloud Drive 原子文件包无冲突同步（无需付费 Apple Developer 证书），默认**仅同步长久记忆分组**；支持单分组与全库 `.clipkitbackup` 本地加密/去重备份导入导出。
- **多模态采集 + 满血原生 Quick Look + 桌面悬浮钉图（`⌘P`）**：
  - 支持纯文本、富文本/HTML、图片、文件/多文件/文件夹（支持一键压缩为 ZIP 复制）、网页链接与色值卡片；自动按 SHA-256 内容寻址去重落盘。
  - 选中条目按 **`Space` / `⌘Y`** 拉起系统满血 Quick Look（支持触控板捏合缩放、实况文本选词复制、Markup 标注、`↑`/`↓` 实时切换，底层通过 APFS 写时复制保护原资产）；按 **`⌘O`** 直通系统「预览.app」。
  - 按 **`⌘P`** 将任意图片悬浮钉在屏幕最前，支持双指捏合缩放、滚轮/`⌘+滚轮` 缩放（100% 触觉吸附刻度）、屏幕外边缘 16pt 耳朵贴边隐藏与 `⌥+拖拽` 导出原文件。
- **60fps 滑动批量多选、多步接力粘贴与 MacBook 刘海屏灵动岛**：
  - **批量多选与单次原子粘贴**：按住鼠标纵向滑过即可 60fps 自动滚动连选，配合 `⌘`/`⇧` 与 `⌘A` 全选；支持切换「按选择顺序 / 按页面顺序」及分隔符（换行 / 空行 / Tab / 逗号 / 无缝）单次原子粘贴，或按 **`⌘⇧↩`** 启动排队逐项粘贴。
  - **多步跟进接力（Follow-Up Relay）**：为账号登录或高频表单模板附加后续步骤（如「账号 → 密码 → 验证码」），粘贴第 1 步后自动预装下一步，每次真实 `⌘V` 自动推进（兼容密码框 Secure Input）；敏感步骤自动脱敏遮罩，完成或倒计时超时后自动清空剪贴板。
  - **刘海屏灵动岛 HUD**：在配备实体刘海的 MacBook 上，原生整合复制/粘贴/报错双翼通知、接力粘贴控制抽屉、离线翻译抽屉、暂停监听提醒与右 `⌘` 快捷槽位盘，绝不抢占前台输入焦点。
- **右 `⌘ + 1~9` 快捷盲打槽位**：在面板中长按右 `⌘` 唤出 3×3 槽位盘一键绑定；面板关闭时在任意应用中按 **右 `⌘ + 1~9`** 直接盲打粘贴（绝不拦截左 `⌘ + 1~9`）。
- **端侧离线 Vision OCR、离线翻译、Markdown 粘贴与 Force Touch 硬件触感**：
  - 基于 Apple 原生 `Vision` 框架离线提取截图文字，支持搜索命中 2 行原生黄色高亮摘录与按需提字粘贴。
  - 按 **`⌘T`** 调用 Apple 原生 `Translation` 框架进行端侧离线翻译，零云端上传。
  - 内置 HTML / 富文本转 Markdown 粘贴与右键文本清洗（去空行、JSON 美化、合并单行、提取数字、按行拆分）。
  - 内置 9 套 MIT / CC0 精选复制提示音与硬件级 **Force Touch Taptic Engine** 4 档触感震动引擎。

完整版本演进详见 [更新日志 (CHANGELOG.md)](CHANGELOG.md)。

---

## 快捷键速查

| 快捷键 | 功能说明 |
| :--- | :--- |
| **`⌘` + `` ` ``**（默认，可自定义） | 在鼠标旁 / 光标旁呼出或收起主面板 |
| `↑` / `↓` | 切换选中卡片（Quick Look 预览开启时实时联动切换） |
| `↩` / `⇧↩` / `⌥↩` | 粘贴原格式 / 纯文本粘贴 / 仅复制到剪贴板 |
| `⌘1` ~ `⌘9` | 快速粘贴当前列表前 9 条记录 |
| **右 `⌘` + `1`~`9`** | 面板开启时绑定槽位（长按右 `⌘` 展开 3×3 槽位盘）；面板关闭时全局盲打粘贴 |
| `Space` / `⌘Y` | 拉起或关闭 macOS 原生 Quick Look 预览 |
| `⌘O` | 在 macOS「预览.app」或默认应用中打开 |
| `⌘P` | 将选中图片悬浮钉在屏幕上（支持双指捏合缩放与边缘吸附） |
| `⌘T` | 打开当前条目的端侧离线翻译抽屉 |
| `⌘E` / `⌥⌘E` | 行内编辑自定义标题 / 编辑正文内容或另存为新条目 |
| `⌘I` | 打开条目详情检查器 |
| `⌘S` / `⌘N` | 存入永久记忆分组 / 在当前分组新建片段 |
| `⌘A` / `⌘⇧↩` | 全选可见条目 / 启动多选依次排队粘贴 |
| `⌫` / `⌘⌫` / `⌘Z` | 删除选中条目（永久分组需 Touch ID 验证）/ 撤销删除 |
| `⌘,` / `Esc` | 打开设置中心 / 依次关闭预览、清空搜索或收起主面板 |

---

## 快速安装

### 方式一：下载预编译安装包（推荐）

前往 [GitHub Releases](https://github.com/aibinzhang712/ClipKit-Paste-open/releases/latest) 下载最新版本（Apple Silicon / `macOS 27.0+`）：

- `ClipKit-Paste-1.17.6.dmg`（推荐，打开后拖入 `Applications` 即可安装）
- `ClipKit-Paste-1.17.6-arm64.zip`
- `SHA256SUMS.txt`（下载后可通过 `shasum -a 256 -c SHA256SUMS.txt` 校验完整性）

> **关于 macOS 临时签名（Gatekeeper）说明**
>
> 本开源版本采用本机临时签名（Ad-hoc Signing），未购置 Apple Developer ID 公证证书。首次从网络下载安装后，如系统提示“无法验证开发者”或“已损坏”，请在终端执行以下命令放行：
> ```bash
> xattr -cr "/Applications/ClipKit Paste.app"
> ```
> 或在 **系统设置 → 隐私与安全性** 点击“仍要打开”。如对预编译二进制有顾虑，可直接通过下方源码自行编译打包。

> **首次启动提示**：默认关闭顶部菜单栏图标（可在设置 → 通用中按需开启），启动后直接按 **`⌘` + `` ` ``** 即可呼出主面板。

### 方式二：从源码构建

**环境要求**：`macOS 27.0+`（Apple Silicon）、`Xcode 27.2+`（`Swift 6.4+`）

```bash
git clone https://github.com/aibinzhang712/ClipKit-Paste-open.git
cd ClipKit-Paste-open

# 1. 运行单元测试
xcrun swift test

# 2. 编译 Release 并打包 .app（输出至 dist/.artifacts/ClipKit Paste.app）
./scripts/build_app.sh

# 3. （可选）生成 Retina 图形化 DMG 安装镜像（输出至 dist/ClipKit-Paste-<version>.dmg）
./scripts/build_dmg.sh

# 4. 启动应用
open "dist/.artifacts/ClipKit Paste.app"
```

---

## 隐私架构与系统权限

ClipKit Paste 严格遵循 **本地优先、零遥测** 原则：

- 所有剪贴板数据均保存在本地 `~/Library/Application Support/ClipKitPaste/clipkit.sqlite` 及去重 `Assets/` 目录中，绝不向开发者或任何第三方服务器发送数据。
- 自动遵循 `nspasteboard.org` 隐私规范，跳过密码管理器标记的敏感/临时/自动生成剪贴板内容，并支持自定义忽略应用黑名单与一键暂停监听。
- 详细权限说明与漏洞反馈机制请参阅 [安全与隐私策略 (SECURITY.md)](SECURITY.md)。

---

## 项目结构

```text
ClipKit-Paste-open/
├── Package.swift                 # Swift 6 Package 清单（零外部依赖，仅链接系统 libsqlite3）
├── Sources/
│   ├── ClipKitPaste/             # 应用入口 (@main)
│   └── ClipKitCore/
│       ├── AppKitBridge/         # NSPanel、Liquid Glass、刘海屏、钉图、Quick Look、快捷键与槽位桥接
│       ├── Models/               # ClipItem / ClipGroup / 接力步骤 / 云同步数据模型
│       ├── Search/               # 逐字拼音/多音字模糊检索与多维筛选引擎
│       ├── Services/             # 监听、原子批量粘贴、接力调度、Vision OCR、iCloud 同步、Touch ID、触感与音效
│       ├── Storage/              # 系统 SQLite3 (WAL) 与 SHA-256 外置资产池
│       ├── ViewModels/           # @Observable 主状态协调层
│       └── Views/                # 主面板、卡片、刘海灵动岛、离线翻译、接力编辑与 8 页签设置中心
├── Tests/ClipKitCoreTests/       # 单元与回归测试套件
├── Resources/                    # 应用图标、多文件图标与 9 套 MIT/CC0 复制提示音
├── scripts/                      # .app 与 Retina DMG 自动化构建脚本
└── docs/PRD.md                   # 完整产品需求与原生架构设计文档
```

---

## 开源协议与致谢

- 本项目基于 **[Apache License 2.0](LICENSE)** 协议开源，第三方组件与音效归属声明见 [NOTICE](NOTICE) 与 [Resources/Sounds/ATTRIBUTION.md](Resources/Sounds/ATTRIBUTION.md)。
- 欢迎通过 [Issues](https://github.com/aibinzhang712/ClipKit-Paste-open/issues) 反馈问题或建议，贡献代码前请阅读 [贡献指南 (CONTRIBUTING.md)](CONTRIBUTING.md)。
