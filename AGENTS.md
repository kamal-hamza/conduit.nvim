# AGENTS.md

Guidance for AI coding agents (and humans) working on conduit.nvim. Read
[CODING_GUIDELINES.md](CODING_GUIDELINES.md) before writing Lua here.

## What this is

conduit.nvim is a minimal way to use AI agents in Neovim. It makes Neovim an
[Agent Client Protocol](https://agentclientprotocol.com) (ACP) **client**: it
spawns an ACP agent (Claude Code via `@agentclientprotocol/claude-agent-acp`,
Codex, Gemini CLI, ...) as a subprocess and talks newline-delimited JSON-RPC 2.0
to it over stdio.

The product is deliberately small and stays a text editor, not an agent IDE.
**The agent is used inline**, on a selection (edits are applied to the file),
or through the `:Conduit` project prompt (the agent changes files with its own
tools, the current file attached). Explanations stream into a
read-only sidebar that never takes focus. There is no chat panel, no threads,
no tool-call transcript. Everything is kept in a per-project history (answers,
edits, agent file changes, commands), and a sandbox decides which files the
agent may touch and which commands it may run. Keep new features inside that
shape; don't grow a chat back.

Pure Lua, no build step, no runtime dependencies. Requires Neovim >= 0.11.
Completion engines (blink.cmp, nvim-cmp, mini.completion, coc.nvim) are optional
integrations. Markdown renderers aren't integrations: the sidebar is a markdown
buffer, and whatever the user has attaches to it (`ui/markdown.lua`).

## Commands

```sh
make test     # headless suite: nvim --headless -u NONE -l tests/run.lua
make lint     # stylua --check lua plugin tests
make format   # stylua lua plugin tests
```

Run `make format` and `make test` before finishing any change. CI (GitHub
Actions) runs lint plus tests on Neovim stable and nightly.

Type checking uses **emmylua_ls** with `.luarc.json`. There's no CLI step in
CI, but changes must not introduce EmmyLua diagnostics (see the guidelines).

## Pure modules

Logic that doesn't need the editor lives in its own directory, as plain
functions: data in, data out. They don't touch `vim.api`, `vim.fn`, `vim.uv`,
files or the config; whatever they'd need from the editor comes in as an
argument (a path resolver, a display function, a fuzzy matcher). That makes
them easy to read and to test with plain tables (`tests/unit/`). Each
directory's `init.lua` lists what it offers; the work is in the files next to it.

`text`, `diff`, `shell`, `acp`, `policy`, `input`, `prompt`, `record`, `edits`
and `model` are pure. The rest of the code gathers what they need (config, roots,
buffer lines) and applies their results, e.g. `sandbox.paths.ctx()` builds the
context every `policy` decision takes. When you add logic that doesn't need the
editor, put it in one of these, with a unit test, and keep the caller thin.

## Layout

```
plugin/conduit.lua      :Conduit command, filetype → markdown parser registration,
                        last-buffer tracking. Keep it cheap: no requires at load.
lua/conduit/
  init.lua              Public API only (setup, prompt, inline, ask, edit, answer, sidebar, history,
                        option, sandbox_info, cancel, stop): each
                        function is a one-line hand-off to the module that owns the work,
                        required on first use so setup() loads only config
  config.lua            Defaults and setup()
  agents.lua            Agent registry: one conduit.Agent per configured name, created on
                        first use (get, get_or_create, inline_name, stop_all)
  text/                 [pure] Lines, UTF-8 repair, terminal output, code blocks, ages
  diff/                 [pure] Unified diffs, undoing an agent's reported edits
  shell/                [pure] Split command lines, tool/terminal argv, quoting, bwrap/sandbox-exec
  acp/                  [pure] Protocol as data: options, usage, tool calls, permissions, MCP
                        payloads, session messages, display terminals, JSON-RPC framing,
                        the client-hosted MCP server (mcp_server: MCP-over-ACP, MCP 2026-07-28)
                        and ACP v2 read into the v1 shapes the rest uses (v2)
  edits/                [pure] conduit's file tools for the agent (definitions, names, inputs),
                        text replacements (edit's old_string/new_string), lock arithmetic
  policy/               [pure] Sandbox decisions (paths, commands, terminals, tool calls,
                        modes, session _meta) against a conduit.PolicyCtx
  input/                [pure] Prompt text: @ mention tokens and spans, / commands, ?/! prefix, ranking,
                        completion items (LSP form), picking the engine and the file source
  prompt/               [pure] What's sent for an inline request; edit-or-answer, replacements
  record/               [pure] History entries: merging, building, labels, markdown, scopes,
                        quickfix items
  model/                [pure] Headless models (picker, help, history list), spans, window
                        sizes, colour blending, mention chips (labels, colours, icon plugin)
  rpc.lua               JSON-RPC transport over vim.system stdio
  agent/                ACP client, one conduit.Agent class split by topic:
    class.lua           The class table and types the other files add methods to
    init.lua            Process start, initialize, auth, sessions, prompts, notifications
    options.lua         Session options: store, apply defaults, set (through the sandbox)
    requests.lua        Agent→client fs/*, mcp/message and request_permission, through the sandbox
    terminals.lua       terminal/* requests and display terminals from tool call _meta
  sandbox/              Applies `policy` with the current config and roots
    init.lua            Permission requests (tool calls), session _meta, bypass guard, describe
    paths.lua           enabled(), roots, ctx() for the policy, is_inside_roots, check_paths
    commands.lua        check_command / check_terminal with the current context
    isolation.lua       Which OS sandbox exists, writable dirs, wrapping, the command environment
  tools/                conduit's MCP server on the ACP connection: the agent's read/edit/write
    init.lua            mcp/message, the session's server entry and _meta, permission requests
                        for its tools (claim the lines, or review)
    files.lua           The tools at work: buffers for open files, disk for the rest; claims,
                        waiting out insert mode, history entries
  options.lua           Picking a session option with vim.ui.select (parsing is `acp.options`)
  fs.lua                fs/read_text_file, fs/write_text_file, current_text (buffers first)
  changes.lua           The agent's own file edits: snapshot before, record the diff in the
                        history after, reload the buffer
  terminal.lua          terminal/* commands (vim.system, own process group) and display
                        terminals from tool call _meta
  mcp.lua               mcp_servers config → ACP mcpServers for session/new
  mentions/
    init.lua            @ mentions → ACP content blocks (files, dirs, images, specials)
    specials.lua        @buffer, @selection, @diagnostics, @quickfix, @diff
    completion.lua      @ candidates: project files, open buffers, specials (ranked by `input`)
    files.lua           The project's file list: git/fd/rg/command/function (`input` picks),
                        per-root cache, prefetch, timeout, fallback walk
  commands.lua          / agent commands: per-buffer sources, items, input-hint ghost text
  completion/           @ and / completion in prompts, through the user's own engine
    init.lua            Items at the cursor (LSP CompletionItems from `input`), resolve, accept
    engines.lua         Which engine (auto-detected), <CR> accept, re-show, exclusive mode
    lsp.lua             In-process language server for blink, nvim-cmp, mini, vim.lsp.completion
    cmp.lua             nvim-cmp source, when cmp-nvim-lsp isn't installed
    coc.lua             coc.nvim source (called from autoload/coc/source/conduit.vim)
    native.lua          conduit's own popup (vim.fn.complete) when there's no engine
  inline/
    init.lua            Inline and project requests (the only entry points): start,
                        follow-ups, options
    job.lua             A request in flight: auto/edit/ask routing, edits applied in
                        place, answers to the sidebar
  history/
    init.lua            Per-project history (JSONL): store and record entries
    revert.lua          Undo an edit or change while the file still holds it
    view.lua            Labels, markdown for the sidebar, scopes, quickfix, jumping
    actions.lua         What can be done with an entry (show, jump, follow up, re-run,
                        revert, delete), shared by every picker
    pick.lua            `history.picker`: conduit's float, vim.ui.select or the user's
                        function (items + actions)
  health.lua            :checkhealth conduit
  log.lua               File log + vim.notify
  ui/sidebar.lua        The answer sidebar: read-only split, never takes focus
  ui/component.lua      Component core: define/render (ui.components overrides), mount
  ui/components.lua     Built-in components (HelpFloat, Picker, PromptTitle, HistoryLine)
  ui/surface.lua        Surfaces: spans → statusline strings, extmarks, float titles, buffers
  ui/status.lua         Status model (model, effort, mode, context) + change events
  ui/picker_float.lua   Keyboard picker view (j/k, 1-9, /) over `model.picker`
  ui/help_float.lua     g? key list view
  ui/history_float.lua  :Conduit history list view
  ui/prompt.lua         Prompt float: title, modes (<C-t>, ?/!), @ and / completion; next to
                        the lines, or centred in the window as a modal (`:Conduit`)
  ui/chips.lua          @ mentions in prompts drawn as chips: conceal extmarks with inline
                        virtual text over the full text, cursor guard, <BS> deletes whole
  ui/icons.lua          Mention icons from nvim-web-devicons, mini.icons or `ui.file_icons`
  ui/backdrop.lua       Darkened layer over the editor, under the modal prompt
  ui/hl.lua             Highlight groups (re-applied on ColorScheme), borders, key hints
  ui/spinner.lua        Animated progress indicator (uv timer)
  ui/permission.lua     Permission requests via vim.ui.select (with the sandbox's reason)
  ui/lock.lua           Read-only line ranges: InsertCharPre stops typing, on_lines changes that
                        touch a lock are undone exactly from a shadow of the buffer
  ui/markdown.lua       The sidebar as a markdown buffer: filetype set in its window, TextChanged
                        after writes, attaching plugins that skip nofile buffers (GATES)
tests/
  run.lua               Minimal test runner (test(), wait_for())
  unit/<module>_spec.lua  Unit tests for the pure modules (no setup, no agent)
  conduit_spec.lua      The suite
  mock_agent.lua        Scripted ACP agent the suite talks to
doc/conduit.txt         Vimdoc; keep in sync with README.md
```

## How the pieces fit

- `Agent` owns one subprocess and any number of sessions. Each session has a
  **handler** (`conduit.SessionHandler`: `on_update`, `request_permission`,
  `on_agent_exit`, and optionally `on_decision`, `on_terminal`). In the plugin
  that's always an inline `Job`; tests use a small harness. Session option
  state lives on the agent (`agent.options[sid]`), not on handlers.
- Every inline request opens its own session and closes it when the request is
  over (an edit lands, or the sidebar moves on from an answer).
- `Job:_detect_reply_kind()` (`inline/job.lua`, via `prompt.classify`) decides from the first few streamed characters whether the
  reply is an edit (`<replace>` + fenced block + `</replace>`) or an answer.
  Edits are applied when the turn ends; answers stream into `ui/sidebar.lua`.
  The sidebar shows one source at a time: a live job or a history entry.
- Agents that take MCP servers on the ACP connection (`mcpCapabilities.acp`;
  Claude's adapter) get conduit's own `read`/`edit`/`write` tools
  (`tools/`), and their built-in file tools are turned off through
  `_meta.claudeCode.options.disallowedTools`. Edits go into the buffer of an
  open file (unsaved) or straight to disk for files nobody has open. The
  permission request for an edit claims its lines (locked, `ui/lock.lua`); the
  `tools/call` that follows applies it, after the user leaves insert mode.
  Inline requests then use the tool too (`<edited>` replies instead of
  `<replace>`), and shell commands that write files are refused
  (`edits.write_commands`). Everything else falls back to `changes.lua`.
- conduit asks for ACP v2 and initializes again with v1 when the agent answers
  v1. On v2, `acp.v2` turns every message into the v1 shape on the way in (and
  renames requests on the way out), so only `agent/` knows the version.
- Everything agent→client goes through the sandbox first (`agent/requests.lua`, `agent/terminals.lua`): `fs/*` paths
  (`_guard_paths`), `terminal/create` (policy, then OS isolation) and
  `session/request_permission` (`_handle_permission_request`: the policy picks an
  allow_once/reject_once option itself, or passes the request to the handler
  with a reason). Decisions reach the handler through `on_decision`, so the
  history can record them.
- `changes.lua` snapshots files before agent tool calls touch them. When a call
  finishes it records the difference as a `change` entry in the history (one
  per file per turn; later edits in the turn patch it) and reloads the buffer.
  Inline replies are applied directly and recorded as `edit` entries.
- History is append-only JSONL with patches (`{ id, outcome }`), merged on
  load. Never rewrite an entry in place except in `_compact`.
- Prompts are lists of ACP content blocks. `mentions.prompt_blocks()` turns typed
  text into a text block plus one block per `@` mention.
- UI is components + headless models. Components are pure `render(props)` →
  spans; surfaces draw them. Interactive state (pickers, help, history list)
  lives in the `model` module; keys call model
  actions, views subscribe. Test the models directly; test views through their
  spans or buffer lines.

## Testing

- Pure modules get unit tests in `tests/unit/<module>_spec.lua`: plain calls,
  fake `resolve`/`display`/`fuzzy` functions, no setup. They run first.
- Tests run against `tests/mock_agent.lua`, never a real agent. When you add
  protocol behaviour, teach the mock to exercise it and assert on the result.
- `session()` / `send(s, text)` in the spec are a minimal session handler for
  driving the agent directly (terminals, changes, permissions); inline tests use
  `conduit.inline` and `wait_turn`. `reset_sidebar()` ends the sidebar's job.
- The suite's config adds the temp dir to `sandbox.roots`, sets
  `commands.default = "allow"` and `isolation.unavailable = "run"`, so CI
  without bwrap still runs terminals. Sandbox tests change these and restore
  them. The live isolation check only runs where an OS sandbox exists.
- The mock runs under `nvim -l`, so it can use `vim.json`. It reads stdin
  synchronously; `request()` blocks until the matching response arrives.
- The mock takes flags: `--acp-mcp` (`mcpCapabilities.acp`: conduit's tools;
  prompts `mcp-list`, `mcp-call <json>`, and inline edits through the tool),
  `--v2` (answers a v2 `initialize` with v2; `--v2-idle-first` ends turns
  before answering the prompt), `--legacy` (modes/models instead of configOptions),
  `--threads=close,...` (session capabilities), `--mcp=http,sse` (MCP
  transports) and `--no-image` (no `promptCapabilities.image`; image blocks are
  echoed as `image <name> <mime> <bytes>`).
  Echoed turns end with a `usage_update` (42% of 10k, 0.50 USD); inline requests
  starting "short" get a one-line answer.
  Prompts `term <json>` (terminal/create plus steps), `display` (the `_meta`
  display-terminal extension) and `caps` exercise terminals. `disk-edit`,
  `disk-create`, `disk-delete` and `disk-edit-fast <path>` change files directly,
  the way Claude does, reporting them through tool calls only. `session/new`
  echoes the `mcpServers` it received in `result._meta.mcpServers`. Tests
  register extra mock agents with flags through `extra_agent`.
- Use `wait_for(fn, what)` for anything async; it fails after 5 s.
- Tests share one Neovim instance. Clean up buffers (`bwipeout!`), restore
  stubs such as `vim.ui.select`, and reset config you change.
- Real-agent checks are manual and need network access and a login, so keep
  them out of the suite. When running a Claude agent from inside a Claude Code
  session, unset `CLAUDECODE` first or the agent refuses to start.

## Gotchas learned the hard way

- **Filetypes.** The sidebar is `markdown` (`ui.sidebar.filetype`), so the
  user's renderer, ftplugin and previewers apply with their own config;
  conduit never renders markdown or calls a renderer's API. Language servers
  stay away because it's `nofile` (`vim.lsp.enable` skips those), and
  diagnostics are off in it. Recognise the sidebar by `b:conduit_sidebar`,
  never by filetype. The prompt stays `conduit_input`: completion and chips
  depend on it. The `vim.treesitter.language.register` call for `conduit` and
  `conduit_input` lives in `plugin/conduit.lua`; if it only ran when some
  module loads, highlighting would silently break for code paths that never
  load that module.
- **Markdown plugins in the sidebar.** Set its filetype inside the sidebar
  window (`nvim_win_call`), or ftplugins' `setlocal` lands on the code window;
  set it again whenever the window reopens, and map conduit's keys after.
  Programmatic writes to a buffer that isn't current fire no TextChanged, so
  `markdown.changed()` fires it (debounced) inside `nvim_buf_call`. Plugins
  that skip `nofile` buffers by default (markview) get one call in `GATES`,
  only when their own filetype list includes the sidebar's.
- **Completion engines.** Don't write a source per engine: the items come
  from `input` as LSP CompletionItems and `completion/lsp.lua` serves them, so
  anything that reads Neovim's LSP client shows them with the user's own
  look. Only engines with their own client (coc) or none get an adapter.
  Ranges are byte columns (`positionEncoding = "utf-8"`), and the textEdit
  replaces everything after `@`/`/`, so engines' keyword rules don't matter.
  Prompt buffers are named `conduit://prompt/N`: unnamed buffers all share the
  URI `file://`. `<CR>` asks the engine whether its menu is open
  (`engines.accept`) before sending.
- **Engine quirks, checked against the real plugins.** cmp-nvim-lsp only
  looks for servers on InsertEnter, so the server answers `initialize`
  synchronously and is attached before the prompt enters insert mode. cmp
  keeps a source's old items when it answers with none, so `engines.nothing`
  closes its menu. mini.completion and the built-in client use `noselect`:
  accepting feeds `<C-n><C-y>` when nothing is selected. coc ignores `nofile`
  buffers unless `b:coc_force_attach` is set, filters with
  `b:coc_disabled_sources`, and opens its menu at the default float zindex, so
  the prompt sits just under it (48). coc places its menu one row too high in a
  window with a winbar (its bug), so it covers the prompt's line.
- **Typing in tmux.** `tmux send-keys 'abc'` arrives as one burst of typeahead,
  so `TextChangedI` fires once and blink sees only the last character: a
  trigger character like `@` is missed. Send keys one at a time when checking
  completion by hand.
- **Lists go to the user's tools.** The history list goes through
  `history.picker` (`history/pick.lua`), never straight to
  `ui/history_float.lua`; keys that open it (`gh`) call `pick.open`. Quickfix
  lists fire `QuickFixCmdPost` (pattern `conduit`) and open with a plain
  `:copen` unless the user's autocmds already showed them; never add split
  modifiers or set `quickfixtextfunc` (quicker and bqf draw through it).
- **Fast-event callbacks.** `vim.system` stdout/exit callbacks run in a luv
  fast context. Everything they do goes through `vim.schedule`.
- **ACP packages.** `@zed-industries/*` adapters are deprecated in favour of
  `@agentclientprotocol/*`. The old ones expose stale models and no
  `configOptions`.
- **Keep `init.lua` thin.** Logic goes in the module that owns it; `init.lua`
  only forwards. Internal modules don't call `init.lua`'s functions: use
  `conduit.agents` for agents and the owning module for everything else, or
  `init.lua` and its callees end up requiring each other.
- **Large refactors.** When removing or moving functions in `init.lua`, check
  that every `:Conduit` subcommand still resolves; there's a test for it, so
  keep it up to date when adding subcommands.

- **Slash commands arrive after `session/new` responds** (Claude's adapter
  sends `available_commands_update` a moment later), and the inline prompt
  opens before any session exists. Read commands lazily through the buffer's
  source function, and fall back to `agent.last_commands`.
- **Claude doesn't use ACP terminals.** Claude Code runs Bash itself, so the
  adapter ignores `clientCapabilities.terminal`. It reports output through the
  `_meta` display-terminal extension instead (`terminal_info`,
  `terminal_output[_delta]`, `terminal_exit`, opted into with
  `clientCapabilities._meta.terminal_output[_delta]`). Codex does the same.
  Both paths feed `conduit.Terminal`. Claude's own Bash is visible to us only
  as a permission request, and Claude's settings may allow commands without
  one. `sandbox.session_meta()` fixes that through the adapter's
  `_meta.claudeCode.options`: a Bash `ask` rule (ask beats the user's allow
  rules), Claude Code's own `sandbox.enabled`, and no bypass mode. Verified
  against claude-agent-acp 0.112: `ls` is allowed, `sudo ls` refused, anything
  else asked, all by the policy.
- **conduit's tools, as Claude's adapter sees them.** They're named
  `mcp__conduit__<tool>` in tool calls (`name`, `_meta.claudeCode.toolName`),
  which is how `edits.tools.tool_of_call` spots them in permission requests
  and `changes.lua` skips them. The adapter bridges `type = "acp"` servers to a
  local MCP 2026-07-28 HTTP endpoint and forwards each request as
  `mcp/message`, with the session and tool call id: `server/discover`,
  `tools/list`, `tools/call`, each with its version in `params._meta`
  (`initialize` never reaches the client). Claude Code's sandbox
  `filesystem.denyWrite` wins over `allowWrite`, so denying the project would
  stop builds writing there: shell writes are refused by pattern instead.
- **ACP v2 turns end with a notification.** `session/prompt` answers at once
  with a message id; the turn ends with `state_update` → `idle` (its
  `stopReason`). The idle can arrive before the prompt's answer, and an idle
  from before the prompt was taken up isn't this turn's (`Agent:_on_state_update`).
  Tool calls only arrive as `tool_call_update`: the first per id is read as a
  `tool_call`.
- **Locks undo, they don't block.** Neovim has no read-only ranges. Typing is
  stopped in `InsertCharPre`; everything else is undone after the fact from a
  shadow copy of the buffer kept up to date in `on_lines` (buffers can't be
  changed inside it). conduit's own writes go through `lock.as_conduit`.
- **Agents write files themselves.** Claude's adapter never calls
  `fs/write_text_file`; Claude Code edits the disk, and its Edit diffs are
  snippets, not whole files. So `changes.lua` snapshots a file when a running
  `edit`/`delete`/`move` tool call (or a permission request, or an fs write)
  first names it, and diffs against that when the call completes. In
  `acceptEdits` mode the write can beat our snapshot; the completed call's diff
  is then undone on the current text to rebuild the baseline.
- **Tool titles can contain newlines** (multi-line shell commands). Anything
  written with `nvim_buf_set_lines` or virtual text must be split or trimmed first.
- **Mention chips are display only.** The prompt buffer keeps the full
  `@path`; chips are extmarks (`conceal = ""` + inline `virt_text`), so
  sending, undo and completion never see them. 'conceallevel' 1 leaves a blank
  cell per chip, so prompts use 2. A chip's span is exactly what
  `parse_mentions` sends (`input.mention_spans` shares its rules). Extmarks
  don't follow edits inside them, so `refresh` rebuilds every chip.
- **Answers must never take focus on their own.** The sidebar opens with
  `nvim_open_win(buf, false, { split = ... })`; only `:Conduit answer` (and the
  history list's `<CR>`) focuses it. Focus changes inside `nvim_buf_call` are
  undone when it returns, so tests that check focus run mappings in the current
  window (`press_here`), not `press`.
- **macOS paths go through symlinks** (`/tmp` → `/private/tmp`, `/var` →
  `/private/var`). Sandbox roots and paths are compared after `fs.canonical_path`,
  and the sandbox-exec profile needs real paths (`fs_realpath`), or writes to
  temp dirs are denied.
- **Wrapped commands hide missing executables**: `sandbox-exec missing-cmd`
  spawns fine and fails later, so `terminal/create` checks `executable()` before
  wrapping.
- **History writes to stdpath("state")**; the suite points `history.dir` at a
  temp dir.

## Making changes

- Keep README.md and doc/conduit.txt in sync with user-facing changes
  (commands, keymaps, config, behaviour).
- Add a test for every bug fix and feature. Tests should fail without the change.
- Don't add runtime dependencies. Optional integrations must be detected
  (`package.loaded[...]`), never required unconditionally.
- Commit messages: imperative subject under ~70 chars, body explaining why.
