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

## 快速开始

### macOS 版
1. 在本仓库目录下执行编译打包脚本（仅需 macOS Command Line Tools，无需完整 Xcode）：
   ```bash
   ./CoypuMD/build_app.sh
   ```
2. 双击生成的 `CoypuMD.app` 即可运行（首次打开自动加载 `SampleOCR/` 示例文档）。

### iPadOS 版（`CoypuMD-iPad/CoypuMD-iPad.swiftpm`）
- **方式 1（Mac + Xcode）**：用 Xcode 15/16+ 直接打开 `CoypuMD-iPad/CoypuMD-iPad.swiftpm`，连接 iPad 或选择 iPad 模拟器，按 `⌘R` 运行安装。
- **方式 2（直接在 iPad 上）**：将 `CoypuMD-iPad.swiftpm` 拷贝到 iCloud 云盘，在 iPad 上用免费的 **Swift Playgrounds** 打开即可直接运行。
- **方式 3（GitHub Actions 云端自动构建）**：仓库内置 `.github/workflows/build-release.yml`，推送到 GitHub 后自动编译并产出 `CoypuMD-macOS.zip` 与 `CoypuMD-iPad-unsigned.ipa`。

---

## 目录结构

```text
.
├── CoypuMD/                        # macOS 原生 SwiftUI + AppKit + WebKit 应用源码与打包脚本
├── CoypuMD-iPad/
│   └── CoypuMD-iPad.swiftpm/       # iPadOS 原生 Swift App Package（支持 Xcode & Swift Playgrounds）
├── SampleOCR/                      # 内置 OCR 多页论文测试样例（含公式、表格、插图与侧车批注）
├── .github/workflows/              # GitHub Actions 自动构建 macOS .app 与 iPadOS .ipa
├── LICENSE                         # MIT License
└── README.md
```
