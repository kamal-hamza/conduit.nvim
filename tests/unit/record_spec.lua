-- conduit.record: history entries as data.
local record = require("conduit.record")

---@param fields table
---@return conduit.HistoryEntry
local function entry(fields)
    return vim.tbl_extend(
        "keep",
        fields,
        { id = "1", time = 1, kind = "answer", file = "/p/a.lua", line1 = 1, line2 = 2, prompt = "" }
    ) --[[@as conduit.HistoryEntry]]
end

test("record: merging stored records, patches and removals", function()
    local lines = {
        vim.json.encode(entry({ id = "a", time = 1, prompt = "first" })),
        vim.json.encode(entry({ id = "b", time = 2, prompt = "second" })),
        vim.json.encode({ id = "a", outcome = "applied" }),
        vim.json.encode({ id = "b", removed = true }),
        "not json",
        vim.json.encode({ id = "c", outcome = "orphan patch" }),
    }
    local out = record.merge_records(lines)
    assert(#out == 1 and out[1].id == "a" and out[1].outcome == "applied")
    assert(record.project_file_name("/home/u/my proj") == "%home%u%my%proj.jsonl")
end)

test("record: building entries", function()
    assert(record.change_line("@@ -1,2 +7,3 @@") == 7 and record.change_line("") == 1)
    assert(select(2, record.edit_range(4, {})) == 5)
    local term = { command = "ls", exit = { exitCode = 1 } }
    function term.exit_description(_)
        return "exit code 1"
    end
    local act = record.activity({ "t1" }, { t1 = { title = "Read\nfile", kind = "read" } }, { term })
    assert(assert(act.tools)[1].title == "Read" and assert(act.commands)[1].exit == "exit code 1")
    assert(record.activity({}, {}, {}).tools == nil)
end)

test("record: labels, markdown, scopes and quickfix", function()
    local e = entry({ prompt = "why\nmore", outcome = "applied", text = "because" })
    assert(record.location_label(e) == "/p/a.lua:1-2")
    assert(record.location_label(entry({ kind = "change" }), function()
        return "a.lua"
    end) == "a.lua")
    assert(record.entry_markdown(e) == "**why** · /p/a.lua:1-2\n\n_applied_\n\nbecause")
    local other = entry({ id = "2", file = "/p/b.lua" })
    assert(record.default_scope({ e, other }, "/p/b.lua") == "buffer")
    assert(record.default_scope({ e }, "/p/c.lua") == "project")
    assert(#record.entries_in_scope({ e, other }, "/p/b.lua") == 1)
    assert(
        record.matches_query(e, "because") and record.matches_query(e, "answer") and not record.matches_query(e, "zzz")
    )
    assert(record.step_entry({ e, other }, "1", 1) == other and record.step_entry({ e, other }, "x", -1) == e)
    assert(record.qf_items({ e })[1].text == "answer: why")
end)

test("record: one-line labels for pickers", function()
    local e = entry({ time = 100, line1 = 12, prompt = "why\nmore", outcome = "applied" })
    assert(record.entry_label(e, 400) == "answer /p/a.lua:12  why (applied) · 5m", record.entry_label(e, 400))
    local c = entry({ kind = "change", created = true, prompt = "add it", outcome = "pending" })
    local label = record.entry_label(c, 1, function(p)
        return vim.fs.basename(p)
    end)
    assert(label == "change a.lua  created · add it · now", label)
    assert(record.entry_label(entry({ file = "" }), 1):find("[No Name]:1", 1, true))
    assert(record.entry_summary(entry({ kind = "change", deleted_file = true })) == "deleted")
end)
