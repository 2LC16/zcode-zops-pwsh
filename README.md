# zops — token-efficient Windows ops toolkit for ZCode

A single-file PowerShell MCP plugin that gives ZCode agents **17 token-saving tools** for everyday work on Windows: capped file reads, code search, atomic edits, smart command output filtering, secret masking, and more. Every output is budgeted; every failure is honest.

> ~60–90% of an agent's token spend is raw command output and file dumps. zops caps and cleans all of it.

## Why

AI coding agents burn most of their tokens on things that are not the task: full file dumps, verbose build logs, 40-line `git status` output, and re-reading files they already edited. zops replaces those calls with budgeted, structured, encoding-aware equivalents.

## Requirements

- Windows 10/11
- PowerShell 7 (`pwsh`) — required
- Optional: [Git](https://git-scm.com/) (better diffs), any Node.js runtime — all auto-detected, all optional

## Install

### Option A — plugin marketplace

If your ZCode marketplace lists `zops@dev-zops`, install it there and restart ZCode.

### Option B — manual

1. Clone this repo (or download and extract).
2. Copy the whole folder into your ZCode plugin cache:

```
C:\Users\<you>\.zcode\cli\plugins\cache\<marketplace>\zops\<version>\
```

3. Enable it in `C:\Users\<you>\.zcode\cli\config.json`:

```json
"plugins": { "enabledPlugins": { "zops@dev-zops": true } }
```

4. Restart ZCode. Done — the MCP server spawns automatically.

## The 17 tools

| Tool | What it does |
|---|---|
| `read` | Paged file reads (offset/limit/tail), char-budgeted, auto-detects UTF-8/BOM/UTF-16/GB18030 |
| `grep` | Regex search across files/dirs, capped matches, secret masking, 90s cross-turn dedup (`force` bypasses) |
| `tree` | Directory tree with depth/entry caps, skips node_modules/.git/... |
| `glob` | File-name glob enumeration (`**/*.ps1`, `src/**/*.ts`): flat path list, newest first, capped |
| `run` | Shell runner (cmd/PowerShell/pwsh/bash): capped output with line-number-sampled middle, timeout tree-kill, rtk-style `smart` filtering, dangerous-command gate, secret masking, 90s cross-turn dedup (`force` bypasses) |
| `edit` | Atomic find/replace with `expected_count` guard — 0 hits or mismatch = error, nothing written |
| `write` | Create new files with explicit encoding (complements `edit`); `.ps1`/`.psm1` default to utf8-bom so non-ASCII scripts also survive Windows PowerShell 5.1 |
| `diff` | Capped two-file diff via git, coarse fallback without |
| `outline` | Code skeleton scan: def/class/fn/interface per language, file or dir |
| `status` | One-call workspace snapshot: git, file totals, largest files, big logs, disk |
| `doctor` | Environment health: shells, python/git/node, disk, temp, encoding notes |
| `notes` | Per-workspace scratchpad — one markdown file per note, names-only list (pull content with `get`); 50 notes max, 8000 chars each, rolling `.bak` on set/delete |
| `replace` | Multi-file regex replace: dry-run by default, `apply` + `expected_files` writes; regex matching is case-insensitive; replacement text is literal (`$1`/`$&` are written verbatim, no group expansion) |
| `json` | JSON validate/inspect: structure summary, dot-path query, TOON-style lossless tables for uniform arrays |
| `port` | Port → PID → process name; optional kill with confirm |
| `http` | Local-capable structured HTTP probe (status/duration/size/body) |
| `stats` | The ledger: calls, output chars, estimated tokens (~chars/4), per tool/day |

## Optional tool: `pack` (opt-in via `ZOPS_PACK=1`)

| Tool | What it does |
|---|---|
| `pack` | Pack a repo into ONE digest file for feeding an **external** model (the repomix niche): `.gitignore`-aware, skips credential-shaped names/binary/oversized files, `mode: full|structure`, token estimates. Never for agent loops - grep/read the live tree instead. |

## The rtk-style promises (for `run smart`, masking, and every filter)

1. **Never blocks** — if a filter fails you get the raw output.
2. **Never worse** — filtered output is only used when strictly shorter.
3. **Nothing hidden** — truncated output names where the full version is kept.

## Safety rails

- Dangerous commands (`rm -rf`, `del /s`, `git reset --hard`, `format X:`, ...) are **refused** unless `confirm: true`.
- Secret-shaped strings (API keys, JWTs, private keys) are **masked** as `[REDACTED:*]` in `run`/`grep` output unless `raw: true`. (`read` stays unmasked so editing config files stays lossless.)
- `replace` is dry-run by default; writing requires `apply: true` and can be pinned with `expected_files`.

## Environment variables (all optional)

| Var | Effect |
|---|---|
| `ZOPS_DATA_DIR` | Where `notes`/`stats` store data. Default: `%LOCALAPPDATA%\zops`. |
| `ZOPS_DISABLE_GIT` | Set to force git-off fallback paths (coarse diff, no git in status/doctor). |
| `ZOPS_READONLY` | Set to 1/true/yes/on: the file-writing tools (edit, write, replace with apply:true, notes set/delete/clear) refuse with a read-only error and write nothing. Anything else (or unset) = full mode. tools/list marks the four tools while active. Scope note: `run` still executes commands (the dangerous-command gate stays in force) and `port` kill still stops processes. |
| `ZOPS_PACK` | Set to 1/true/yes/on at server start to register the optional `pack` tool (18 tools instead of 17). Default off. |
| `ZOPS_TOOL_CATALOG` | With `ZOPS_PACK=1`, set to 1/true/yes/on to register the opt-in `tool_catalog` meta tool (name + short signature/description, optional `query` keyword filter). Default off. |
| `ZOPS_DENY_TOOLS` | Comma-separated tool names hidden from `tools/list` and refused on `tools/call`, e.g. `run,port`. Default unset (all 17 visible). |
| `ZOPS_MAX_OUTPUT` | Per-response `part` character cap; over-limit replies are replaced with `{part, truncated, omitted_chars, limit}`. It limits `part` characters only — the full JSON line can be slightly longer due to escaping and wrapper fields. Default 0 (no cap). |
| `ZOPS_MAX_INPUT_LINE` | Max stdin line length in characters; over-limit lines get a `-32600` error and the session continues. Default 0 (no cap). |
| `ZOPS_MAX_JSON_DEPTH` | Max JSON nesting depth for `ConvertFrom-Json`; over-deep lines get `-32600` and malformed lines get `-32700` parse error; the session continues. Default 0 (PowerShell default). |
| `ZOPS_CONCURRENCY` | Max concurrent `tools/call` workers (1-16), default 1. Responses are emitted in request order; `notifications/cancelled` with `requestId` stops an in-flight call and kills its child process tree. |

## Notes and limits

- The ZCode host caps a single MCP call at ~30s — run long builds/tests through the host's background shell instead.
- `run` masks secrets in output; `read` does not (editing files with keys must stay lossless).
- Works without admin rights. Data dir, temp scripts and the plugin cache can all live on any drive.
- Encoding auto-detection heuristics (no BOM): a UTF-16LE file whose first 2KB is dominated by characters from the U+xx00 columns (e.g. walls of U+4E00 with fullwidth spaces) can be misread as UTF-16BE — plain prose never hits this; files with a BOM are always exact.
- A BOM-less UTF-16 file that is pure CJK with no ASCII byte at all decodes as GB18030 (the two byte structures are identical; the more common encoding wins). A BOM-less UTF-16 byte stream that happens to be valid GB18030 (C1/PUA four-byte ranges) also decodes as GB18030.
- Text files whose first bytes look like a known binary signature (MZ/PK/GIF/RIFF/PDF/gzip/7z/ELF/JPEG/PNG) are skipped by `grep`/`replace` as binary.
- `replace` patterns match per UTF-16 code unit — an astral character (emoji, CJK Ext-B) is two units, so wide patterns like `\S` replace it with two characters; use the literal surrogate pair to replace it whole.
- `run`/`grep` dedup identical large outputs (≥1024 chars) within 90 seconds as a stub pointing at the earlier result; `force: true` bypasses. The dedup map lives in the server process, so it spans turns in a live session but never triggers across separate stdio spawns.
- **Standard-library only core**: `mcp/server.ps1` has zero external module or package dependencies — JSON, encoding, regex, filesystem and process plumbing all come from PowerShell 7 / .NET BCL. The only exceptions are tools that intentionally invoke built-in OS executables or platform APIs: `run` (shell exe), `port` (Get-NetTCPConnection/Get-NetUDPConnection/Get-Process/Stop-Process), `diff` (git), `status` (git + .NET DriveInfo), `doctor` (shell/tool probes), `http` (.NET HttpWebRequest), plus kernel32 P/Invoke (`SetHandleInformation`) and .NET `DriveInfo`. Nothing is downloaded or installed at runtime.

## Testing

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tests\test_stdio.ps1
```

227 end-to-end assertions over stdio JSON-RPC (all 17 tools + error paths + encoding round-trips + read-only gate + opt-in pack + README/tools-list drift guards). The suite drives the real server process through stdin/stdout file redirection, so it is deterministic and needs no interactive pipes. It is the single test suite; the retired PS 5.1 gate lives in `archive/ps51/test_ps51.ps1` for reference only (not part of the current baseline).

## Credits

- [rtk (Rust Token Killer)](https://github.com/rtk-ai/rtk) — the per-command output filtering philosophy and the three promises
- [dsh-ops / dsh-std](https://github.com/T-Auto/dsh-std) and the [awesome-dsh-plugin](https://github.com/awesome-dsh-plugin/awesome-dsh-plugin) community — tool-seam ideas and the encoding pitfalls that shaped this
- Built for [ZCode](https://zcode.ai)

## License

MIT + NO CLAUDE License (MITNC-1.0) — see [LICENSE](LICENSE).
