# Coypu MD — Apple OS 风格原生 macOS & iPadOS Markdown / OCR 阅读批注器

**Coypu MD** 是一款遵循 Apple OS（Pages / Notes / Preview / Books）设计语言的原生 SwiftUI + WebKit 阅读与批注应用，提供 **macOS 原生版** 与 **iPadOS 适配版**，专为学术论文、理工科教材以及 MinerU / Marker / Mathpix / PaddleOCR 等 OCR 转换后的 Markdown 文档打造。

## 核心亮点

- **Apple OS 原生三栏与多模式显示**：
  - 支持 **整页视图**（单页适配窗口自动缩放 + Apple Preview 悬浮翻页条 + 键盘/iPad 手势翻页）、**分页滚动** 与 **连续滚动** 三种视图；
  - 支持「跟随系统 / 纸张白 / 护眼米黄 / 深邃暗黑」4 套阅读主题、苹方/宋体/等宽字体预览卡片、字号/行距与「紧凑 / 标准 / 宽屏 / 铺满」栏宽调节。
- **MD 目录阅读与多维导航**：文件目录树、含页码徽章与滚动联动的 `H1–H6` 层级目录（TOC）、OCR 分页与插图定位索引。
- **100% 离线高精度 OCR 数学/化学公式引擎**：
  - 内置离线 KaTeX（含 20 套 `.woff2` 字体与 `mhchem` 化学扩展）；
  - 单遍线性词法扫描器：完美兼容 `$ 2^n $`、行内矩阵/分段、`\\(...\\)` / `\\[...\\]`、`eqnarray` / `multline` / `flalign` / `\bm` / `\mathbbm` / `\argmax`、跨公式 `\newcommand` 宏记忆、引用块内公式、HTML 实体（如 `&#x27;` → `'`）、温度/同位素空底数上标（如 `140\sim250\,^{\circ}C`）、裸 LaTeX（如 `10K_a\leq[\mathrm{H}^+]}`、`\lg K&#x27;_{LaIn}`）以及 OCR 截断未闭合 `\[\begin{aligned}...` 自动补全修复。
- **复杂表格与 OCR 图片精准分页**：
  - 完整支持 GFM 表格与 OCR 输出的原生 HTML 合并单元格表格（`rowspan` / `colspan`）及单元格内公式；
  - 8 层本地图片路径智能解析（相对路径、Windows `\`、空格、URL 编码、macOS 中文 NFC/NFD、HTML `<img>`、Obsidian `![[...]]`），支持图注锁定、悬停跨页校正（↑ 上一页 / ↓ 下一页）、缺失图片一键重新关联与全屏缩放灯箱。
- **无侵入侧车批注、随时编辑与多页 PDF 导出**：
  - 划词高亮（5 色 + 文字批注，iPad 支持手指与 Apple Pencil），保存在独立隐藏侧车文件 `.文件名.md.annotations.json` 中，支持 macOS 与 iPadOS 经由 iCloud 云盘无缝共享批注；
  - 双击任意块即时修改源码，或 `⌘2` 切换实时分屏编辑；
  - 一键 **导出为多页 A4 向量 PDF**（macOS `⌘⇧D` / iPadOS 分享面板）与 **导出带批注的 Markdown**（`⌘⇧E`）。

---

## 版本记录

### v1.1.0（当前最新版）
- **大教材极速完整加载（针对《高等数学》等数百页 OCR 教材深度优化）**：
  - 改为 `coypumd://doc-data` 二进制流桥接传输，彻底突破 `evaluateJavaScript` 大字符串限制；
  - 消除扫描器 O(N²) 拷贝瓶颈，增加未闭合 `$$` / `\[` / ` ``` ` 安全护栏（防止单处 OCR 语法残缺吞掉后续数百页）；
  - 新增 **无显式分页符自动 A4 分页**（按章节标题、公式、表格、图片视觉高度自动分出真实页码 `P.1 ~ P.N`，彻底告别全篇显示 `P.1`）与 **全书即时目录预扫 + 视口优先渐进渲染**。
- **真正「整页视图」体验优化**：采用外层精确缩放盒 `.single-page-fit-box` + 图片加载完成自动重算缩放比例，完整呈现整页纸张无上下裁切，底部导航栏支持直接输入页码跳转与实时缩放百分比显示。
- **新增 `\uwave` 及同济《高数》常用宏**：支持波浪下划线 `\uwave{...}`（含中英文及公式内/裸文本）、`\uline`、`\uuline`、`\dashuline`、`\dotuline`、`\sout`、`\arccot`、`\sh`、`\ch`、`\th`、`\tg`、`\ctg`、`\grad`、`\rot` 等。
- **去除图片下方多余 `image` 字幕**：智能过滤 `![image](...)`、`img`、`figure`、哈希文件名等通用 OCR 占位 `alt`，仅展示真实图注。

### v1.0.0（历史归档版本，Git Tag `v1.0.0`）
- 首个 macOS + iPadOS 原生开源版本，支持 Apple 风格三栏、离线 KaTeX、复杂 HTML 表格、8 层 OCR 图片解析、侧车批注与多页 PDF 导出。

---

## 快速开始

### macOS 版
1. 在本仓库目录下执行编译打包脚本（仅需 macOS Command Line Tools，无需完整 Xcode）：
   ```bash
   ./CoypuMD/build_app.sh
   ```
2. 双击生成的 `CoypuMD.app` 即可运行（首次打开自动加载 `SampleOCR/` 示例文档）。

### iPadOS 独立原生版（`CoypuMD-iPad/` → `CoypuMD-iPad.ipa`）
本项目已直接打包为**独立原生 iPadOS 应用（不依赖 Swift Playgrounds 等第三方运行器）**：
- **方式 1（直接下载已构建的独立 `.ipa` 安装包）**：前往本仓库 [Releases](https://github.com/Jemmy-Chen18/Coypu-MD-reader/releases) 或 [Actions](https://github.com/Jemmy-Chen18/Coypu-MD-reader/actions) 下载 `CoypuMD-iPad-v1.1.0.ipa`，通过 Xcode / Sideloadly / AltStore / SideStore / TrollStore 直接安装为 iPad 桌面独立原生 App。
- **方式 2（本地 Xcode 直接打开独立工程直装 iPad）**：
  ```bash
  open CoypuMD-iPad/CoypuMD-iPad.xcodeproj
  ```
  在 Xcode 中选择您的签名团队与 iPad 设备，按 `⌘R` 直接安装到 iPad 主屏幕（如需修改工程配置，可在 `CoypuMD-iPad/` 内编辑 `project.yml` 后运行 `xcodegen generate`）。

---

## 目录结构

```text
.
├── CoypuMD/                        # macOS 原生 SwiftUI + AppKit + WebKit 应用源码与打包脚本
├── CoypuMD-iPad/                   # iPadOS 独立原生 App 工程（project.yml + Info.plist + UIKit/SwiftUI 源码）
├── SampleOCR/                      # 内置 OCR 多页论文测试样例（含公式、表格、插图与侧车批注）
├── .github/workflows/              # GitHub Actions 自动编译发布 macOS .zip 与独立 iPadOS .ipa
├── LICENSE                         # MIT License
└── README.md
```
