# zops — 给 ZCode 的 Windows 省 token 工具集（中文说明）

单文件 PowerShell MCP 插件，给 ZCode agent **17 个省 token 工具**：封顶读文件、代码搜索、原子编辑、按命令类型压缩输出、密钥遮蔽等。所有输出有预算，所有失败都诚实。

> agent 的 token 大头不是任务本身，而是原始命令输出和整文件倾倒。zops 把这些全部封顶、清洗、结构化。

## 环境要求

- Windows 10/11
- PowerShell 7（`pwsh`）——必需
- 可选：Git（更好的 diff）、任意 Node 运行时——全部自动探测，缺了不影响

## 安装

### 方式 A — 插件市场

marketplace 里有 `zops@dev-zops` 就直接装，装完重启 ZCode。

### 方式 B — 手动

1. clone 或下载本仓库
2. 整个文件夹拷进 ZCode 插件缓存：

```
C:\Users\<你>\.zcode\cli\plugins\cache\<marketplace>\zops\<version>\
```

3. 在 `C:\Users\<你>\.zcode\cli\config.json` 里启用：

```json
"plugins": { "enabledPlugins": { "zops@dev-zops": true } }
```

4. 重启 ZCode 即可，MCP server 自动拉起。

## 17 个工具速览

| 工具 | 作用 |
|---|---|
| `read` | 分页读文件（offset/limit/tail），字符预算，自动识别 UTF-8/BOM/UTF-16/GB18030 |
| `grep` | 跨文件正则搜索，命中封顶，密钥自动遮蔽，90 秒跨轮判重（`force` 绕过） |
| `tree` | 目录树，深度/条目封顶，跳过 node_modules/.git/... |
| `glob` | 文件名 glob 枚举（`**/*.ps1`、`src/**/*.ts`）：平铺路径列表，按修改时间倒序 |
| `run` | Shell 执行（cmd/PowerShell/pwsh/bash）：输出封顶（长输出中段带行号采样）、超时杀进程树、可选 rtk 式 `smart` 压缩、危险命令门禁、密钥遮蔽、90 秒跨轮判重（`force` 绕过） |
| `edit` | 原子查找替换，`expected_count` 防呆——0 命中或次数不符直接报错不落盘 |
| `write` | 新建文件，显式编码（补 `edit` 只能改已有文件的空缺）；`.ps1`/`.psm1` 默认 utf8-bom，非 ASCII 脚本在 Windows PowerShell 5.1 下也能正确解析 |
| `diff` | 双文件对比，git 优先，无 git 走粗粒度回退，输出封顶 |
| `outline` | 代码骨架：def/class/fn/interface 按语言识别，单文件或目录 |
| `status` | 一次拿全：git 状态、文件总量、最大文件、大日志、磁盘 |
| `doctor` | 环境体检：shell/python/git/node、磁盘、temp、编码提示 |
| `notes` | 按工作区持久化便签——一条笔记一个 markdown 文件，list 只回名字（内容用 `get` 拉取）；上限 50 条、单条 8000 字符，set/delete 留 `.bak` 回滚 |
| `replace` | 跨文件批量替换：默认 dry-run，`apply` + `expected_files` 才写；正则匹配不区分大小写；替换文本按字面写入（`$1`/`$&` 不展开） |
| `json` | JSON 校验/速览/点路径取值；均匀数组输出 TOON 式无损表格 |
| `port` | 端口 → PID → 进程名；可 kill（需 confirm） |
| `http` | 本机可达的结构化 HTTP 探测（status/耗时/大小/body） |
| `stats` | 用量账本：调用数、输出字符、估算 token（~chars/4），按工具/按天 |

## 可选工具：`pack`（`ZOPS_PACK=1` 启用）

| 工具 | 作用 |
|---|---|
| `pack` | 把仓库打包成**单个** digest 文件，供一次性喂给外部模型（repomix 生态位）：`.gitignore` 感知，跳过凭据形文件名/二进制/超大文件，`mode: full|structure`，带 token 估算。不要用于 agent 循环——循环内 grep/read 活树更省。 |

## 三承诺（run smart / 遮罩 / 所有过滤器）

1. **绝不卡死**——过滤器出错就回退原始输出
2. **绝不更差**——只有严格变短才采用过滤结果
3. **绝不隐藏**——被截断的输出会写明完整版保存在哪

## 安全护栏

- 危险命令（`rm -rf`、`del /s`、`git reset --hard`、`format X:` 等）**默认拒绝**，`confirm: true` 才放行
- 密钥形状的字符串（API key、JWT、私钥）在 `run`/`grep` 输出里**自动遮蔽**为 `[REDACTED:*]`；`read` 不遮蔽（编辑带密钥的配置文件必须无损）
- `replace` 默认 dry-run；写盘需要 `apply: true` 并可用 `expected_files` 锁定影响面

## 环境变量（全部可选）

| 变量 | 作用 |
|---|---|
| `ZOPS_DATA_DIR` | notes/stats 数据目录。默认 `%LOCALAPPDATA%\zops`。 |
| `ZOPS_DISABLE_GIT` | 置 1 强制走无 git 回退路径（粗粒度 diff 等）。 |
| `ZOPS_READONLY` | 置 1/true/yes/on：写文件类工具（edit、write、replace 的 apply:true、notes 的 set/delete/clear）一律以只读错误拒绝且零落盘；其余值/未设 = 完整模式。只读模式下 tools/list 会给这 4 个工具加标记。口径注：`run` 仍执行命令（危险命令门照常生效），`port` kill 仍终止进程。 |
| `ZOPS_PACK` | server 启动前置 1/true/yes/on 才注册可选 `pack` 工具（此时 18 个工具）。默认关。 |
| `ZOPS_TOOL_CATALOG` | 配合 `ZOPS_PACK=1`，置 1/true/yes/on 注册可选元工具 `tool_catalog`（名称 + 简短签名/描述，支持 `query` 关键词过滤）。默认关。 |
| `ZOPS_DENY_TOOLS` | 逗号分隔的工具名，从 `tools/list` 隐藏并在 `tools/call` 拒绝，如 `run,port`。默认不设（17 个全可见）。 |
| `ZOPS_MAX_OUTPUT` | 单条响应 `part` 的字符上限；超限返回 `{part, truncated, omitted_chars, limit}`。仅限制 `part` 字符数，整条 JSON 行含转义与包装字段开销可能略超上限。默认 0（不限制）。 |
| `ZOPS_MAX_INPUT_LINE` | 单行 stdin 字符上限；超限返回 `-32600` 结构化错误且会话继续。默认 0（不限制）。 |
| `ZOPS_MAX_JSON_DEPTH` | `ConvertFrom-Json` 最大嵌套深度；超深行返回 `-32600`、语法错误返回 `-32700`，会话继续。默认 0（PowerShell 默认）。 |
| `ZOPS_CONCURRENCY` | `tools/call` 最大并发 worker 数（1-16），默认 1。响应按请求顺序输出；`notifications/cancelled` 带 `requestId` 可停止在途调用并杀掉子进程树。 |

## 限制

- ZCode 宿主对单次 MCP 调用约 30 秒上限——长构建/长测试走宿主的后台 shell
- 无需管理员权限；数据目录、临时脚本、插件缓存都可放任意盘
- 编码自动探测（无 BOM 时）：UTF-16LE 文件若开头 2KB 被低字节为 0x00 的字符（如 U+4E00、全角空格）占据超过 60%，可能被误读为 UTF-16BE——普通中英文正文不会触发；带 BOM 的文件永远精确
- 纯 CJK 且不含任何 ASCII 字节的无 BOM UTF-16 文件按 GB18030 解（两者字节结构相同，按更常见的编码取舍）；若字节流恰好也是合法 GB18030（含 C1/PUA 四字节区）同样按 GB 解
- 开头字节命中已知二进制签名（MZ/PK/GIF/RIFF/PDF/gzip/7z/ELF/JPEG/PNG）的文本文件会被 `grep`/`replace` 当二进制跳过
- `replace` 的模式按 UTF-16 码元匹配——星形字符（emoji、CJK 扩展 B）是两个码元，`\S` 这类宽模式会替换成两个字符；要整字符替换请用字面代理对
- `run`/`grep` 对 90 秒内字节级相同的大输出（≥1024 字符）返回指向先前结果的 stub；`force: true` 绕过。判重表存于 server 进程内——live 会话跨轮生效，独立的 stdio 调用天然不触发
- **核心仅用标准库**：`mcp/server.ps1` 零外部模块/包依赖，JSON、编码、正则、文件系统与进程处理全部来自 PowerShell 7 / .NET 基础类库。例外是刻意调用系统内置 exe 或平台 API 的工具：`run`（shell）、`port`（Get-NetTCPConnection/Get-NetUDPConnection/Get-Process/Stop-Process）、`diff`（git）、`status`（git + .NET DriveInfo 磁盘信息）、`doctor`（shell/工具探测）、`http`（.NET HttpWebRequest），以及 kernel32 P/Invoke（SetHandleInformation）与 .NET DriveInfo。运行时不下载、不安装任何东西

## 测试

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tests\test_stdio.ps1
```

227 项 stdio JSON-RPC 端到端断言（17 个工具 + 错误路径 + 编码往返 + 只读门禁 + 可选 pack + README/tools-list 防漂移断言），文件重定向驱动真实 server 进程，确定性、无交互管道。这是唯一测试套件；已退役的 PS 5.1 门禁脚本归档在 `archive/ps51/test_ps51.ps1`，仅供查阅，不再属于当前基线。

## 致谢

- [rtk (Rust Token Killer)](https://github.com/rtk-ai/rtk) —— 按命令类型过滤输出的理念与三承诺
- [dsh-ops / dsh-std](https://github.com/T-Auto/dsh-std) 与 [awesome-dsh-plugin](https://github.com/awesome-dsh-plugin/awesome-dsh-plugin) 社区 —— 工具缝隙的灵感与塑造本插件的编码坑
- 为 [ZCode](https://zcode.ai) 而建

## 许可

MIT + NO CLAUDE 许可（MITNC-1.0），见 [LICENSE](LICENSE)。
