# 07. AI 代理人 Customization 引导配置 Skill 的定位与归档

## 1. 问题背景
在我们的整体架构中，核心不仅有 `api_sniffer.ps1`（数据采集）和 `run.py`（回填协调），还有一个至关重要的文件：**`SKILL.md`**（存放于 `.agents/skills/hci_api_discovery/` 目录下）。
在多工作区合并的过程中，该文件曾被遗留在旧的测试工作区 `C:\Users\sangfor\.gemini\antigravity-ide\scratch\` 下。
如果没有将这个文件归档到当前项目的根工作区，外部协作 AI 代理（如 Claude Code）在接管和运行本仓库时，将会直接“失忆”，无法感知到该 API 嗅探工具的可用性，更无法自动执行嗅探指令。

---

## 2. 根本原因定位
1. **Agent Customization 加载机制**：根据先进 Agent 的规则定义，AI 代理在启动的第一毫秒，会自动扫描当前工作空间根目录下的 `.agents/` 目录。
2. **Skill 的桥梁作用**：
   - `SKILL.md` 是连接“自然语言”与“底层脚本代码”的桥梁。它包含 YAML 前置元数据定义：
     ```yaml
     ---
     name: hci_api_discovery
     description: Automatically discover backend API endpoints and payloads for Sangfor HCI Console pages and user operations.
     ---
     ```
   - 当用户向外部 AI 提出类似于：“请帮我找出快照信息的接口并填入”这类自然语言任务时，AI 的大脑会自动匹配 `description` 里的描述，并瞬间激活这门 Skill，加载 Skill 里的 Playbook 指导规范。
   - 协作 AI 在激活 Skill 后，便能知道如何配置参数并调用 `powershell -File api_sniffer.ps1` 或 `run.py`，实现全自动的无人值守操作。

---

## 3. 最终解决方案
我们通过物理拷贝，将包含 `SKILL.md` 的 `.agents` 目录彻底归档移入统一的工作区：
`C:\Users\sangfor\api_sniffer\.agents\`

并且，通过 Git 将其纳入版本库进行追踪和管理：
```bash
git add .agents/
git commit -m "feat: archive AI Agents skill folder to project root"
```

这不仅保护了我们宝贵的手册资产，更保证了今后任何全新的 AI（如 Claude Code 新的 Session、或者其他协作者的开发环境）在拉取本 Git 仓库后，**能够开箱即用，无需任何人工讲解即可在第一秒自动掌握这套 API 嗅探跑批的超能力**。
