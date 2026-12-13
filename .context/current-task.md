# 当前任务：独立完成 GPTR_DATA_DIR 前置改造

## 1. 目标与本期边界

本期仅实现产品服务的 `GPTR_DATA_DIR` 改造，为后续安装、后台运行和升级提供前置能力。此改造必须可以独立实施、验证和提交，不依赖后续 brew 工作。

预期效果：开发阶段从项目根目录启动时继续在项目内读写；部署阶段由启动环境提供一个外部绝对路径，全部产品运行数据与 `.env` 使用该目录。

本期不包含：

- brew formula、安装/升级脚本、service 定义及 bin 链接的实现。后续 bin 应指向当前安装版本。
- LangGraph 工作流注册表、能力发现接口及前端选项改造。
- 搬迁、重构或修改 `gpt_researcher/`、`multi_agents/` 上游内部代码。
- 报告导出格式、下载协议或 URL 的重构。
- 历史数据迁移、旧配置兼容机制、数据库替换。不存在历史数据，无需设计迁移。
- 独立 CLI、独立 `deep_agents/` 程序及 benchmark 入口改造；本期覆盖 backend 产品服务的启动与执行链路。

## 2. 已确认的配置契约

### 2.1 唯一目录变量

唯一对外目录变量为 `GPTR_DATA_DIR`。其他运行路径均由它派生，不接受独立覆盖。

```python
data_dir = Path(os.getenv("GPTR_DATA_DIR") or ".").resolve()
```

- 未设置或为空：使用初始化时的当前工作目录。开发时从项目根目录启动。
- 设置了值：使用指定目录。后续 brew 保证传入完整绝对路径。
- 不增加必填校验、相对路径拒绝逻辑、路径白名单、安装目录探测或项目目录回退。
- 不硬编码 `/opt/homebrew`、`/usr/local` 或用户目录，不运行 brew 命令获取路径。
- 根目录在启动时确定一次，服务运行期间不切换，不通过请求动态修改。

### 2.2 固定目录布局

```text
<data_dir>/
├── .env
├── data/
│   └── reports.json
├── outputs/
│   ├── 报告文件（md/pdf/docx）
│   ├── 研究过程记录（json）
│   ├── images/
│   └── run_*/
├── my-docs/
└── logs/
    ├── app.log
    └── screenshots/
```

内部路径字段：

| 字段 | 派生规则 |
|---|---|
| `data_dir` | 上述唯一根目录 |
| `env_file` | `data_dir / '.env'` |
| `report_store_path` | `data_dir / 'data' / 'reports.json'` |
| `outputs_dir` | `data_dir / 'outputs'` |
| `images_dir` | `outputs_dir / 'images'` |
| `documents_dir` | `data_dir / 'my-docs'` |
| `logs_dir` | `data_dir / 'logs'` |

这些是内部派生值，不是新增环境变量。按需创建固定目录，不预先创建报告或历史数据文件。目录创建失败时让实际异常正常暴露，不静默换目录。

### 2.3 版本代码与运行数据的边界

- `multi_agents/task.json` 是代码资源，跟随当前程序版本，不是用户配置。保留按模块位置读取的行为。
- 未来的 `workflows/` 及其 task/config 文件同样是版本代码，跟随升级，不复制到数据目录。
- frontend 静态资源、PDF CSS 等程序资源继续按代码位置读取。
- 不新增外部 task 配置、用户覆盖文件或 workflow 配置合并机制。

## 3. .env 加载方案

当前 `main.py` 调用无参数 `load_dotenv()`；加载来自 python-dotenv，不是 Uvicorn 因文件名自动加载。无参数调用会自动寻找 `.env`，不能用它保证读取运行数据目录中的文件。

改造后：

1. 先从进程环境确定 `data_dir`，再定位 `.env`。
2. 显式加载 `data_dir / '.env'`，使用 `override=False`，已有进程环境变量优先。
3. `.env` 保留 API key、模型、检索器、语言、日志级别等非目录运行配置。
4. `GPTR_DATA_DIR` 由外部启动环境提供，不能通过刚加载的 `.env` 再次改变根目录。加载后将进程中的根目录值固定为已确定的绝对路径，防止 `.env` 的同名项造成不一致。
5. `.env` 缺失时允许依赖进程环境运行，不自动生成或覆盖用户文件。本期不实现安装时创建 `.env` 的脚本。

上游 `multi_agents/main.py`、ag2 入口仍会再次调用无参数 `load_dotenv()`。产品完成显式加载后，需要关闭后续自动加载，防止读入安装目录或父目录中的其他 `.env`，不修改上游文件。

实现方向：产品加载后设置内部开关 `PYTHON_DOTENV_DISABLED=true`。当前本地 python-dotenv 支持此开关；实现时确认支持版本并按需提高 `pyproject.toml` 中的最低版本要求，同步仓库实际使用的锁文件。该开关由产品启动层管理，不新增用户配置入口。若进程已设置此开关，应保证产品自己的唯一 `.env` 加载仍按上述契约执行，可通过 `dotenv_values()` 解析后按 `setdefault` 注入环境实现。

## 4. 兼容上游的实现方式

产品启动阶段执行一次：

```python
os.chdir(data_dir)
```

之后整个进程保持该工作目录，不在请求、工作流或异步任务中临时切换。

原因是上游已存在一致的相对写入约定：

- 图片 provider 写入 `outputs/images/`。
- multi_agents orchestrator 写入 `./outputs/run_*/`。
- 抓取调试截图写入 `logs/screenshots/`。

固定工作目录即可让这些写入落到指定根目录，无需修改上游、运行时 monkeypatch 或派生替代工作流。初始化提前创建 `logs/` 等父目录。

backend 已有 `outputs/` 相对写入、静态挂载、研究 JSON 的 `relpath()` 及 PDF 图片相对解析可继续沿用。当前下载行为没有问题，不把本期扩展为路径与 URL 抽象重构。

现有接口返回 `outputs/xxx.pdf`，前端请求 `/outputs/xxx.pdf`，backend 挂载 `outputs/`。改造后保持这条契约及 `/outputs/images/...` 引用不变，只改变实际工作目录。

## 5. 启动顺序与代码修改点

### 5.1 新增产品运行初始化模块

建议新增 `backend/runtime.py`，管理路径派生与一次性初始化。保持轻量，不导入研究引擎、LangGraph 或 app。

初始化顺序：

1. 确定启动时的 `data_dir`。
2. 创建固定运行目录。
3. 显式加载唯一 `.env`，固定根目录值并关闭后续自动加载。
4. 切换工作目录到 `data_dir`，设置供依赖使用的派生路径。
5. 返回同一个内部路径对象，供日志、ReportStore、上传文档等消费。

初始化需幂等：`main.py` 与 app 都调用时，不重复加载 `.env`、重新解释当前目录或切换根目录。统一使用同一个模块导入路径，避免现有 `server.*` / `backend.server.*` 两种导入方式造成重复状态。只做实现这一目标所需的最小导入调整，不顺带整理整个 backend 包结构。

### 5.2 `main.py`

- 用统一初始化替代无参数 `load_dotenv()`。
- 初始化发生在读取环境配置、创建日志 handler 和导入 app 之前。
- 日志目录固定使用派生的 `logs_dir`，删除读取 `LOG_DIR` 及默认定位到代码目录的逻辑。
- 保留现有日志级别、轮转、控制台输出与 `LOG_TO_FILE` 行为。

### 5.3 `backend/server/app.py`

- 直接通过 Uvicorn 导入 app 时也执行统一初始化，必须早于导入读取环境或创建研究引擎的模块。不能只放在 lifespan；导入阶段已有配置读取。
- ReportStore 直接使用派生的 `report_store_path`，不再读取 `REPORT_STORE_PATH`。
- 上传、列举、删除文档使用派生的 `documents_dir`。
- 保留现有 `/outputs` 静态挂载与报告读取接口的行为。
- 程序静态资源继续按模块位置读取。

### 5.4 `backend/run_server.py`

- 删除 `os.chdir(backend_dir)`。
- 接入统一初始化，确保从任意初始工作目录启动时遵守相同规则。
- 保证入口脚本可导入规范的产品初始化模块；不顺带改变 host、port、reload 等无关行为。

### 5.5 旧目录入口收口

| 现有入口 | 本期处理 |
|---|---|
| `REPORT_STORE_PATH` | 产品不再读取 |
| `LOG_DIR` | 产品不再读取 |
| `DOC_PATH` | 不接受外部覆盖；初始化后强制设为派生文档目录的绝对路径，供上游读取 |
| 新的 `OUTPUT_DIR`、`IMAGE_DIR` 等 | 不引入 |

`backend/server/server_utils.py` 的配置生成与环境更新逻辑不能在初始化后重新修改目录值。对现有目录项及根目录项做最小范围收口，其他 API key 等配置行为保持不变。不新增路径配置 API。

`backend/server/logging_config.py` 如被产品路径使用，统一消费派生日志目录；不修改上游同名模块。

`backend/utils.py` 的现有导出逻辑原则上保留，通过固定工作目录生效；只有验证发现与本任务直接相关的问题才做必要调整。

### 5.6 配置与文档

- `.env.example` 移除独立 `DOC_PATH` 等路径配置项，说明 API key 等配置放在数据根目录的 `.env` 中。
- 说明 `GPTR_DATA_DIR` 由启动环境提供；不在 `.env.example` 放置会暗示可自举定位的有效根目录赋值。
- 更新实际启动文档中的开发和指定目录示例。开发默认当前目录，部署值由外部传入。
- 不修改私人 `.env`，不将密钥写入文档或测试。

## 6. 验证与验收标准

使用临时目录和必要的依赖替身验证路径与启动顺序，不要求为此发起真实付费研究。测试重点是配置行为、入口集成和已有产物链路，避免测试实现细节。

1. `GPTR_DATA_DIR` 未设置或为空时，根目录是启动时当前目录，读取其中的 `.env`。
2. 指定外部绝对路径、从另一个目录启动时，读取外部 `.env`，运行数据写入该根目录。
3. 进程中的 API key 等值优先于 `.env`；安装目录或父目录的另一份 `.env` 不会被上游补充加载。
4. 外部环境或 `.env` 中的旧 `DOC_PATH`、`LOG_DIR`、`REPORT_STORE_PATH` 不会改变派生路径；配置更新接口也不能改变根目录或派生目录。
5. 重复初始化保持同一个根目录和配置，不重复加载或切换。
6. `main.py`、直接 Uvicorn 导入 app、`backend/run_server.py` 均遵守统一规则。
7. backend 报告与研究 JSON、上游图片和 multi_agents 相对产物路径均落到根目录下；`research_report`、`detailed_report`、核心库 `deep`、`multi_agents` 产品模式继续可用。
8. 上传、列举、删除文档与 local/hybrid 检索使用同一派生目录。
9. 下载返回值、`/outputs` 路由、图片 URL 与 PDF 图片解析保持现有行为。
10. `multi_agents/task.json`、静态资源和未来 workflow 代码资源仍按程序位置定位，不受工作目录变化影响。

运行与修改范围相符的现有测试及新增的初始化集成测试。涉及 PDF 时确认已有原生依赖是否可用，区分环境缺失与改造失败；不扩展为无关测试修复。

## 7. 完成定义

本期完成后，应用只需接收一个 `GPTR_DATA_DIR` 即可在项目外运行并保存自身运行数据；开发时不配置该变量仍使用当前目录。外部 `.env` 的读取确定且唯一。现有报告、下载、工作流语义保持不变。

代码变更、配置说明与验证形成独立提交，不混入 brew、升级脚本、工作流架构或历史迁移工作。
