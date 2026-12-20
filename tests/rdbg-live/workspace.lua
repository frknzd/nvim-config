-- Opt-in full workspace smoke with real nvim-dap + CodeLLDB, composed only
-- through rdbg.setup (no previous UI loaded):
--   nvim --headless --clean -l tests/rdbg-live/workspace.lua
local H = dofile("tests/rdbg-live/harness.lua")
local api = vim.api

H.run(function(t)
  vim.env.XDG_STATE_HOME = t.dir .. "/state"
  vim.o.columns, vim.o.lines = 200, 50
  local configured = package.loaded["lazy.core.config"] ~= nil
  if configured then
    -- Give Rust language plugins a real workspace root when the fixture buffer opens.
    assert(vim.fn.writefile({
      "[package]",
      'name = "fixture"',
      'version = "0.1.0"',
      'edition = "2021"',
      "[[bin]]",
      'name = "fixture"',
      'path = "fixture.rs"',
    }, t.dir .. "/Cargo.toml") == 0)
  end
  local rdbg = require("rdbg")
  local file = debug.getinfo(rdbg.setup, "S").source:sub(2)
  assert(vim.startswith(vim.uv.fs_realpath(file), H.root .. "/lua/"), "rdbg not from checkout: " .. file)
  local origin = api.nvim_get_current_win()
  local h = rdbg.setup({ dap = t.dap })
  local ok, err = xpcall(function()
    local session = t:launch()
    local panels, layout = h.panels, h.layout
    local function row(panel, name)
      local win = layout:win(panel.id)
      for i = 1, win and api.nvim_buf_line_count(api.nvim_win_get_buf(win)) or 0 do
        local r = panel:row(i)
        if r and r.node and r.node.name == name then
          return r
        end
      end
    end
    local function stopped(label, line, total)
      H.wait(label, function()
        h:settle(50)
        local ctx = h.session:context()
        local asm = panels.assembly
        local swin = layout:win("source")
        local x = row(panels.locals, "total")
        return ctx.phase == "paused"
          and ctx.frame
          and ctx.frame.line == line
          and swin
          and api.nvim_win_get_cursor(swin)[1] == line
          and asm:pc_line()
          and asm:pc_line() == asm:line_for_address(ctx.frame.instructionPointerReference)
          and x
          and x.node.value == total
          and table.concat(api.nvim_buf_get_lines(panels.stack.buf, 0, -1, false), "\n"):find("calculate", 1, true)
      end)
      print(("%s: line %d total=%s"):format(label, line, total))
    end
    assert(layout:visible(), "auto-shown at launch")
    stopped("breakpoint", t:line("BREAK HERE"), "40")
    if configured then
      api.nvim_win_call(layout:win("assembly"), function()
        assert(vim.fn.maparg("K", "n", false, true).callback == require("asmdoc").hover, "missing K docs")
      end)
    end
    assert(h:dispatch("step_over", { view = "source" }))
    stopped("step", t:line("STEP 01"), "42")

    assert(rdbg.hide())
    assert(h:settle())
    assert(not layout:visible() and api.nvim_get_current_win() == origin)
    local wins = #api.nvim_list_wins()
    assert(h:dispatch("step_over"))
    H.wait("hidden stop", function()
      local ctx = h.session:context()
      return ctx.stop_id == 3 and ctx.frame and ctx.frame.line == t:line("STEP 02")
    end)
    assert(h:settle() and #api.nvim_list_wins() == wins and not layout:visible(), "no windows while hidden")
    assert(rdbg.toggle())
    stopped("shown", t:line("STEP 02"), "42")

    assert(h:dispatch("continue"))
    H.wait("exit", function()
      local ctx = h.session:context()
      return session.closed and ctx.phase == "exited" and ctx.exit_code == 0
    end)
    assert(h:settle())
    assert(layout:visible(), "final snapshot visible")
    assert(vim.wo[layout:win("source")].winbar:find("exited (0)", 1, true))
    assert(api.nvim_buf_get_lines(panels.stack.buf, 0, 1, false)[1]:find("exited 0", 1, true))
    assert(row(panels.locals, "total"), "final locals retained")
    print("exited 0 with final snapshot")
  end, debug.traceback)
  rdbg.teardown()
  assert(ok, err)
  assert(api.nvim_get_current_win() == origin and #api.nvim_list_tabpages() == 1, "workspace removed")
end)
print("rdbg-live: workspace setup -> stop -> step -> hide -> show -> exit -> teardown")
