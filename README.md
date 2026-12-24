# StomatoPDF Pro — iPhone Xcode 工程

**产品定位：** 口腔医学文献检索、摘要翻译、开放获取 PDF 管理与阅读工具。仅面向 iPhone，最低 iOS 17。

## 当前工程已实现
- SwiftUI 四个主入口：文献检索、文献库、术语库、翻译设置
- Europe PMC 实时检索（关键词、年份区间、OA 筛选）
- 文献元数据与摘要展示、书签收藏
- 有可识别 PDF 链接时下载到 App Documents
- PDFKit 原文阅读
- 多 AI 服务商配置：DeepSeek、通义千问、Kimi、智谱 GLM、Gemini、OpenAI、Ollama（OpenAI-compatible 接口）
- API Key 使用 iOS Keychain 保存
- 摘要翻译、PDF 文本提取后分块翻译并导出 UTF-8 中文文字稿
- 本地自定义口腔医学术语库

## 用 Xcode 打开
1. 将 ZIP 解压到 Mac。
2. 双击 `StomatoPDFPro.xcodeproj`。
3. 在 Xcode 的 Signing & Capabilities 中选择自己的 Apple Developer Team（免费个人签名也可用于连接真机调试）。
4. 修改 Bundle Identifier 为自己的唯一标识。
5. 选择 iPhone 模拟器或已连接的 iPhone，点击 Run。

## 重要限制（请先阅读）
- 工程提供可运行的原生 App 基础实现，但尚未经过本机 Xcode 编译验证；请在 Xcode 中构建，如有编译错误可将错误截图发回继续修复。
- 检索通过 Europe PMC 公共 API；检索词目前使用内置口腔术语映射或英文关键词，不包含大模型自动扩展检索式。
- Europe PMC 的全文链接不保证每条记录都有 PDF。下载只对返回可用 PDF 链接的 OA 文献生效，部分出版社链接可能限制自动下载。
- 当前全文翻译是 PDFKit 文本提取 + 分块 AI 翻译，导出 `.zh.txt` 文字译稿。它**不会**把译文重新排版回原 PDF，也不能保证保留原文图片、表格、公式或双栏版式。
- 扫描版 PDF 需要 OCR；当前未集成 OCR。
- 各 AI 服务商的 API 地址、模型名及兼容协议可能变化，需按账户实际开放能力调整。Ollama 仅在 iPhone 能访问到对应局域网/远程服务时可用，`localhost` 指向 iPhone 自身。
- 请勿将患者可识别信息发送到第三方 AI 服务。使用前应确认文献版权及数据库许可。

## 建议的下一轮工程
1. PDF OCR 与版面结构分析（标题、段落、表格、图注、公式分区）
2. 双语页面生成和原版版式回填
3. 连续滚动、双语同步翻页、书签与批量任务队列
4. 更完整的检索式构建、自动中文术语扩展及 PubMed 数据源
5. API 请求重试、限流、断点续传和翻译缓存

## 文件结构
- `StomatoPDFProApp.swift` — App 入口和导航
- `Models.swift` — 文献模型、Europe PMC 解码和 AI 提供商
- `Services.swift` — 检索、下载、AI 翻译服务
- `Stores.swift` — 本地收藏、Keychain、术语库
- `Screens.swift` — 所有 iPhone 页面与 PDFKit 阅读器
