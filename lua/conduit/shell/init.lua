--- Shell command lines: splitting them into simple commands, the command a
--- tool call or terminal request runs, quoting, and wrapping a command in an
--- OS sandbox. Pure: nothing here runs anything.
local argv = require("conduit.shell.argv")
local isolate = require("conduit.shell.isolate")
local split = require("conduit.shell.split")

return {
    split_command_line = split.split_command_line,
    strip_command_wrappers = split.strip_command_wrappers,
    quote = argv.quote,
    command_label = argv.command_label,
    command_lines = argv.command_lines,
    argv_from_request = argv.argv_from_request,
    cwd_from_request = argv.cwd_from_request,
    sandbox_exec_profile = isolate.sandbox_exec_profile,
    wrap_for_backend = isolate.wrap_for_backend,
    minimal_env = isolate.minimal_env,
    MINIMAL_ENV = isolate.MINIMAL_ENV,
}
