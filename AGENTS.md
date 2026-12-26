# YueXia 开发规范

- 技术栈：纯原生 Swift + SwiftUI + XcodeGen (`project.yml`)，零第三方依赖，最低支持 iOS 17，原生适配 iOS 26 Liquid Glass。
- 范围约束：每次仅读取并修改当前指令明确提到的文件，不扫描无关目录，不擅自改动未提及的 `Models/` 或 `Services/` 接口。
- UI 规范：iOS 26+ 交互控件优先用原生 `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)`、`.glassEffect(.regular.interactive(), in: ...)`、原生 `Menu` 与 `Form`，避免贴边全宽矩形玻璃条。
- 输出约束：完成后只列修改文件清单与编译结果，不写长篇解释。
- 构建约束：改完代码后直接 commit 并 push 即可，不要在对话中循环等待或轮询 GitHub Actions 构建结果。
- 版本规范：遵循语义化版本（`project.yml` 中 `MARKETING_VERSION`）；每次新增大功能或架构级改动提交时自动递增次版本号（如 `1.1.0` → `1.2.0`），日常小修复或样式微调不改版本号；构建号（`CURRENT_PROJECT_VERSION`）由 GitHub Actions 自动按 `github.run_number` 递增，无需手动修改。

## 仓库与侧载环境

- 私有仓库：`https://github.com/xxbf0728/YueXia`，由 GitHub Actions（`macos-26-intel`）自动构建未签名 `.ipa`，产物统一下载至 `E:\Download\`。
- SideStore 侧载硬约束：`Info.plist` 中 `CFBundleDisplayName` 保持中文 `阅匣`（主屏幕显示），`CFBundleName` 与 `PRODUCT_NAME` 保持纯英文 `YueXia`（勿添加中文 `InfoPlist.strings`）；完整构建与侧载排坑流程见全局 Skill `windows-ios-sideload-ci`。
- 本机工具与代理：Git（`E:\Program\Dev\Git\cmd`）、GitHub CLI（`E:\Program\Dev\GitHubCLI\bin`），访问 GitHub 走本地代理 `http://127.0.0.1:7897`。
