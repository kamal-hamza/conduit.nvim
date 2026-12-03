--- The Agent class, shared by the files that add its methods: `agent` (process
--- and sessions), `agent.options`, `agent.requests` (agent→client requests) and
--- `agent.terminals`.
---@class conduit.SessionHandler
---@field on_update fun(self, update: table)
---@field request_permission fun(self, params: table, respond: fun(err: table?, result: any), reason: string?)
---@field on_agent_exit fun(self, code: integer)
---@field cwd? string Working directory of the session (default for terminals)
---@field tools? table<string, table> Tool calls seen so far, by id (permission requests may only carry the id)
---@field review_changed? fun(self, tool_call_id: string) The review state of a tool call's files changed
---@field on_decision? fun(self, tool_call_id: string, decision: conduit.Decision|string, reason: string?) The sandbox
---answered a permission request (or passed it on to the user)
---@field on_terminal? fun(self, term: conduit.Terminal) A command started (or was refused) for the session

---A slash command the agent advertises (`available_commands_update`).
---@class conduit.Command
---@field name string Without the leading `/`
---@field description? string
---@field input? { hint?: string } Present when the command takes arguments

---@class (partial) conduit.Agent
---@field name string
---@field spec conduit.AgentSpec
---@field rpc? conduit.Rpc
---@field info? table Result of `initialize`
---@field state "idle"|"starting"|"ready"
---@field sessions table<string, conduit.SessionHandler>
---@field options table<string, conduit.Option[]> Session options by session id
---@field commands table<string, conduit.Command[]> Slash commands by session id
---@field last_commands conduit.Command[] Most recent command list from any session
---@field last_options conduit.Option[] Most recent options of any session (for prompts opened before a session)
---@field usage table<string, conduit.Usage> Context use by session id (`usage_update`)
---@field terminals table<string, conduit.Terminal> Terminals by id: commands run for the agent and
---display terminals it reports, kept (with their output) until their session closes
---@field terminal_count integer
---@field waiting fun(err: string?)[] Callbacks waiting for `start` to finish
local Agent = {}
Agent.__index = Agent

---An ACP error (or any error) as one line of text.
---@param err table|string
---@return string
function Agent.error_message(err)
    if type(err) == "table" then
        local msg = err.message or vim.inspect(err)
        local details = type(err.data) == "table" and err.data.details
        return details and ("%s: %s"):format(msg, details) or msg
    end
    return tostring(err)
end

return Agent
