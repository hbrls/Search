# LangGraph 与架构调查记录

> 本文档汇总对 GPT Researcher 项目的架构调查结论，供后续开发参考。
> 调查日期：2026-12-13

## 1. 项目架构基础

### 1.1 三条执行路径与 LangGraph 使用情况

| 路径 | 编排方式 |
|---|---|
| `gpt_researcher/`（核心库） | 不用 LangGraph，手写 asyncio 流水线 |
| `multi_agents/`（多智能体团队） | **LangGraph `StateGraph`** |
| `deep_agents/` | `deepagents` 库（`create_deep_agent`，底层基于 LangGraph） |

### 1.2 multi_agents 的 LangGraph 图

定义在 `multi_agents/agents/orchestrator.py`（`_create_workflow` / `_add_workflow_edges`），共 8 个节点：

| 节点 | 绑定方法 | 职责 |
|---|---|---|
| `browser` | `ResearchAgent.run_initial_research` | 初始网络调研 |
| `planner` | `EditorAgent.plan_research` | 规划报告大纲/章节 |
| `human` | `HumanAgent.review_plan` | 人工审核大纲（条件回环） |
| `researcher` | `EditorAgent.run_parallel_research` | 每章节并行深度调研 |
| `writer` | `WriterAgent.run` | 撰写报告 |
| `fact_checker` | `FactCheckerAgent.run` | 事实核查（条件回环） |
| `visualizer` | `VisualizerAgent.run` | 配图/图表 |
| `publisher` | `PublisherAgent.run` | 汇编发布 md/pdf/docx → END |

拓扑：

```
browser → planner → human ─accept→ researcher → writer → fact_checker ─accept→ visualizer → publisher → END
                        ↑__revise_|                               ↑__revise_|
                     (max_plan_revisions 封顶)              (max_fact_check_revisions 封顶)
```

- human 回环由 `plan_review.route_human_feedback` 决定，超限强制 accept
- fact_checker 回环由 `fact_review.route_fact_check` 决定，同理
- `reviewer.py` / `reviser.py` 存在但**未挂入图中**

状态对象：`multi_agents/memory/research.py` 的 `ResearchState`（TypedDict）。

### 1.3 实际启动路径

`python main.py` → uvicorn 起 FastAPI（`backend/server/app.py`）→ 前端 WebSocket `/ws` 发 `start {json}` 命令 → `handle_start_command`（`backend/server/server_utils.py`）→ `run_agent`（`backend/server/websocket_manager.py`）按 `report_type` 分派：

| report_type | 执行体 | LangGraph？ |
|---|---|---|
| `research_report`（默认） | `BasicReport` → `GPTResearcher.conduct_research()` + `write_report()` | 否 |
| `detailed_report` | `DetailedReport.run()`（逐章节） | 否 |
| `deep` | `DeepResearchSkill` 递归追问 | 否 |
| `multi_agents` | `multi_agent_runner.run_multi_agent_task` → `ChiefEditorAgent` | **是** |

### 1.4 前端实际形态

- `pnpm --filter frontend dev` 启动的是新版 `(gr)` UI（`frontend/nextjs/app/(gr)/`），不是 classic（`app/classic/`）
- 新版首页是"填空句"式选择器（`app/(gr)/_components/Brief.tsx`）
- 发起研究走 WebSocket（`lib/research/live.ts`）：`socket.send('start ' + JSON.stringify(startPayload(...)))`
- 默认 brief：`research_report` + `web` + `Objective`（`lib/research/brief.ts` 的 `DEFAULT_BRIEF`）

## 2. 选项体系与有效性矩阵

### 2.1 四个可控项

| 选项 | 参数 | 控制什么 |
|---|---|---|
| 报告类型 | `report_type` | 用哪条工作流、耗时、产出结构 |
| 数据来源 | `report_source` | 检索器：web（搜索引擎）/ local（`my-docs/`）/ hybrid（合并） |
| 语气 | `tone` | 只注入写作阶段 prompt 的文风，18 种，不影响检索 |
| 站点 | `query_domains` | 搜索域名白名单（`site:` 限定），空 = 不限 |
| MCP | `mcp_enabled/strategy/configs` | 第三数据源（见 2.3） |

### 2.2 有效性矩阵（关键陷阱）

后端分派处只有 multi_agents 分支丢弃了部分参数（`websocket_manager.py` 只传 `query/tone/headers`）：

| report_type | tone | source | sites | MCP |
|---|---|---|---|---|
| research_report | ✅ | ✅ | ✅ | ✅ |
| detailed_report | ✅ | ✅ | ✅ | ✅ |
| deep | ✅ | ✅ | ✅ | ✅ |
| **multi_agents** | ✅ | ❌ 写死 web | ❌ 写死不限 | ❌ 写死关闭 |

### 2.3 MCP 的意义

- MCP = "可编程的第三数据源"：任意 MCP server（GitHub/DB/内部服务）经 JSON 配置接入，与 web retriever 并列
- 机制：开启后 `"mcp"` 追加进 retriever 列表（`gpt_researcher/agent.py` `_process_mcp_configs`）；`MCPRetriever` 两阶段 agentic 检索（LLM 选 2-3 个工具 → 绑定工具自主多轮调用），产出作为研究上下文
- `fast` = 每次研究调一次；`deep` = 每个子问题各调一次
- 协议不限工具类型，但工具选择 prompt 明确偏向 search/retrieve/read 类（`gpt_researcher/prompts.py`）；写类工具无过滤但几乎不会被选中
- **当前状态：未启用**。服务端 `.env` 无 MCP 配置（`RETRIEVER=duckduckgo`）；MCP 配置唯一来源是前端 localStorage（key `gptr-brief`），默认 `mcp_enabled: false`
- 安全开关：`RESTRICT_CLIENT_MCP_STDIO=true` 可禁止前端传入 stdio 类型 server

### 2.4 报告语言控制

- `.env` 设 `LANGUAGE=chinese`：只作用于写作环节（`gpt_researcher/actions/report_generation.py` 的 4 处注入点），中间检索/总结保持英文——符合"只控最终输出"的要求
- multi_agents 不用核心库 Config，有自己的 `task.json` `guidelines` + `follow_guidelines` 机制（官方示例即演示语言控制）
- **已实施**：`multi_agents/task.json` 设 `follow_guidelines: true`，guidelines 含 "The report MUST be written in Chinese"；`.env` 已有 `LANGUAGE=chinese`

## 3. 数据与持久化

### 3.1 产物位置

- 一切落在 `<repo>/outputs/`（相对 backend cwd 的硬编码相对路径）
- 一次 multi_agents 运行写两批：Publisher 节点写 `outputs/run_<id>_<query>/`；backend 收尾（`generate_report_files`）写扁平的 `outputs/task_<ts>_<hash>.{md,docx,pdf,json}`——前端下载的是后者

### 3.2 data vs outputs 的本质区别

| | `data/reports.json` | `outputs/` |
|---|---|---|
| 角色 | 结构化存储（"JSON 当数据库"） | 文件产物仓库（类 S3） |
| 属主 | 唯一：backend `ReportStore`（`backend/server/app.py`） | **无属主** |
| 访问 | HTTP API（/api/reports），前端不知文件位置 | 静态路由 `/outputs` 挂载 |
| 配置口 | ✅ `REPORT_STORE_PATH` 环境变量 | ❌ 无，10 处硬编码 |
| 可重建性 | 本身是原始数据 | md/pdf/docx 可从 reports.json 的 answer 重渲染；**`outputs/images/` 是 AI 生成图本体，不可重建** |

### 3.3 outputs 硬编码清单（10 处，横跨 3 个子系统）

- backend（5 处）：`backend/utils.py` × 3（md/pdf/docx）、`backend/server/server_utils.py`（CustomLogsHandler 日志）、`backend/server/app.py` × 2（StaticFiles 挂载、/report/{id} 读 docx）
- gpt_researcher（2 处）：`llm_provider/image/image_generator.py` 和 `modelslab_image_generator.py` 的 `output_dir="outputs"` 默认参数
- multi_agents（2 处）：`agents/orchestrator.py` 和 `ag2/agents/orchestrator.py` 的 `"./outputs/"`
- 另有 `cli.py`（CLI 入口）
- URL 前缀 `/outputs` 与物理路径解耦，只需保持挂载映射即可不变

### 3.4 为什么不对称

- `data` 走"封装 + API"：路径是 ReportStore 的私有细节，天然有配置口（`REPORT_STORE_PATH` 的设计：模块级单次读 env、默认相对路径、消费类自建父目录、测试 monkeypatch）
- `outputs` 走"共享文件系统约定"：三个独立包各自硬编码同一字符串、各自 makedirs、甚至写文件函数都重复实现（multi_agents 有自己的 `file_formats.py`）——没有属主，所以没人给它设计配置入口

### 3.5 环境变量配置范式（参照系）

`backend/server/app.py` 的既有模式：`REPORT_STORE_PATH`（文件级指针）、`DOC_PATH`（目录级指针，`./my-docs`）——模块级 `os.getenv` 读一次，默认值相对 cwd，`main.py` 先 `load_dotenv()` 再 import app。

## 4. 架构定位（核心结论）

### 4.1 上游视角的三者关系

```
backend（FastAPI 胶水层）
   ├── import gpt_researcher ──────────┐
   └── import multi_agents ──┐         │
                             ↓         ↓
                    multi_agents ──import──> gpt_researcher
                    （LangGraph 应用）        （PyPI 库）
```

- `gpt_researcher`：发布到 PyPI 的独立库（月下载 ~3.3 万）
- `multi_agents`：建在库上的应用，每个 research 节点内部包装 `GPTResearcher`
- `backend`：同时引用两者的 Web 服务

### 4.2 生态调查结论（2026-12-13 全网搜索）

- GitHub 依赖图：**277 个公开仓库 + 7 个包**声明依赖 gpt-researcher pip 包
- 逐一抽查：**全部是玩具 demo / fork / 课程作业**（telepace/nexus 3 stars、jkitchin/litdb 学术 CLI、ag2 官方示例等），没有任何严肃产品自建 backend 使用该库
- multi_agents：**零第三方组件化使用**，只有 fork-and-deploy 模式
- 官方宣称的 "millions of users" 指自家托管 gptr.dev，非嵌入生态

### 4.3 最终定位

**backend + frontend 是产品本体，其余是从属依赖：**

- gpt_researcher = 研究引擎（可替换依赖）
- multi_agents = 一种报告模式（无第三方包袱，可自由收编）
- 无生态兼容性负担，改动只看自身产品需求
- `outputs/` 问题的定性：产品内部技术债，无外部理由存在

### 4.4 upstream 边界纪律

```
上游领土（只同步，不修改）          产品领土（随意改）
─────────────────────────         ─────────────────────────
gpt_researcher/                   backend/
multi_agents/                     workflows/（规划）
                                  frontend/nextjs/
```

- 需要给上游包附加的信息（注册元数据、能力声明）一律放在产品侧，绝不侵入上游文件
- 例外：`multi_agents/task.json` 是上游设计的用户可编辑配置位

## 5. 自定义 LangGraph 工作流接入（已定论的方案）

### 5.1 两种模式的取舍

| | 模式 A：进程内插件 | 模式 B：独立 LangGraph Server |
|---|---|---|
| 机制 | 图在 backend 进程内 `compile().ainvoke()` | `langgraph dev` 起第二个服务，前端 SDK 直连 |
| 数据面 | 完整接入产品（Archive、文件产物） | 全部绕过 |
| **结论** | ✅ **选定** | ❌ 否决（违反"有且只有 backend 一个服务"） |

注：模式 B 现为 multi_agents 预留（根 `langgraph.json` + classic 页面的 `Langgraph.js`），不涉及任何编译/pyc，但需要第二个常驻服务。

### 5.2 模式 A 契约（已被 multi_agents 验证）

- 入口：`async def run(query, websocket=None, stream_output=None, tone=None, headers=None) -> dict`
- 返回：至少含 `"report"` 键的 dict
- 图输入：`ainvoke({"task": task_dict})`；state、节点数、业务语义接入层完全不管
- 流式：`stream_output(type, content, output, websocket)` 回调；前端识别 `report/report_complete/path/error/images/logs/human_feedback` 等类型
- 注册进分派后自动同时获得 WS 和 REST（`POST /report/`）两种触发

### 5.3 架构三件套

1. **代码**：顶层 `workflows/` 目录，一个工作流一个子包，`report_type` = 目录名；每包含固定入口 `main.py` 和自有配置 `task.json`；共享代码等第三个工作流证明模式后再提取（不提前抽象）
2. **接入**：注册表 `{workflow_id → entry callable}` 取代 `report_type == "multi_agents"` 特权分支；动态 import 加载；统一注入契约（query/stream_output/websocket/tone/headers）；工作流自描述元数据（id/label/hint/capabilities）写在注册表一侧
3. **前端发现**：backend 暴露能力清单接口（如 `GET /api/workflows`），前端选项动态渲染；capabilities 驱动 UI 灰化不适用的选项（修复 multi_agents 静默忽略 source/sites 的缺陷）

### 5.4 multi_agents 处置决策

**需要跟上游同步** → 原地保留，只做逻辑收编：

- 物理位置、文件结构、langgraph.json、task.json 全部与上游一致
- 注册表中作为普通一行，动态 import 现有入口
- 不为其改任何上游文件内部代码
- 物理搬迁到 `workflows/multi_agents/` 留作未来可选重构（注册与位置解耦，随时可后补）

## 6. 当前环境配置快照

- `RETRIEVER=duckduckgo`（.env）
- `LANGUAGE=chinese`（.env）
- MCP：未启用
- `multi_agents/task.json`：`follow_guidelines: true`，guidelines 含中文输出要求
- `data/` 未入 .gitignore（上游遗漏；内容为私人研究历史）
