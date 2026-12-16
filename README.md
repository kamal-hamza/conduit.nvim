# conduit.nvim

A minimal way to use AI coding agents in Neovim, over the
[Agent Client Protocol](https://agentclientprotocol.com) (ACP).

conduit keeps Neovim a text editor. There is no chat panel and no agent
dashboard: you select some lines and say what you want, or run `:Conduit` to
ask about the whole project.

- **Changes land in your buffers.** The agent edits through Neovim, not
  behind it: its changes go into the buffers you have open, undoable and
  unsaved, while you keep working. The lines it's about to change are locked
  until it does.
- **Explanations open in a sidebar.** If you asked a question, the answer
  streams into a read-only split that never steals focus.
- **Everything is kept.** Every answer (the whole conversation and the tools it
  ran), every edit and every change the agent made to a file itself goes into a
  per-project history you can browse, reopen, follow up on and revert.
- **The agent is sandboxed.** It can only touch files in your project, a policy
  decides which commands it may run (or asks you), and commands Neovim runs for
  it are isolated by the OS.

Neovim acts as the ACP **client**: conduit launches an agent (Claude Code,
Gemini CLI, Codex, or any other ACP agent) as a subprocess and talks JSON-RPC to
it over stdio (ACP v2, or v1 for agents that only speak that). Agents that can
(Claude Code) read and write files **through your buffers** with conduit's own
tools, so they see unsaved changes and never change a file you're editing on
disk (see [Agent edits](#agent-edits)).

## Requirements

- Neovim >= 0.11
- An ACP agent on your `PATH`, for example:
  - Claude Code: `npx @agentclientprotocol/claude-agent-acp` (needs Node)
  - Gemini CLI: `gemini --experimental-acp`
  - Codex: `npx @agentclientprotocol/codex-acp`
- For terminal isolation: macOS (`sandbox-exec` is built in) or Linux with
  [bubblewrap](https://github.com/containers/bubblewrap) (`bwrap`)

## Installation

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "kamal-hamza/conduit.nvim",
  cmd = "Conduit",
  opts = {},
  keys = {
    { "<leader>ap", "<Plug>(conduit-prompt)", desc = "Prompt about the project" },
    { "<leader>ai", "<Plug>(conduit-inline)", mode = { "n", "x" }, desc = "Ask or edit inline" },
    { "<leader>ae", "<Plug>(conduit-edit)", mode = { "n", "x" }, desc = "Edit inline" },
    { "<leader>a?", "<Plug>(conduit-ask)", mode = { "n", "x" }, desc = "Ask about the lines" },
    { "<leader>aa", "<Plug>(conduit-answer)", desc = "Focus the answer sidebar" },
    { "<leader>as", "<Plug>(conduit-sidebar)", desc = "Toggle the answer sidebar" },
    { "<leader>ah", "<Plug>(conduit-history)", desc = "Agent history" },
  },
}
```

`<Plug>` mappings: `(conduit-prompt)`, `(conduit-inline)`, `-ask`, `-edit`
(normal or visual mode), `-answer`, `-sidebar`, `-history`, `-cancel`, `-model`, `-options`.

## Usage

Select some lines and press your inline key (or run `:'<,'>Conduit`). A small
prompt opens under the selection with `@` completion. A muted header row inside
it shows the model and effort the request will use, then the mode.

- **Auto** (default): the agent decides. Ask for a change and the agent edits
  the lines in place (and anything else the change needs); ask a question and
  the answer opens in the sidebar.
- **Edit** / **Ask** force one or the other. Cycle with `<C-t>`, or start the
  prompt with `!` (edit) or `?` (ask).

In the prompt, `<CR>` sends, `<S-CR>` adds a line, and `<C-c>` (insert) or
`q` / `<Esc>` (normal) closes it. Set the model and effort with
`:Conduit option`. While the agent works, a spinner and
its name sit above the lines.

### The project prompt

Run `:Conduit` (no range) for a request that isn't about particular lines,
like a prompt in Claude Code. The same prompt opens centred in the window you
ran it from (with splits, that split), over a darkened editor (`ui.modal`),
with the same `@` and `/` completion, header and modes. The agent gets the
current file attached and works on the whole project: its edits go into your
buffers (see [Agent edits](#agent-edits)), every one is kept in the history,
and its reply goes to the sidebar without opening it: a message says when the
agent is done, and `:Conduit answer` shows the reply (it streams there live if
the sidebar is already open).
**Ask** mode (`?`) tells it not to change any files.

| Command | Description |
| --- | --- |
| `:Conduit` | Open the project prompt (a modal; the current file attached) |
| `:Conduit prompt [request]` | Make a project request |
| `:'<,'>Conduit` | Open the prompt for the lines |
| `:'<,'>Conduit inline [request]` | Edit the lines or answer a question about them |
| `:'<,'>Conduit ask [question]` | Answer a question about the lines, in the sidebar |
| `:'<,'>Conduit edit [instruction]` | Rewrite the lines in place |
| `:Conduit answer` | Focus the sidebar (opening it on the latest answer) |
| `:Conduit sidebar` | Open or close the sidebar |
| `:Conduit history [qf\|all]` | Browse the history (this buffer, or `all` of the project); `qf` sends it to the quickfix list |
| `:Conduit model [value]` / `effort` / `mode` | Pick or set the model, effort or mode for new requests |
| `:Conduit option [id] [value]` | Pick or set any session option for new requests |
| `:Conduit sandbox` | Show what the sandbox allows |
| `:Conduit cancel` | Cancel running requests |
| `:Conduit stop` | Kill all agent processes |
| `:Conduit log` | Open the log file |

### The answer sidebar

Answers stream into a read-only split on the right (`ui.sidebar`). It never
takes focus on its own, so you keep editing while the agent explains. The
sidebar's winbar shows what the agent is doing. A new answer replaces the
previous one, which stays in the history. In the sidebar:

| Key | Action |
| --- | --- |
| `f` | Ask a follow-up in the same session (on a history entry: a new request with the old conversation as context) |
| `a` | Replace the request's lines with the answer's last code block |
| `gf` | Go to the request's lines |
| `[[` / `]]` | Older / newer answer from the history |
| `gh` | Browse the history |
| `<C-c>` | Cancel the reply |
| `q` | Close the sidebar |
| `g?` | List the keys |

The sidebar is a markdown buffer (filetype `markdown`), so the markdown setup
you already have applies to answers with your own settings: a renderer such as
markview.nvim or render-markdown.nvim, your `ftplugin/markdown` options
(`conceallevel`, `wrap`, `spell`, ...) and previewers like
`:MarkdownPreview`. conduit tells them when streamed text arrives. Without a
renderer, answers stay plain markdown with treesitter highlighting. Language
servers don't attach to the sidebar (it isn't a file), and diagnostics are off
in it. Set `ui.sidebar.filetype = "conduit"` to keep markdown plugins away from
answers altogether.

### History

Everything the agent does is kept per project in
`stdpath("state")/conduit/history`:

- **Answers**: the request, the whole conversation (follow-ups included), and
  the tools the agent ran with how each permission request was answered.
- **Edits**: the lines before and after, and whether they were reverted.
- **Changes**: files the agent changed with its own tools, as a diff (one entry
  per file and request).
- **Commands**: commands run through Neovim, whether the sandbox allowed,
  asked or refused them, whether they were isolated, and how they exited.

`:Conduit history` lists the current buffer's entries (`<Tab>` switches to the
whole project):

| Key | Action |
| --- | --- |
| `j` / `k` | Move |
| `/` | Filter by prompt, file, answer, diff or kind (`answer`, `edit`, `change`) |
| `<CR>` | Show the entry in the sidebar |
| `gf` | Go to its lines (or file) |
| `f` | Follow up on an answer |
| `r` | Re-run the request on the lines |
| `u` | Revert an edit or change, if the file hasn't changed since |
| `dd` | Delete the entry |

`:Conduit history qf` sends the entries to the quickfix list instead.
`history.max_entries` caps it per project (default 1000).

#### Your own picker

`history.picker` decides how the list is shown:

- `"float"` (default): conduit's list above.
- `"select"`: `vim.ui.select`, so telescope (telescope-ui-select), fzf-lua
  (`register_ui_select`), snacks (`ui_select`), dressing or whatever you route it
  to. Picking an entry shows it in the sidebar, where `f` follows up and `gf`
  jumps.
- `function(items, ctx)`: your own picker, with a preview and any keys. Each
  item has `entry`, `text` (one-line label), `preview` (the entry as markdown),
  `filename`, `lnum` and `end_lnum`. `ctx` has `scope`, `file` and `actions`:
  `show`, `jump`, `follow_up`, `rerun`, `revert` and `delete`, each taking
  `item.entry`. If it errors, conduit's list opens instead.

These recipes preview the entry, show it on `<CR>`, revert on `<C-r>` and delete
on `<C-x>`:

<details><summary>snacks.nvim</summary>

```lua
history = {
  picker = function(items, ctx)
    Snacks.picker.pick({
      title = "conduit history",
      items = vim.tbl_map(function(item)
        return {
          text = item.text,
          file = item.filename,
          pos = { item.lnum, 0 },
          preview = { text = item.preview, ft = "markdown" },
          entry = item.entry,
        }
      end, items),
      format = "text",
      preview = "preview",
      confirm = function(picker, item)
        picker:close()
        if item then
          ctx.actions.show(item.entry)
        end
      end,
      actions = {
        conduit_revert = function(_, item)
          ctx.actions.revert(item.entry)
        end,
        conduit_delete = function(picker, item)
          ctx.actions.delete(item.entry)
          picker:close()
        end,
      },
      win = {
        input = {
          keys = {
            ["<C-r>"] = { "conduit_revert", mode = { "n", "i" } },
            ["<C-x>"] = { "conduit_delete", mode = { "n", "i" } },
          },
        },
      },
    })
  end,
},
```
</details>

<details><summary>telescope.nvim</summary>

```lua
history = {
  picker = function(items, ctx)
    local actions = require("telescope.actions")
    local state = require("telescope.actions.state")
    require("telescope.pickers")
      .new({}, {
        prompt_title = "conduit history",
        finder = require("telescope.finders").new_table({
          results = items,
          entry_maker = function(item)
            return { value = item, display = item.text, ordinal = item.text }
          end,
        }),
        sorter = require("telescope.config").values.generic_sorter({}),
        previewer = require("telescope.previewers").new_buffer_previewer({
          define_preview = function(self, e)
            vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, vim.split(e.value.preview, "\n"))
            vim.bo[self.state.bufnr].filetype = "markdown"
          end,
        }),
        attach_mappings = function(buf, map)
          actions.select_default:replace(function()
            local e = state.get_selected_entry()
            actions.close(buf)
            if e then
              ctx.actions.show(e.value.entry)
            end
          end)
          map({ "i", "n" }, "<C-r>", function()
            ctx.actions.revert(state.get_selected_entry().value.entry)
          end)
          map({ "i", "n" }, "<C-x>", function()
            local e = state.get_selected_entry()
            actions.close(buf)
            ctx.actions.delete(e.value.entry)
          end)
          return true
        end,
      })
      :find()
  end,
},
```
</details>

<details><summary>fzf-lua</summary>

```lua
history = {
  picker = function(items, ctx)
    local lines, by_text = {}, {}
    for _, item in ipairs(items) do
      lines[#lines + 1] = item.text
      by_text[item.text] = item
    end
    local function entry(selected)
      local item = selected[1] and by_text[selected[1]]
      return item and item.entry
    end
    require("fzf-lua").fzf_exec(lines, {
      prompt = "conduit history> ",
      preview = function(selected)
        return by_text[selected[1]].preview
      end,
      actions = {
        ["default"] = function(selected)
          local e = entry(selected)
          if e then
            ctx.actions.show(e)
          end
        end,
        ["ctrl-r"] = function(selected)
          ctx.actions.revert(entry(selected))
        end,
        ["ctrl-x"] = function(selected)
          ctx.actions.delete(entry(selected))
        end,
      },
    })
  end,
},
```
</details>

#### Quickfix

`:Conduit history qf` fills the quickfix list, fires `QuickFixCmdPost` (pattern
`conduit`, as `:make` and `:grep` do), and if none of your autocmds showed the
list, opens it per `history.quickfix`:

- `"copen"` (default): a plain `:copen`, so your own quickfix window applies
  (quicker.nvim, nvim-bqf, trouble's "replace the quickfix window" recipe).
- `function(title)`: open it yourself, e.g.
  `function() vim.cmd("Trouble qflist open") end` or
  `function() require("quicker").open({ focus = false }) end`.
- `false`: only set the list.

### Agent edits

Agents normally change files on disk themselves, behind Neovim's back: an open
buffer then has to be reloaded, and one with unsaved changes ends up out of step
with its file. conduit avoids that by giving agents its own file tools.

When the agent can take an MCP server over the ACP connection (Claude Code
can), conduit offers it `read`, `edit` and `write`, and turns off Claude's own
Read, Edit, Write and NotebookEdit for the session:

- `read` returns the file as you see it, unsaved changes included.
- `edit` and `write` go into the file's **buffer** if you have it open. The
  change is one undo step and stays unsaved; you save it. Files you don't have
  open are changed on disk directly, since nobody is editing them.
- When the agent asks to make an edit, the lines it will replace are
  **locked**: highlighted, with the new text shown under them. You can't type
  in them, and any other change to them (`dd`, `p`, `:s`, a formatter) is
  undone. Lines around them stay free. The lock goes when the edit lands.
- An edit doesn't land in the middle of your typing: if you're in insert mode in
  that buffer, it waits until you leave it (at most `edits.max_wait` ms).
- `edits.review = true` asks you before each edit, with the new text shown.
- Inline requests use the same tool, so one request can change several places.
- Shell commands that write files (`sed -i`, `tee`, `patch`, `git apply`, a
  redirection into the project, ...; `edits.write_commands`) are refused, with
  a message telling the agent to use the tools instead.

Every edit is an `edit` entry in the history, which you can revert while the
lines still hold it. Agents that can't take conduit's tools (Codex, older
adapters), or every agent with `edits.route = "disk"`, edit files themselves as
before: conduit records each change and reloads the buffer, unless it has unsaved
changes. `:checkhealth conduit` says which way each agent works.

### Sandbox

conduit decides what the agent may do in three layers (`sandbox`):

1. **Paths.** `fs/*` requests, edits and shell redirections must stay inside
   the roots: the working directory plus `sandbox.roots`. Outside them they're
   refused (`outside = "deny"`, the default) or asked about (`"ask"`).
   Inside them the agent edits, creates and deletes files without waiting for
   approval; every change is recorded in the history so you can revert it.
2. **Commands.** Before a command runs, its line is split at `&&`, `||`, `;`,
   `|` and newlines, wrappers like `env`, `nohup` and `timeout` are looked
   through, and each part is matched against `sandbox.commands`: refused if any
   part matches `deny`, run without asking if every part matches `allow`,
   otherwise `default` (`"allow"`: run without asking). Command substitution (`$(...)`, backticks,
   `<(...)`) always asks, and so do allowed commands that name a path outside
   the roots (`cat ~/.ssh/id_rsa`) or ACP terminals that set environment
   variables. When the agent has conduit's file tools, commands that write
   files are refused too (see [Agent edits](#agent-edits)). The policy
   answers both ACP terminal requests and the permission requests of agents
   that run commands themselves (Claude Code's Bash tool, Codex), so a denied
   command is refused without a prompt and an allowed one runs without one. When it asks, the prompt says why.
3. **Isolation.** Commands Neovim runs for the agent (ACP terminals) run in an
   OS sandbox: `sandbox-exec` on macOS, `bwrap` on Linux. They can write only
   to the roots, `isolation.writable` and temp dirs, and have no network unless
   `isolation.network = true`. `isolation.env = "minimal"` passes only `PATH`,
   `HOME`, locale and the like, keeping tokens in your environment away from
   them. Without an OS sandbox, `isolation.unavailable` decides: `"ask"`
   (default), `"run"` or `"deny"`.

**Claude Code** runs Bash itself rather than through Neovim, and its own
permission settings may let it run commands without asking. So conduit passes
settings to Claude's adapter with every session (`_meta.claudeCode.options`):
an `ask` rule for Bash, which beats any allow rule in your Claude settings, so
every command comes back to conduit as a permission request for the policy to
answer; Claude Code's own sandbox (`sandbox.enabled`), which OS-isolates the
commands it runs when `isolation.enabled` is on; and the sandbox roots as
additional directories. Other agents ignore this. Add your own with an agent's
`session_meta`, which is merged over it.

Agents' "bypass permissions" modes skip every check, so conduit refuses to
switch to one, and removes it from Claude's sessions, unless
`sandbox.bypass = true`.

The patterns are a guardrail, not a security boundary: a determined command can
get past a pattern. OS isolation is the boundary. `:Conduit sandbox` and
`:checkhealth conduit` show what's in effect.

### `@` mentions

Type `@` in the prompt to attach context. A completion menu fuzzy-matches
project paths, then directories and open buffers, ignoring case (so do `/`
commands). The file list comes from
`completion.files.source`: by default git (tracked and untracked files,
respecting `.gitignore`) in a repository, else `fd`, else `rg --files`, else a
directory walk (depth 6, skipping dot-directories and `node_modules`). Set it
to `"git"`, `"fd"`, `"rg"` or `"walk"`, to a command that prints paths
(`{ "fd", "--type", "f", "--no-ignore" }`), or to a function of the project
root that returns paths. Prompts start listing as they open; lists are cached
per directory (`cache`, ms), a source that fails or takes longer than `timeout`
ms falls back to the walk, and at most `max` files are kept.

| Mention | Sends |
| --- | --- |
| `@path/to/file.lua` | The file's contents (from its buffer if open, so unsaved changes are included) |
| `@src/` | A listing of the directory, two levels deep |
| `@shot.png` | The image itself, if the agent accepts images (PNG, JPEG, GIF, WebP) |
| `@buffer` | The buffer you were last in |
| `@selection` | Your last visual selection in that buffer |
| `@diagnostics` | Errors, warnings and hints from all open buffers |
| `@quickfix` | The quickfix list |
| `@diff` | Uncommitted changes (`git diff HEAD`) |

Absolute and `~/` paths work too. Mentions that don't match anything are left as
plain text. Agents that don't accept embedded context get links instead; files
over 256 KB and binary files are always links.

Once a mention is complete (accepting a file or special adds a space after it),
it shows as a chip: an icon and a short name, like ` rpc.lua`, `mentions/init.lua`
when two names clash, or `diagnostics · 3` with a summary for specials. The text
is still the full `@path` underneath, so that's what is sent, undone and
yanked. The cursor skips over a chip, and `<BS>` right after one deletes it
whole. A special that would send nothing (no selection) is drawn muted. Set
`ui.chips = false` to keep mentions as text.

File icons come from [nvim-web-devicons](https://github.com/nvim-tree/nvim-web-devicons)
or [mini.icons](https://github.com/echasnovski/mini.nvim) when one is loaded,
including plugins that replace devicons' icons, and colours from your
colorscheme: each chip is its accent colour (`ConduitMentionChip`, `Special` by
default; `ConduitMentionChipDir`, `ConduitMentionChipSpecial`,
`ConduitMentionChipEmpty`) on a tint of it. Give one of those groups a
background to use that instead. `ui.file_icons` picks the icons:

```lua
ui = {
  file_icons = "auto",  -- "devicons", "mini" (loads it, e.g. if lazy-loaded), false,
                        -- or function(name, kind) return icon, hl end
},
```

The function gets a path or a special's name and its kind (`file`, `dir`,
`image` or `special`), and covers any other icon plugin.

### Completion

`@` and `/` completion goes through the completion engine you already use,
so it looks and behaves like the rest of your completion (icons, layout,
documentation window, keys). There's nothing to configure:

| Engine | How conduit's items reach it |
| --- | --- |
| [blink.cmp](https://github.com/saghen/blink.cmp), [nvim-cmp](https://github.com/hrsh7th/nvim-cmp) (with cmp-nvim-lsp), [mini.completion](https://github.com/echasnovski/mini.nvim), `vim.lsp.completion` | A tiny language server inside Neovim, attached to the prompt only |
| nvim-cmp without cmp-nvim-lsp | A `conduit` cmp source |
| [coc.nvim](https://github.com/neoclide/coc.nvim) | A `conduit` coc source |
| none | conduit's own popup |

In the prompt you get only conduit's items (`completion.exclusive`): your
engine's buffer words, paths and snippets, and other language servers that
attach to every buffer, stay out of it. Settings you made yourself for the
`conduit_input` filetype (blink's `sources.per_filetype`, `cmp.setup.filetype`)
are kept. `<CR>` accepts the selected item while the menu is open, and sends
the prompt otherwise. `:checkhealth conduit` shows which engine is used.

The language server is called `conduit`, so your `LspAttach` autocommands and
statusline see it while the prompt is focused. To use the built-in
`vim.lsp.completion` with no plugin, set `completion.engine = "lsp"`.

### Slash commands

Agents advertise their own commands (Claude Code has `/review`, `/compact`,
...). Type `/` at the start of the prompt to complete them; commands that take
arguments show their input hint as ghost text. A command is sent as is, with
the selected lines attached, and the reply opens in the sidebar.

## Configuration

These are the defaults:

```lua
require("conduit").setup({
  default_agent = "claude",
  agents = {
    claude = { cmd = "npx", args = { "-y", "@agentclientprotocol/claude-agent-acp" } },
    gemini = { cmd = "gemini", args = { "--experimental-acp" } },
    codex = { cmd = "npx", args = { "-y", "@agentclientprotocol/codex-acp" } },
    -- Any agent: { cmd = "...", args = { ... }, env = { ... },
    --   options = { model = "...", effort = "high", mode = "default" },
    --   models = { inline = "...", project = "..." },  -- per kind of request
    --   protocol = 1,             -- only ACP v1 (default: v2, falling back to v1)
    --   session_meta = { ... } }  -- extra `_meta` for session/new
  },
  ui = {
    icons = true,          -- true (Unicode), false (ASCII) or "nerd"
    file_icons = "auto",   -- icons for @ mentions: "auto" | "devicons" | "mini" | false | function
    chips = true,          -- show @ mentions in prompts as chips
    spinner = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
    inline = { width = { min = 40, max = 84 } },  -- the prompt
    -- :Conduit's prompt; backdrop: 0 (black) to 100 (no dimming), or false
    modal = { width = { min = 40, max = 80 }, height = { min = 6, max = 20 }, backdrop = 60 },
    -- width: fraction of the editor, or columns; filetype "conduit" keeps markdown plugins away
    sidebar = { width = 0.35, position = "right", filetype = "markdown" },
    border = nil,          -- nil follows 'winborder'
    components = {},       -- see :h conduit-components
  },
  inline = {
    agent = nil,           -- defaults to default_agent
    preload = true,        -- start the agent at setup(), so the prompt shows model/effort
    options = {},          -- session options for every request, e.g. { effort = "low" }
    mcp_servers = false,   -- give requests the MCP servers (each request is a new session)
  },
  history = {
    enabled = true,
    max_entries = 1000,
    picker = "float",      -- "float" | "select" | function(items, ctx) (see "History")
    quickfix = "copen",    -- "copen" | false | function(title): how `history qf` opens the list
  },
  mcp_servers = {},
  completion = {
    engine = "auto",       -- "auto" | "lsp" | "coc" | "native" | false
    exclusive = true,      -- only conduit's items in the prompt
    accept = nil,          -- fun(): boolean, <CR> for an engine conduit doesn't know
    files = {              -- the @ file list (see "@ mentions")
      source = "auto",     -- "auto" | "git" | "fd" | "rg" | "walk" | { argv } | function(root)
      timeout = 2000,      -- ms, then the directory walk
      cache = 10000,       -- ms a list stays fresh; 0 lists on every @
      max = 5000,
    },
  },
  terminal = {
    enabled = true,                -- let agents run commands through Neovim (ACP terminals)
    output_limit = 1024 * 1024,    -- bytes of output kept per command
  },
  sandbox = {
    enabled = true,
    roots = {},            -- directories besides the working directory
    outside = "deny",      -- "deny" | "ask"
    commands = {
      default = "allow",   -- "ask" | "allow" | "deny"
      allow = { "^ls%f[%s%z]", "^cat%f[%s%z]", "^rg%f[%s%z]", "^git status%f[%s%z]", "^git diff%f[%s%z]", ... },
      deny = { "^sudo%f[%s%z]", "^rm%s.*%-%a*[rR]%a*f", "^git push%s.*%-%-force", "^git reset%s+%-%-hard", "^sh$", ... },
    },
    isolation = {
      enabled = true,
      network = false,
      writable = {},
      env = "inherit",     -- "inherit" | "minimal"
      unavailable = "ask", -- "ask" | "run" | "deny"
    },
    bypass = false,        -- allow the agent's bypass-permissions mode
  },
  edits = {                -- see "Agent edits"
    route = "auto",        -- "auto": conduit's tools when the agent takes them; "disk": the agent's own
    review = false,        -- ask before each edit
    max_wait = 3000,       -- ms an edit waits for you to leave insert mode in its buffer
    write_commands = { "^sed.*%s%-%a*i", "^tee%f[%s%z]", "^patch%f[%s%z]", "^git%s+apply%f[%s%z]", ... },
  },
  log_level = vim.log.levels.WARN,
})
```

`commands.allow`, `commands.deny` and `edits.write_commands` are Lua patterns;
setting one replaces the default list rather than merging with it. `:Conduit model`, `effort`, `mode`
and `option` change `inline.options` for the rest of the session.

Each agent can use a different model for requests on lines (`inline`) and for
the `:Conduit` project prompt (`project`). The model names are the agent's own
(`:Conduit model` lists them):

```lua
agents = {
  claude = {
    cmd = "npx", args = { "-y", "@agentclientprotocol/claude-agent-acp" },
    models = { inline = "haiku", project = "opus" },
  },
  codex = {
    cmd = "npx", args = { "-y", "@agentclientprotocol/codex-acp" },
    models = { inline = "<fast model>", project = "<strong model>" },
  },
},
```

`models` wins over the agent's `options.model`; a model picked with
`:Conduit model` (`inline.options`) wins over both, for every request.

### MCP servers

`mcp_servers` lists [MCP](https://modelcontextprotocol.io) servers that conduit
passes to the agent when it opens a session. The agent starts them; conduit
never runs or talks to them itself.

```lua
require("conduit").setup({
  mcp_servers = {
    github = {
      command = "github-mcp",  -- looked up in PATH and sent as an absolute path
      env = { GITHUB_TOKEN = function() return os.getenv("GH_TOKEN") end },
    },
    docs = { type = "http", url = "https://example.com/mcp", headers = { Authorization = "Bearer ..." } },
  },
  inline = { mcp_servers = true },
})
```

- `type` is `"stdio"` (the default), `"http"` or `"sse"`. Stdio servers take
  `command`, `args` and `env`; HTTP and SSE servers take `url` and `headers`.
- Values in `env`, `headers` and `args` can be functions, called when a session
  opens. `enabled = false` (or a function returning false) turns one off.
- Per-agent `mcp_servers` replace global ones of the same name; `false` leaves
  one out.
- Every request opens a new session, so servers are left out unless
  `inline.mcp_servers = true`.

Claude Code already loads servers from its own config (`~/.claude.json`,
`.mcp.json`); a server listed there and here starts twice.

### Components

The few drawn pieces (the prompt header, pickers, help, history lines) are
components: pure functions from props to highlighted spans. Replace one in
`ui.components`; each gets its props and the built-in:

```lua
ui = {
  components = {
    HistoryLine = function(props, builtin)
      return vim.list_extend({ { "» " } }, builtin(props))
    end,
  },
},
```

Components: `HelpFloat`, `Picker`, `PromptTitle`, `MentionChip` and
`HistoryLine`. See
`:h conduit-components` for their props.

## Development

```sh
make test     # headless test suite, drives a mock ACP agent (tests/mock_agent.lua)
make lint     # stylua --check
```

See [AGENTS.md](AGENTS.md) for how the pieces fit.
