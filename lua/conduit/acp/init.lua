--- The Agent Client Protocol as data: session options, usage, tool calls,
--- permission requests, display terminals, MCP server payloads, session
--- messages and JSON-RPC framing. Pure: it reads and builds protocol messages,
--- `agent` sends them.
return {
    options = require("conduit.acp.options"),
    usage = require("conduit.acp.usage"),
    tool = require("conduit.acp.tool"),
    permission = require("conduit.acp.permission"),
    mcp = require("conduit.acp.mcp"),
    mcp_server = require("conduit.acp.mcp_server"),
    jsonrpc = require("conduit.acp.jsonrpc"),
    session = require("conduit.acp.session"),
    terminal = require("conduit.acp.terminal"),
    v2 = require("conduit.acp.v2"),
    error_message = require("conduit.acp.jsonrpc").error_message,
}
