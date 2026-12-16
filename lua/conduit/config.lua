local M = {}

M.version = "0.2.0"

---@class conduit.AgentSpec
---@field cmd string Executable to launch
---@field args? string[] Arguments passed to `cmd`
---@field env? table<string, string> Extra environment variables
---@field options? table<string, string> Session options applied to every new session, keyed by
---option id or category, e.g. `{ model = "opus", effort = "high", mode = "acceptEdits" }`
---@field models? { inline?: string, project?: string } Model for inline requests on lines and for
---project requests (`:Conduit`), over `options.model`
---@field mcp_servers? conduit.McpServers MCP servers for this agent, replacing global ones of the
---same name; `false` leaves a global server out
---@field protocol? 1|2 ACP version to ask for; by default v2, falling back to v1 when the agent
---only speaks that. 1 skips asking for v2.
---@field session_meta? table Extra `_meta` for `session/new`, merged over what the sandbox sends
---(e.g. `{ claudeCode = { options = { ... } } }` for Claude's adapter)

---@class conduit.TerminalConfig
---@field enabled boolean Offer to run the agent's commands (ACP `terminal` capability)
---@field output_limit integer Most bytes of output kept per command

---@class conduit.FilesConfig
---@field source conduit.FileSourceSetting
---@field timeout integer
---@field cache integer
---@field max integer

---@class conduit.CompletionConfig
---@field engine "auto"|"lsp"|"coc"|"native"|false
---@field exclusive boolean
---@field accept? fun(): boolean
---@field files conduit.FilesConfig

---A float border, as `nvim_open_win` takes it.
---@alias conduit.Border ""|"none"|"single"|"double"|"rounded"|"solid"|"shadow"|"bold"|string[]

---@class conduit.UiConfig
---@field icons boolean|"nerd"
---@field file_icons "auto"|"devicons"|"mini"|false|fun(name: string, kind: string): string?, string?
---@field chips boolean
---@field spinner string[]
---@field inline { width: { min: integer, max: integer } }
---@field modal { width: { min: integer, max: integer }, height: { min: integer, max: integer }, backdrop: integer|false }
---@field sidebar { width: number, position: "right"|"left", filetype: string }
---@field border? conduit.Border
---@field components table<string, fun(props: table, builtin: fun(props: table): table): table>

---@class conduit.InlineConfig
---@field agent? string
---@field preload boolean
---@field options table<string, string>
---@field mcp_servers boolean

---One entry for a `history.picker` function.
---@class conduit.HistoryItem
---@field entry conduit.HistoryEntry
---@field text string One-line label (kind, where, what, outcome, age)
---@field preview string The entry as markdown, as the sidebar shows it
---@field filename string Absolute path ("" for unnamed buffers)
---@field lnum integer
---@field end_lnum integer

---What a `history.picker` function gets besides the items.
---@class conduit.HistoryPickerCtx
---@field scope conduit.HistoryScope
---@field file string The buffer's file
---@field actions conduit.HistoryActions Each takes an entry (`item.entry`)

---@class conduit.HistoryConfig
---@field enabled boolean
---@field max_entries integer
---@field picker "float"|"select"|fun(items: conduit.HistoryItem[], ctx: conduit.HistoryPickerCtx) How `:Conduit history` lists entries
---@field quickfix "copen"|false|fun(title: string) How `:Conduit history qf` opens the list it sets

---@class conduit.EditsConfig
---@field route "auto"|"disk" "auto": agents that support it edit through conduit's tools, into
---buffers; "disk": they use their own tools, which change files on disk
---@field review boolean Ask before each edit is applied
---@field max_wait integer Milliseconds an edit waits for you to leave insert mode in its buffer
---@field write_commands string[] Lua patterns of commands that write files, refused for agents
---that have conduit's tools (as are redirections into the project)

---@class conduit.CommandPolicy
---@field default "ask"|"allow"|"deny" For commands no rule matches
---@field allow string[] Lua patterns; a command runs without asking when every part matches one
---@field deny string[] Lua patterns; a command is refused when any part matches one

---@class conduit.IsolationConfig
---@field enabled boolean Run ACP terminal commands in an OS sandbox (sandbox-exec, bwrap)
---@field network boolean Let sandboxed commands use the network
---@field writable string[] Directories sandboxed commands may write besides the roots and temp dirs
---@field env "inherit"|"minimal" Pass Neovim's environment, or only PATH, HOME, locale and the like
---@field unavailable "ask"|"run"|"deny" What to do when no OS sandbox is installed

---@class conduit.SandboxConfig
---@field enabled boolean
---@field roots string[] Directories the agent may touch besides the working directory
---@field outside "deny"|"ask" File access and edits outside the roots
---@field commands conduit.CommandPolicy
---@field isolation conduit.IsolationConfig
---@field bypass boolean Allow the agent's own "bypass permissions" mode (it skips every check)

---@class conduit.Config
---@field default_agent string
---@field agents table<string, conduit.AgentSpec>
---@field ui conduit.UiConfig
---@field inline conduit.InlineConfig
---@field history conduit.HistoryConfig
---@field mcp_servers conduit.McpServers
---@field completion conduit.CompletionConfig
---@field mentions? { completion?: string } Deprecated: `completion.engine`
---@field terminal conduit.TerminalConfig
---@field sandbox conduit.SandboxConfig
---@field edits conduit.EditsConfig
---@field log_level integer
M.defaults = {
    default_agent = "claude",
    agents = {
        claude = { cmd = "npx", args = { "-y", "@agentclientprotocol/claude-agent-acp" } },
        gemini = { cmd = "gemini", args = { "--experimental-acp" } },
        codex = { cmd = "npx", args = { "-y", "@agentclientprotocol/codex-acp" } },
    },
    ui = {
        -- Glyphs: true (Unicode: ◆ ◐ ⏵ ✓), false (ASCII only) or "nerd" (Nerd Font).
        icons = true,
        -- Icons for @ mentions: "auto" (nvim-web-devicons or mini.icons, if loaded),
        -- "devicons", "mini", false (only conduit's glyphs), or
        -- function(name, kind) return icon, hl end.
        file_icons = "auto",
        -- Show @ mentions in prompts as chips (an icon and a short name).
        chips = true,
        -- Progress animation frames; a single frame disables the animation.
        spinner = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
        inline = {
            -- Width of the inline prompt, in columns.
            width = { min = 40, max = 84 },
        },
        -- The `:Conduit` prompt about the whole project: centred in the current window,
        -- over a darkened editor.
        modal = {
            -- Like a textarea: taller than the inline prompt, and narrower than the window.
            width = { min = 40, max = 80 },
            -- Lines of text; it grows from `min` to `max` as you type.
            height = { min = 6, max = 20 },
            -- How much of the editor shows through the backdrop: 0 (black) to 100 (no
            -- darkening), or false for no backdrop.
            backdrop = 60,
        },
        -- Where answers are shown. `width` is a fraction of the editor (<= 1) or columns.
        -- `filetype` "markdown" lets your markdown renderer, ftplugin and previewers
        -- attach to answers with your own config; "conduit" keeps them all away.
        sidebar = { width = 0.35, position = "right", filetype = "markdown" },
        -- Border for conduit floats. nil: prompts follow 'winborder'.
        border = nil,
        -- Replace or add components by name (see :h conduit-components).
        components = {},
    },
    inline = {
        -- Agent for inline requests; defaults to `default_agent`.
        agent = nil,
        -- Start the agent when setup() runs, with an idle session, so the prompt shows its
        -- model and effort (and `/` commands) from the first request.
        preload = true,
        -- Session options for inline requests, layered over the agent's `options`.
        options = {},
        -- Give inline sessions the MCP servers too (the agent then starts them for every request).
        mcp_servers = false,
    },
    -- Every answer, edit and agent change, per project, in stdpath("state")/conduit/history.
    history = {
        enabled = true,
        max_entries = 1000,
        -- How :Conduit history lists entries: "float" (conduit's list), "select"
        -- (vim.ui.select: telescope, fzf-lua, snacks, ...) or fun(items, ctx).
        picker = "float",
        -- How :Conduit history qf opens the list: "copen", false (only set it)
        -- or fun(title). QuickFixCmdPost fires first either way.
        quickfix = "copen",
    },
    -- MCP servers for every session, by name; the agent runs them, not conduit (see :h conduit-mcp).
    mcp_servers = {},
    -- `@` mention and `/` command completion in prompts, through your own completion engine.
    completion = {
        -- "auto": coc.nvim if it's loaded, else blink.cmp, nvim-cmp or mini.completion
        -- (through conduit's in-process language server), else conduit's own popup.
        -- Or "lsp" (e.g. for vim.lsp.completion), "coc", "native", or false for none.
        engine = "auto",
        -- Only conduit's items in the prompt: the engine's buffer words, paths and
        -- snippets, and other language servers, stay out of it. Settings you made
        -- for the `conduit_input` filetype yourself are kept.
        exclusive = true,
        -- fun(): boolean, for <CR> with an engine conduit doesn't know: accept the
        -- open item and return true, or return false to send the prompt.
        accept = nil,
        -- The project's files for `@` mentions.
        files = {
            -- "auto": git in a repo, else fd (or fdfind), else rg, else a directory walk
            -- (depth 6, no dot-dirs or node_modules). Or "git", "fd", "rg", "walk", a
            -- command run in the project root that prints paths (a list, e.g.
            -- { "fd", "-t", "f" }), or function(root) returning paths.
            source = "auto",
            -- Milliseconds before a source is given up on (then the walk is used).
            timeout = 2000,
            -- Milliseconds a list stays fresh; 0 lists again on every @.
            cache = 10000,
            -- Most files kept, from any source.
            max = 5000,
        },
    },
    terminal = {
        -- Let agents run commands through Neovim (ACP terminals), under `sandbox`.
        enabled = true,
        -- Most bytes of output kept per command; the oldest output is dropped first.
        output_limit = 1024 * 1024,
    },
    -- Which files agents may touch, which commands they may run, and how commands are isolated.
    sandbox = {
        enabled = true,
        -- The working directory is always a root.
        roots = {},
        outside = "deny",
        -- Each part of a command line (split at `&&`, `|`, `;`, ...) is matched on its own.
        commands = {
            -- Commands run without asking unless `deny` matches them (or they use
            -- command substitution, set variables or read outside the roots).
            default = "allow",
            -- Commands that run without asking whatever `default` says.
            allow = {
                "^ls%f[%s%z]",
                "^pwd$",
                "^cat%f[%s%z]",
                "^head%f[%s%z]",
                "^tail%f[%s%z]",
                "^wc%f[%s%z]",
                "^rg%f[%s%z]",
                "^grep%f[%s%z]",
                "^git status%f[%s%z]",
                "^git diff%f[%s%z]",
                "^git log%f[%s%z]",
                "^git show%f[%s%z]",
            },
            deny = {
                "^sudo%f[%s%z]",
                "^doas%f[%s%z]",
                "^su%f[%s%z]",
                "^rm%s.*%-%a*[rR]%a*f",
                "^rm%s.*%-%a*f%a*[rR]",
                "^rm%s.*%-%-recursive",
                "^mkfs",
                "^dd%s",
                "^shutdown%f[%s%z]",
                "^reboot%f[%s%z]",
                "^chmod%s+%-R%s+777",
                "^git push%s.*%-%-force",
                "^git push%s.*%-f%f[%s%z]",
                "^git reset%s+%-%-hard",
                "^git clean%s+%-%a*f",
                -- Flags that make allowed commands run programs or write files.
                "^rg%s.*%-%-pre%f[=%s%z]",
                "^git%s.*%-%-output%f[=%s%z]",
                "^git%s.*%-%-ext%-diff",
                -- Piping into a shell (`curl ... | sh`).
                "^sh$",
                "^bash$",
                "^zsh$",
            },
        },
        isolation = {
            enabled = true,
            network = false,
            writable = {},
            env = "inherit",
            unavailable = "ask",
        },
        bypass = false,
    },
    -- How the agent changes files. With "auto", agents that can (Claude) get conduit's own
    -- read/edit/write tools instead of theirs: edits go into the buffers you have open (locked
    -- while pending, saved by you) and straight to disk for files you don't.
    edits = {
        route = "auto",
        -- Ask before each edit is applied, with the new text shown under the lines.
        review = false,
        -- How long an edit waits for you to leave insert mode in its buffer, in ms.
        max_wait = 3000,
        -- Commands that change files in place, refused while the agent has conduit's tools,
        -- so its edits can't go around them (redirections into the project are too). Matched
        -- against each part of a command line, like sandbox.commands.
        write_commands = {
            "^sed.*%s%-%a*i",
            "^sed.*%s%-%-in%-place",
            "^perl.*%s%-%a*i",
            "^ruby.*%s%-%a*i",
            "^g?awk%s.*inplace",
            "^tee%f[%s%z]",
            "^patch%f[%s%z]",
            "^ed%f[%s%z]",
            "^ex%f[%s%z]",
            "^truncate%f[%s%z]",
            "^dd%s.*of=",
            "^git%s+apply%f[%s%z]",
            "^git%s+checkout%s.*%-%-",
            "^git%s+restore%f[%s%z]",
            "^git%s+stash%s+pop%f[%s%z]",
            "^git%s+stash%s+apply%f[%s%z]",
        },
    },
    log_level = vim.log.levels.WARN,
}

---@type conduit.Config
M.options = vim.deepcopy(M.defaults)

---@param opts? table
function M.setup(opts)
    M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
    -- Pattern lists replace the defaults instead of merging index by index.
    local cmds = opts and opts.sandbox and opts.sandbox.commands
    for _, key in ipairs({ "allow", "deny" }) do
        if cmds and cmds[key] then
            M.options.sandbox.commands[key] = vim.deepcopy(cmds[key])
        end
    end
    if opts and opts.edits and opts.edits.write_commands then
        M.options.edits.write_commands = vim.deepcopy(opts.edits.write_commands)
    end
end

return M
