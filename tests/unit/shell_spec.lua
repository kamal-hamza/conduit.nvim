-- conduit.shell: command lines, argv and OS sandbox wrapping.
local shell = require("conduit.shell")

test("shell: split command lines at separators, noting substitution and redirects", function()
    local split = shell.split_command_line("env FOO=1 git status && echo 'a && b' > out.txt 2>&1 | wc -l")
    assert(vim.deep_equal(split.parts, { "git status", "echo 'a && b' > out.txt 2>&1", "wc -l" }), vim.inspect(split))
    assert(vim.deep_equal(split.redirects, { "out.txt" }))
    assert(not split.substitution)
    assert(shell.split_command_line("echo $(whoami)").substitution)
    assert(shell.strip_command_wrappers("timeout 5 nohup sudo ls") == "sudo ls")
end)

test("shell: the command behind a tool call's raw input", function()
    assert(vim.deep_equal(shell.command_lines({ command = "make\nmake test\n" }), { "make", "make test" }))
    assert(vim.deep_equal(shell.command_lines({ command = { "bash", "-lc", "ls -a" } }), { "ls -a" }))
    assert(vim.deep_equal(shell.command_lines({ command = { "git", "log" } }), { "git log" }))
    assert(shell.command_lines({ command = { 1 } }) == nil)
    assert(shell.command_lines("ls") == nil)
end)

test("shell: argv for terminal requests, with shell lines through sh", function()
    local function exe(name)
        return name == "git"
    end
    local argv, shown = shell.argv_from_request({ command = "git", args = { "log", "a b" } }, { is_executable = exe })
    assert(vim.deep_equal(argv, { "git", "log", "a b" }) and shown == "git log 'a b'", shown)
    argv = shell.argv_from_request({ command = "ls | wc -l" }, { is_executable = exe })
    assert(vim.deep_equal(argv, { "sh", "-c", "ls | wc -l" }))
    argv = shell.argv_from_request({ command = "ls | wc -l" }, { is_executable = exe, windows = true })
    assert(argv and argv[1] == "cmd.exe")
    assert(shell.argv_from_request({}, { is_executable = exe }) == nil)
    assert(shell.quote("it's") == [['it'\''s']])
    assert(
        shell.cwd_from_request({ cwd = "rel" }, "/d") == "/d" and shell.cwd_from_request({ cwd = "/x" }, "/d") == "/x"
    )
end)

test("shell: wrapping for bwrap and sandbox-exec", function()
    local opts = { writable = { "/p" }, network = false, cwd = "/p" }
    local bwrap = shell.wrap_for_backend({ "ls" }, "bwrap", opts)
    assert(vim.list_contains(bwrap, "--unshare-net") and bwrap[#bwrap] == "ls")
    local mac = shell.wrap_for_backend({ "ls" }, "sandbox-exec", opts)
    assert(mac[1] == "sandbox-exec" and mac[3]:find('(subpath "/p")', 1, true) and mac[3]:find("deny network"))
    local env = shell.minimal_env(function(name)
        return name == "PATH" and "/bin" or nil
    end, { X = "1" })
    assert(env.PATH == "/bin" and env.X == "1" and env.HOME == nil)
end)
