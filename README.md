# 无界 · iOS 1.0.0 Build 1

面向 iPhone 的独立 SwiftUI 客户端，最低 iOS 16。默认空白身份，另带一个可编辑的通用角色扮演预设。模型、身份和桌宠各自独立。项目没有预置账号、API Key、聊天历史或个人预设。

## 第一次使用

1. 打开「连接 → 添加连接」，填服务名称、OpenAI 兼容根地址、API Key 和模型 ID。支持获取模型列表、手动输入、测试连接、切换流式输出和工具。测试会真实消耗服务额度。服务只支持普通对话时请关闭工具。
2. 点对话顶部的「空白身份」可以编辑、切换或导入 JSON。在有历史的对话里换预设会创建新对话，原文留下。角色扮演预设支持填写角色名、用户称谓、身份和语气。
3. 输入内容后点「＋ → 预览本轮请求」。在「任务」里可以查看最近一份 JSON 的 body 和 audit。无连接时使用 PREVIEW_MODEL，占位预览不会联网。发送后，点任务可查看模型与工具的调用顺序。工具多轮执行时可查看最新一轮请求。预览可能包含私人文字，请谨慎复制。
4. 点「记一笔」保存对话笔记或共享偏好。点击消息下方书签可将原文记入当前会话。分支只继承分支点以内的会话记录和相应记忆。个人偏好跨会话可见。
5. 点桌宠打开菜单，拖到屏幕任意一侧会贴边。隐藏后用「＋ → 桌宠设置」恢复。桌宠只显示在应用内的对话区，键盘弹出时收起。支持选择本机静态图片。桌宠名称只标明外观。

## 请求与工具

- 模型接口支持 GET /models 和 POST /chat/completions。包含 /v1 的根路径可以直接填入。外部服务使用 HTTPS。模型连接只在回环地址接受 HTTP。保存密钥使用按连接和地址区分的系统钥匙串条目。
- 本地 JavaScriptCore 执行随应用打包的组装器。导入的 JSON 仅作数据，按配置中的角色、顺序、启用状态、宏、槽位与文风拼装。内容约束和身份来自预设。平台权限、工具实现、服务能力和连接协议由各自的软件决定。
- 支持无界 wujie.presets/1.1 配套文件和带 prompts、prompt_order 的 Tavo 普通顺序预设。直接导入原始 Tavo JSON 使用第一组顺序表，保留原文件启用状态。支持固定条目与 marker，尚未支持任意深度插入、条件触发、EJS、插件和 HTML 脚本。成对文本标签可以折叠，原始回复用于后续对话。原始导入文件可以在预设列表左滑删除。
- 默认记忆读取采用本地关键词和中文相邻字匹配，置顶项始终带入。可切换全部可见记忆。关闭读取会同时移除自动注入和检索工具。关闭「自动记忆」会移除自动保存工具，手动记录仍可用。模型、历史、记忆和自定义工具结果会按你选择的连接发送，聊天存储使用本机 SQLite。
- 已实现本机时间、字数统计、检索记忆、保存记忆和一个自定义 API。工具有自动、询问、关闭三种模式。内置预设默认询问保存记忆和外部调用，模型调用及工具次数可在预设中填写。未设置上限时，模型连续调用工具可能增加费用，可随时停止。
- 开启「连接 → 自定义 API 工具」可填写一条独立固定 HTTPS 地址、用途说明和可选 Bearer 密钥。模型只提供一个 text 字符串。应用以 JSON POST 发送，读取至多 256 KiB 的 UTF-8 文本交给模型。不能把密钥放进用途说明。模型不能更改请求地址，工具不跟随重定向。

示例工具输入

```json
{"text":"按地名检索场景资料，查找江南的渡口。"}
```

同一轮中，同名同参的已处理工具复用结果，完全重复的整组调用会暂停该轮。工具结果按 tool_call_id 回传。只有完整回复和本轮记忆一起写入事务后，用户草稿才转为正式历史。中断会保留输入，下一次发送复用草稿位置。外部系统已执行的操作无法通过本地回滚撤销，重新发送前请核实结果。

## 在 macOS 构建

安装 Xcode、命令行工具及 Homebrew，在包含 project.yml 的目录执行下列命令。

```bash
brew install xcodegen
swift test --package-path PresetKit
bash Scripts/package.sh
```

脚本先校验桌宠下载，再用 XcodeGen 生成 Wujie.xcodeproj 和共享 scheme，构建 arm64 真机包，并检查 Payload、Mach-O、签名状态、预设、引擎和素材。通过后输出 build/Wujie-1.0.0-b1-unsigned.ipa。未签名 IPA 需自行签名后安装。要在 Xcode 里运行，使用生成的工程，选 Wujie scheme 和一台 iPhone 模拟器。真机运行需要设置开发团队和可用的 Bundle ID。

GitHub Actions 工作流位于 .github/workflows/ios.yml。向 main 推送或手动运行 Wujie iOS 会在 macOS 上执行预设测试、构建、校验并上传 Wujie-iOS-unsigned，再跑模拟器宿主测试。下载的构件 ZIP 内含 IPA。不要上传个人预设、数据库、签名材料或真实密钥。

## 可复核的设计取舍

| 参考项目 | 采用的思路 | 本项目实现 |
| --- | --- | --- |
| [SillyTavern](https://github.com/SillyTavern/SillyTavern/blob/ee4bd4fd7bcafc58e35bbad0df2af8b8498859e4/public/scripts/PromptManager.js) | 顺序表与文字分离 | 用启用的槽位写入历史，同一消息编号只出现一次 |
| [OpenAI Agents SDK](https://github.com/openai/openai-agents-python) | 分离指令和工具 | 空白身份不另加角色系统词，工具单独声明 |
| [pi](https://github.com/earendil-works/pi) | 模型与工具往返 | 收齐流式参数才调用，工具结果进入下一轮 |
| [Mem0](https://github.com/mem0ai/mem0) | 有范围的记忆检索 | 会话记忆、个人偏好和分支继承在本机实现 |
| [LangGraph](https://github.com/langchain-ai/langgraph) | 明确保存点 | 本地 SQLite 事务提交，失败时保留草稿 |
| [Pydantic AI](https://github.com/pydantic/pydantic-ai) | 调用预算 | 每次模型与工具调用之前检查预设 |

以上为架构参考，项目不依赖上述项目的运行环境。

## 桌宠美术与使用条件

本项目按个人非商业用途配置。桌宠美术由 ZipZipPipe 创作，DeepSeek 的鲸鱼原设来自上善，DeepSeek 相关素材遵循 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh-hans)。其他素材也须署名、非商业使用。详见 [素材说明](Resources/Pets/NOTICE.md)。

[llm-pet 上游仓库](https://github.com/savanna0425/llm-pet/tree/fdd821feb49b294ea8abe42c9cf41e6c52e3aacf/pets) 由构建脚本按固定提交读取，SHA-256 清单位于 Scripts/pets.sha256。源码树没有跟踪任何桌宠图集，应用运行时不联网下载桌宠。模型名用于辨识同人形象，项目与各个品牌没有官方关联。
