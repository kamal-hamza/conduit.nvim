--- The Agent class, shared by the files that add its methods: `agent` (process
--- and sessions), `agent.options`, `agent.requests` (agent→client requests) and
--- `agent.terminals`.
local acp = require("conduit.acp")

---@class conduit.SessionHandler
---@field on_update fun(self, update: table)
---@field request_permission fun(self, params: table, respond: fun(err: table?, result: any), reason: string?)
---@field on_agent_exit fun(self, code: integer)
---@field cwd? string Working directory of the session (default for terminals)
---@field tools? table<string, table> Tool calls seen so far, by id (permission requests may only carry the id)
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
---@field version? integer The ACP version the agent speaks (1 or 2), once started
---@field seen_tools table<string, table<string, true>> Tool call ids reported per session (v2 has no `tool_call`)
---@field turns table<string, conduit.Turn> v2 turns in flight, by session id

---A v2 turn: `session/prompt` answers at once, the turn ends with a `state_update`.
---@class conduit.Turn
---@field finish fun(err: string?, result: table?)
---@field accepted? boolean `session/prompt` answered
---@field running? boolean The session went `running` after the prompt was sent
---@field ended? { result: table, err?: string } It went idle before `session/prompt` answered
local Agent = {}
Agent.__index = Agent

---An ACP error (or any error) as one line of text.
Agent.error_message = acp.error_message

return Agent
