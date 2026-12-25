# StomatoPDF Pro — iPhone Xcode 工程

**产品定位：** 口腔医学文献检索、摘要翻译、开放获取 PDF 管理与阅读工具。仅面向 iPhone，最低 iOS 17。

## 当前工程已实现
- SwiftUI 四个主入口：文献检索、文献库、术语库、翻译设置
- Europe PMC、Semantic Scholar、OpenAlex、Crossref 实时检索（关键词、年份区间、OA 筛选）
- 中文与英文关键词分路检索并合并去重；中国机构模式支持 OpenAlex 机构国别过滤，并扩大 Crossref 中文机构/期刊检索词
- 年份范围选择面板：滚轮自定义起止年份及近 1/3/5/10/20 年快捷范围，避免主检索页常驻数字键盘
- 文献元数据与摘要展示、书签收藏
- 有可识别 PDF 链接时下载到 App Documents
- PDFKit 原文阅读
- 多 AI 服务商配置：DeepSeek、通义千问、Kimi、智谱 GLM、Gemini、OpenAI、Ollama（OpenAI-compatible 接口）；文献详情摘要翻译使用当前选定服务商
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
- 当前检索通过 Europe PMC、Semantic Scholar、OpenAlex、Crossref 公共 API；中文/英文关键词分别查询并合并，但中国中文期刊的覆盖仍取决于各数据源实际收录。
- SinoMed 提供机构集成 API，但需向其申请相应接口授权；CNKI、万方等资源可能受机构/IP/账号订阅限制。本工程不绕过登录或批量抓取受版权保护内容，尚未接入需授权的机构接口。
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

## 1.5.0 修订记录
- 中国检索：中文原词和英文术语分别送入 Europe PMC、OpenAlex；Crossref 增加中国口腔机构/期刊相关检索词并去重。
- 年份筛选：改为独立年份滚轮面板，支持任意年份和近 1/3/5/10/20 年快捷范围，主检索页面不再直接弹出数字键盘。
- 翻译：文献详情中英对照翻译改为使用设置中选择的 AI 服务商；设置页补充中国大陆服务商选择说明。
- 验证：已通过 Swift 前端语法解析；当前执行环境没有 Xcode/iOS SDK，尚不能完成 iOS 工程编译或真机网络验证。

## 1.6.0 修订记录
- 合并 MyMemory 邮箱额度：设置页可填写联系邮箱（存 UserDefaults `translation.myMemoryEmail`），MyMemory 请求附带官方 `de` 参数，免费额度由匿名约 1000 词/天提升至约 10000 词/天；无需注册或 API Key。
- 邮箱格式校验：无效邮箱设置页红字提示且不发送 `de` 参数（按匿名额度）；输入框使用邮箱键盘并关闭自动大写/纠错；可一键清除。
- 隐私与引导：设置页与数据隐私说明写明邮箱会随请求发送给 MyMemory；配额耗尽/限流错误提示引导填写邮箱或切换 AI 服务商。
- 保留 1.5 的中英文分路检索（uniqueTerms）与年份滚轮面板，未回退。
