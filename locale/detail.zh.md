# 重复工具断路器

在卡住的回合消耗完上下文之前把它停下来：同一个工具调用反复出现、同一个目标连续失败、
以及工具已经可用时还从 shell 里发起 HTTP 取数。

## 组件

| 组件 | 作用 | 在哪里配置 |
|---|---|---|
| **重复工具断路器**（`repeat-tool-breaker`） | 检测重复调用与连续失败：先提示，再要求写进度总结，最后拦截 | **重复工具断路器** 那一行 |
| **网页文件抓取工具**（`web-fetch-file`） | `web_fetch_file(url)` —— 把 URL 下载成工作区里的文件，只返回路径而不是正文 | **网页文件抓取工具** 那一行 |

## 值得了解的配置

**重复工具断路器**

| 字段 | 含义 |
|---|---|
| `blockShellHttp` | 拒绝从 shell 发起的 HTTP 取数，并引导模型改用 `web_fetch_file` |
| `shellHttpBlock` | 被拦截的命令名（默认 `curl`、`wget`、`httpie` 等） |
| `warnAt` / `summarizeAt` | 两级提示（默认 7 / 11）：先轻提示，再要求写出进度总结 |
| `failWarnAt` / `failLimit` | 失败轨道：连续失败 3 次提示，5 次拦截 |
| `limits` | 各项度量的上限（`exact`、`cmd`、`net`、`sink`、`host` 等），任一达到上限即触发门禁 |
| `convergeAfter` / `convergeRelief` / `convergeFloor` | 每次被拒后触发压缩并收紧窗口（10 → 5 → 3 → 2 …），让升级保持低成本 |

**网页文件抓取工具**

| 字段 | 含义 |
|---|---|
| `fetchWithCurl` | **默认开启**：用 curl 下载任意内容类型（PDF、图片、压缩包），并跟随跨源重定向。关闭则用平台后端（仅文本，受其限制） |
| `allowPrivateHosts` | 是否允许本机回环与内网地址（**默认允许**） |
| `outputDir` / `maxBytes` / `timeoutMs` / `maxRedirects` | 文件落盘目录与传输限制 |

## 拦截信息怎么读

被拦的调用会以 `REPEAT_TOOL_BLOCKED: …` 或 `SHELL_HTTP_BLOCKED: …` 作为工具结果返回，文本里写明
命中哪条度量、计数几何、以及应改做什么 —— 被拒的 shell 取数会指向 `web_fetch_file`，重复调用则提示换一个
调用或直接给出已有结果。不会静默丢弃。

## 说明

- **host** 度量只计"没有产出"的调用：逐页抓取且每页都拿到了数据不会累积，而反复失败的目标会。
- `web_fetch_file` 是 `SHELL_HTTP_BLOCKED` 指向的替代工具；若该工具不可用，拦截会主动让路，避免把网络
  完全堵死。
- 要求 **dsh 0.3.x**。dsh 0.1.7 / 0.2.x 请用 `dsh-repeat-tool-breaker@0.11.x`；dsh 0.1.5 用 `@0.7.x`。

## 链接

- 源码与完整开发者文档：仓库 README
- 问题反馈：仓库 issue 跟踪器
