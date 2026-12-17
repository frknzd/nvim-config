-- End-to-end workspace check with real nvim-dap + CodeLLDB, plus reply-to-render latency (.15).
--   nvim --headless --clean -l tests/rdbg-live/e2e.lua   (RDBG_REPORT=<file> writes JSON results)
-- Latency per warmed step: last panel flush minus the last DAP reply it depended on.
local H = dofile("tests/rdbg-live/harness.lua")
local api, uv = vim.api, vim.uv
local budget = tonumber(vim.env.RDBG_BUDGET_MS) or 100

local function hex(addr)
  return (addr or ""):lower():gsub("^0x0*", "")
end

H.run(function(t)
  vim.env.XDG_STATE_HOME = t.dir .. "/state"
  vim.o.columns, vim.o.lines = 200, 50
  local rdbg = require("rdbg")
  local file = uv.fs_realpath(debug.getinfo(rdbg.setup, "S").source:sub(2))
  assert(vim.startswith(file, H.root .. "/lua/"), "rdbg not from checkout: " .. file)
  local h = rdbg.setup({ dap = t.dap })
  local key, replies, flushes = "rdbg-e2e", {}, {}
  local commands = { "stackTrace", "scopes", "variables", "disassemble", "evaluate", "threads" }
  for _, c in ipairs(commands) do
    t.dap.listeners.after[c][key] = function()
      replies[#replies + 1] = uv.hrtime()
    end
  end
  local flush = h.controller.flush
  h.controller.flush = function(self, ...)
    flush(self, ...)
    flushes[#flushes + 1] = uv.hrtime()
  end

  local ok, err = xpcall(function()
    local session = t:launch()
    local P, layout = h.panels, h.layout
    local function row(panel, name)
      local win = layout:win(panel.id)
      for i = 1, win and api.nvim_buf_line_count(api.nvim_win_get_buf(win)) or 0 do
        local r = panel:row(i)
        if r and r.node and r.node.name == name then
          return r
        end
      end
    end
    local function ready(line)
      local ctx = h.session:context()
      local asm, swin = P.assembly, layout:win("source")
      local top = api.nvim_buf_get_lines(P.stack.buf, 0, 1, false)[1] or ""
      return ctx.phase == "paused"
        and ctx.frame
        and (not line or ctx.frame.line == line)
        and swin
        and api.nvim_win_get_cursor(swin)[1] == ctx.frame.line
        and asm:pc_line()
        and asm:pc_line() == asm:line_for_address(ctx.frame.instructionPointerReference)
        and P.locals.ready
        and P.locals.generation == ctx.generation
        and row(P.locals, "total")
        and top:find("calculate", 1, true)
    end
    local function at(label, line)
      H.wait(label, function()
        return ready(line)
      end)
      assert(h:settle(2000), "settle " .. label)
    end
    local results = { steps = {} }
    local function check(name, cond, detail)
      results[name] = cond and true or false
      print(("%s %s%s"):format(cond and "ok  " or "FAIL", name, detail and (" — " .. detail) or ""))
      assert(cond, name)
    end

    at("breakpoint", t:line("BREAK HERE"))
    check("auto_show", layout:visible())

    -- Set a watch at the initial breakpoint and verify it changes on the first step.
    layout:show_view("watch")
    assert(h:settle())
    vim.ui.input = function(_, cb)
      cb("total * 2")
    end
    assert(P.watch:add())
    local function watch(expected)
      H.wait("watch = " .. expected, function()
        local r = row(P.watch, "total * 2")
        if r then
          assert(not r.node.error, r.node.error)
          return r.node.value == expected
        end
      end)
    end
    watch("80")
    layout:show_view("locals")
    assert(h:settle())

    -- Latency: 13 source steps, the first 3 are warm-up.
    for i = 1, 13 do
      local line = t:line(("STEP %02d"):format(i))
      replies, flushes = {}, {}
      local t0 = uv.hrtime()
      assert(h:dispatch("step_over", { view = "source" }))
      at("step " .. i, line)
      if i == 1 then
        layout:show_view("watch")
        assert(h:settle())
        watch("84")
        check("watch", true, "80 -> 84")
        layout:show_view("locals")
        at("back to locals", line)
      end
      local last, reply = flushes[#flushes], nil
      for _, r in ipairs(replies) do
        if r <= last and (not reply or r > reply) then
          reply = r
        end
      end
      assert(reply, "missing DAP reply before render")
      if i > 3 then
        table.insert(results.steps, { render = (last - reply) / 1e6, total = (last - t0) / 1e6 })
      end
    end
    local render, total = {}, {}
    for i, s in ipairs(results.steps) do
      render[i], total[i] = s.render, s.total
    end
    table.sort(render)
    table.sort(total)
    results.latency = {
      samples = #render,
      render_median = render[math.ceil(#render / 2)],
      render_max = render[#render],
      step_median = total[math.ceil(#total / 2)],
      step_max = total[#total],
      budget = budget,
    }
    local l = results.latency
    print(
      ("latency: %d warmed steps, render after last reply median %.1f ms max %.1f ms; step round trip median %.1f ms max %.1f ms"):format(
        l.samples,
        l.render_median,
        l.render_max,
        l.step_median,
        l.step_max
      )
    )
    check(
      "latency_budget",
      l.samples >= 10 and l.render_max < budget,
      ("max %.1f ms < %d ms"):format(l.render_max, budget)
    )

    -- Program output reached the Output view.
    local out = table.concat(api.nvim_buf_get_lines(P.output:buffer(session), 0, -1, false), "\n")
    check("output", out:find("rdbg start", 1, true) ~= nil)

    -- K documentation resolves the PC instruction's mnemonic.
    local asm = P.assembly
    local pcl = api.nvim_buf_get_lines(asm.buf, asm:pc_line() - 1, asm:pc_line(), false)[1]
    local mnemonic = require("asmdoc").mnemonic(pcl, "dap-disassembly")
    check("asm_mnemonic", mnemonic and mnemonic ~= "", mnemonic)

    -- Assembly -> Source and Source -> Assembly cursor sync.
    local ctx = h.session:context()
    local target
    for i = 1, api.nvim_buf_line_count(asm.buf) do
      local r = asm:row(i)
      if r and r.data.kind == "instruction" and r.location and r.location.line ~= ctx.frame.line then
        target = { i, r.location.line }
        break
      end
    end
    assert(target, "no other mapped instruction")
    local awin, swin = layout:win("assembly"), layout:win("source")
    api.nvim_set_current_win(awin)
    api.nvim_win_set_cursor(awin, { target[1], 0 })
    h.sync:moved()
    assert(h:settle())
    check("sync_asm_to_source", api.nvim_win_get_cursor(swin)[1] == target[2])
    api.nvim_set_current_win(swin)
    api.nvim_win_set_cursor(swin, { ctx.frame.line, 0 })
    h.sync:moved()
    assert(h:settle())
    local rows = asm:lines_for(t.source, ctx.frame.line)
    check("sync_source_to_asm", vim.tbl_contains(rows, api.nvim_win_get_cursor(awin)[1]))

    -- Stack selection inspects the caller; return to PC restores.
    H.wait("caller row", function()
      return P.stack:row(2) ~= nil
    end)
    assert(P.stack:open(P.stack:row(2)))
    assert(h:settle())
    local caller = h.session:context().frame.name
    assert(h:dispatch("return_to_pc"))
    assert(h:settle())
    check("stack_switch", caller:find("report", 1, true) and h.session:context().frame.name:find("calculate", 1, true))
    at("back at PC")

    -- Expand a struct, edit a local.
    assert(P.locals:expand(row(P.locals, "record")))
    H.wait("record children", function()
      return row(P.locals, "origin") ~= nil
    end)
    check("expand", true)
    vim.ui.input = function(_, cb)
      cb("5")
    end
    assert(P.locals:set(row(P.locals, "delta")))
    H.wait("delta=5", function()
      local r = row(P.locals, "delta")
      return r and r.node.value == "5"
    end)
    check("set_variable", true)

    -- Instruction step from the Assembly view.
    local before = h.session:context()
    assert(h:dispatch("step_over", { view = "assembly" }))
    H.wait("instruction step", function()
      local c = h.session:context()
      return c.stop_id > before.stop_id and ready()
    end)
    assert(h:settle())
    local after = h.session:context()
    check(
      "instruction_step",
      hex(after.frame.instructionPointerReference) ~= hex(before.frame.instructionPointerReference)
    )

    -- Instruction breakpoint ahead of the PC, hit on continue, then removed.
    local here = after.frame.line
    local bp
    for i = asm:pc_line() + 1, api.nvim_buf_line_count(asm.buf) do
      local r = asm:row(i)
      if r and r.data.kind == "instruction" and r.location and r.location.line > here then
        bp = { line = i, address = r.address }
        break
      end
    end
    assert(bp, "no instruction ahead")
    awin = layout:win("assembly")
    assert(h:dispatch("breakpoint.toggle", { win = awin, line = bp.line }))
    local run = P.breakpoints.runs[after.session]
    H.wait("instruction breakpoint verified", function()
      return run and not run.pending and #run.items == 1 and run.items[1].state and run.items[1].state.verified
    end)
    assert(h:dispatch("continue"))
    H.wait("instruction breakpoint hit", function()
      local c = h.session:context()
      return c.phase == "paused" and c.stop_id > after.stop_id and ready()
    end)
    assert(h:settle())
    check("instruction_breakpoint", hex(h.session:context().frame.instructionPointerReference) == hex(bp.address))
    local line = asm:line_for_address(bp.address)
    assert(line and h:dispatch("breakpoint.toggle", { win = layout:win("assembly"), line = line }))
    H.wait("instruction breakpoint removed", function()
      return not run.pending and #run.items == 0
    end)

    -- Run to exit; the final snapshot stays visible.
    assert(h:dispatch("continue"))
    H.wait("exit", function()
      local c = h.session:context()
      return session.closed and c.phase == "exited" and c.exit_code == 0
    end)
    assert(h:settle())
    check("exit_snapshot", layout:visible() and row(P.locals, "total") ~= nil)

    if vim.env.RDBG_REPORT and vim.env.RDBG_REPORT ~= "" then
      vim.fn.writefile({ vim.json.encode(results) }, vim.env.RDBG_REPORT)
    end
  end, debug.traceback)
  for _, c in ipairs(commands) do
    t.dap.listeners.after[c][key] = nil
  end
  rdbg.teardown()
  assert(ok, err)
end)
print("rdbg-live e2e: ok")
