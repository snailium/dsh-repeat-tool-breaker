# Repeat tool breaker

Stops stuck agent turns before they burn the context: an identical tool call repeated too
often, a target that keeps failing, and a shell command that fetches over HTTP while the
fetch tool is the better route.

## Components

| Component | What it does | Where to configure |
|---|---|---|
| **Repeat tool breaker** (`repeat-tool-breaker`) | Detects repeated calls and consecutive failures; warns first, then demands a progress summary, then blocks | the **Repeat tool breaker** row |
| **Web fetch file** (`web-fetch-file`) | `web_fetch_file(url)` — downloads a URL to a file in the workspace and returns the path, not the body | the **Web fetch file** row |

## Settings worth knowing

**Repeat tool breaker**

| Field | Meaning |
|---|---|
| `blockShellHttp` | Refuse a shell command that fetches over HTTP and point the model at `web_fetch_file` |
| `shellHttpBlock` | The command names the block refuses (default: `curl`, `wget`, `httpie`, …) |
| `warnAt` / `summarizeAt` | The two advisory stages (7 / 11 by default): warn, then ask for a written status summary |
| `failWarnAt` / `failLimit` | The failure track: warn after N consecutive failures (3), block at 5 |
| `limits` | Per-measure caps (`exact`, `cmd`, `net`, `sink`, `host`, …) — a measure reaches its cap, the gate fires |
| `convergeAfter` / `convergeRelief` / `convergeFloor` | Each refusal-sustained loop compacts and narrows the window (10 → 5 → 3 → 2 …) so the escalation stays cheap |

**Web fetch file**

| Field | Meaning |
|---|---|
| `fetchWithCurl` | **On by default**: curl downloads any content type (PDF, images, archives) and follows cross-origin redirects. Off = the platform backend (text only, its own caps) |
| `allowPrivateHosts` | Whether loopback and private addresses are allowed (**on by default**) |
| `outputDir` / `maxBytes` / `timeoutMs` / `maxRedirects` | Where files land and the transfer limits |

## How a block reads

A blocked call returns `REPEAT_TOOL_BLOCKED: …` or `SHELL_HTTP_BLOCKED: …` as the tool result.
The text names the measure that hit, what it counted, and what to do instead —
`web_fetch_file` for a refused shell fetch, a different call or the partial answer for a
repeat. Nothing is silently dropped.

## Notes

- The **host** measure counts calls that produced nothing: a crawl of distinct pages that
  return data does not accumulate, while a target that keeps failing does.
- `web_fetch_file` is the replacement a `SHELL_HTTP_BLOCKED` denial points at. If the tool is
  unavailable, the block stands down rather than stranding the network.
- Requires **dsh 0.3.x**. For dsh 0.1.7 / 0.2.x use `dsh-repeat-tool-breaker@0.11.x`; for dsh
  0.1.5 use `@0.7.x`.

## Links

- Source and full developer documentation: the repository README
- Issues: the repository issue tracker
