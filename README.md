# 阅匣 (YueXia)

一款面向 iPhone / iPad 的原生 SwiftUI 极简多格式阅读与标注工具，支持 **TXT、EPUB、CBZ / ZIP / 图片文件夹、PDF**。

## 核心功能

- **多格式导入**：支持 iOS「文件」App、AirDrop / 系统共享、图片文件夹导入，以及内置 **Wi-Fi 局域网网页传书**（电脑浏览器拖拽批量传书，支持大体积漫画包）。
- **书架与系列管理**：支持全部 / 小说 / 漫画 / PDF 分类筛选、多标签组合筛选、系列合集、网格（3/4 列）/ 列表切换、自定义封面与标题。
- **小说阅读（TXT / EPUB）**：
  - TXT 自动识别编码（UTF-8 / GB18030 / GBK / Big5 / UTF-16），内置多套中英文智能分章规则与自定义正则，支持重命名与合并章节。
  - EPUB 原生目录与图文排版。
  - 简洁悬浮调节面板：亮度滑块、`A- / A+` 字号步进、字体选择（含导入 `.ttf`/`.otf`）、间距与边距细节调节、7 套主题与自定义背景色、翻页方式（平移 / 上下 / 覆盖 / 无效果）、全文搜索。
- **漫画阅读（CBZ / ZIP / 图片文件夹 / PDF 漫画模式）**：
  - 日漫从右到左（RTL）、美漫从左到右（LTR）、条漫上下无缝滚屏。
  - **自动切白边**、**竖屏横向双页自动拆分**、**长按局部放大镜**、双指缩放 / 双击放大、缩略图进度条、系列连看。
- **标注、注释与双层标签**：
  - 文本划词高亮 / 下划线 / 批注 / 书签；漫画整页备注 + **画面打点（Pin）与区域框选（Box）**。
  - 书目与标注双层标签、**笔记中心**跨书全局检索并直达原文/原页、支持导出 Markdown 与 JSON 完整备份恢复。

## 打包与安装到 iPhone（无需 Mac）

1. 将本仓库推送到 GitHub（`main` 或 `master` 分支）。
2. 在 GitHub 仓库的 **Actions** 页面运行 `Build Unsigned IPA`（推送代码也会自动触发）。
3. 构建完成后下载产物 `YueXia-unsigned-ipa`，解压得到 `YueXia-unsigned.ipa`。
4. 使用 **AltStore / SideStore / Sideloadly / TrollStore** 等工具自签或直接安装到 iPhone（要求 iOS 17.0+）。

## 本地 Mac 编译（可选）

```bash
brew install xcodegen
xcodegen generate
open YueXia.xcodeproj
```
