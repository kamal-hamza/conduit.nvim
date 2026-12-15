--- Agent edits that go into Neovim's buffers instead of the disk: the tools
--- conduit offers the agent, the text replacements they make, and the locks
--- that keep the user off lines a pending edit is about to replace. Pure.
local locks = require("conduit.edits.locks")
local replace = require("conduit.edits.replace")
local tools = require("conduit.edits.tools")

return {
    locks = locks,
    replace = replace,
    tools = tools,
}
