local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Statusline = H.load("rdbg.statusline")
  local Session = require("rdbg.session")
  local Layout = require("rdbg.layout")
  local Actions = require("rdbg.actions")
  local Controls = require("rdbg.controls")

  vim.o.columns, vim.o.lines = 200, 50
  local origin = api.nvim_get_current_win()

  -- Side-effect free until opted in: no provider, no augroup.
  H.eq(false, Statusline.active(), "inactive before lualine()")
  H.eq(false, pcall(api.nvim_get_autocmds, { group = "RdbgStatusline" }), "no augroup before opt-in")

  -- No rdbg handle (plugin not set up): no hint anywhere.
  H.eq(nil, Statusline.text())
  H.eq(false, Statusline.visible())

  -- width(): provider padding, global vs. per-window statusline.
  vim.o.laststatus = 3
  H.eq(198, Statusline.width(), "global statusline spans the editor")
  vim.o.laststatus = 2
  vim.cmd("vsplit")
  H.eq(api.nvim_win_get_width(0) - 2, Statusline.width(), "window statusline uses window width")
  api.nvim_win_close(0, true)
  vim.o.laststatus = 3

  -- Fake controls: text() memoizes per tick, changed() drops the cache.
  local calls, hint = 0, "x"
  local fake_controls = {
    hint = function(_, width)
      calls = calls + 1
      H.eq(Statusline.width(), width, "hint receives provider width")
      return hint
    end,
  }
  local handle = { controls = fake_controls }
  package.loaded.rdbg = {
    handle = function()
      return handle
    end,
  }
  H.eq("x", Statusline.text())
  H.eq(true, Statusline.visible())
  H.eq(1, calls, "memoized within one tick")
  hint = ""
  H.eq(true, Statusline.visible(), "cached within the tick until changed()")
  Statusline.changed()
  H.eq(false, Statusline.visible(), "empty hint is not visible")
  hint = nil
  Statusline.changed()
  H.eq(nil, Statusline.text())
  fake_controls.disposed = true
  Statusline.changed()
  local before = calls
  H.eq(nil, Statusline.text(), "disposed controls give no hint")
  H.eq(before, calls, "disposed controls not asked")
  handle = nil
  H.eq(nil, Statusline.text(), "no handle gives no hint")

  -- lualine(): wraps every regular component; hint goes first in section c.
  local refreshes = {}
  package.loaded.lualine = {
    refresh = function(o)
      table.insert(refreshes, o)
    end,
  }
  local own = 0
  local opts = {
    sections = {
      lualine_a = { "mode" },
      lualine_c = {
        {
          "filename",
          cond = function()
            own = own + 1
            return false
          end,
        },
      },
    },
  }
  H.eq(opts, Statusline.lualine(opts), "opts mutated in place and returned")
  for _, name in ipairs({ "lualine_b", "lualine_x", "lualine_y", "lualine_z" }) do
    H.eq({}, opts.sections[name], name .. " created empty")
  end
  local mode, hint_c, file = opts.sections.lualine_a[1], opts.sections.lualine_c[1], opts.sections.lualine_c[2]
  H.eq("mode", mode[1])
  H.eq("filename", file[1])
  H.eq(Statusline.visible, hint_c.cond)
  H.eq({ left = 1, right = 1 }, hint_c.padding)
  H.eq(true, Statusline.active(), "lualine provider active")
  H.eq(1, #api.nvim_get_autocmds({ group = "RdbgStatusline", pattern = "RdbgHint" }))
  Statusline.changed()
  H.eq({ { scope = "window", place = { "statusline" } } }, refreshes, "changed() refreshes lualine")

  -- Plugin spec: config hands lualine the transformed opts.
  local spec = dofile("lua/plugins/rdbg-statusline.lua")[1]
  H.eq("nvim-lualine/lualine.nvim", spec[1])
  local setup
  package.loaded.lualine.setup = function(o)
    setup = o
  end
  local spec_opts = { sections = { lualine_x = { "encoding" } } }
  spec.config(nil, spec_opts)
  H.eq(spec_opts, setup, "setup receives merged opts")
  H.eq("encoding", setup.sections.lualine_x[1][1])
  assert(type(setup.sections.lualine_x[1].cond) == "function", "regular component wrapped")
  assert(setup.sections.lualine_c[1].cond == Statusline.visible, "hint component inserted")

  -- Real workspace: the hint follows the session state in a focused pane.
  local fake = H.fake()
  local dap_calls = {}
  for _, name in ipairs({ "continue", "pause", "terminate" }) do
    fake.dap[name] = function()
      table.insert(dap_calls, name)
    end
  end
  local session = Session.new({ dap = fake.dap })
  local layout = Layout.new()
  local actions = Actions.new({ session = session, layout = layout, dap = fake.dap })
  local controls = Controls.new({ actions = actions, layout = layout, session = session })
  handle = { controls = controls }

  local function hint_in(view)
    local win = layout:win(view)
    assert(win, view .. " placed")
    api.nvim_set_current_win(win)
    Statusline.changed()
    return Statusline.text()
  end
  local function expect(state, text, present, absent)
    for _, word in ipairs(present) do
      assert(text:find(word, 1, true), state .. ": missing " .. word .. " in " .. text)
    end
    for _, word in ipairs(absent) do
      assert(not text:find(word, 1, true), state .. ": unexpected " .. word .. " in " .. text)
    end
    -- Rendered literally inside the provider padding.
    local shown = api.nvim_eval_statusline(text, {}).str
    assert(vim.fn.strdisplaywidth(shown) <= Statusline.width(), state .. ": fits")
  end

  -- No session: layout hidden, nothing to show.
  layout:update(session:context(), "session")
  H.eq(false, layout:visible())
  H.eq(nil, Statusline.text(), "no session: no hint")

  -- Running.
  local s = fake:session()
  s.initialized = true
  s.threads = { [7] = { id = 7, name = "main" } }
  fake.dap.set_session(s)
  session:focus(s)
  layout:update(session:context(), "session")
  assert(layout:visible(), "workspace opens for a running session")
  local running = hint_in("source")
  expect("running", running, { "pause", "stop" }, { "continue" })
  H.eq(true, Statusline.visible())
  H.eq(false, mode.cond(), "regular components hidden in a pane")
  H.eq(false, file.cond(), "hidden before own cond")
  H.eq(0, own, "own cond skipped while the hint shows")

  -- Stopped.
  s.stopped_thread_id = 7
  session:stop({ threadId = 7, reason = "breakpoint" }, 0)
  layout:update(session:context(), "stop")
  local stopped = hint_in("source")
  expect("stopped", stopped, { "continue", "Step over", "stop" }, { "pause" })

  -- Outside the workspace: regular statusline, own cond respected.
  api.nvim_set_current_win(origin)
  Statusline.changed()
  H.eq(nil, Statusline.text(), "editing window: no hint")
  H.eq(true, mode.cond())
  H.eq(false, file.cond(), "own cond still applies")
  H.eq(1, own)

  -- Terminated: session ends; no live actions are offered.
  s.stopped_thread_id = nil
  fake.dap.set_session(nil)
  session:finish("disconnected")
  layout:update(session:context(), "phase")
  assert(layout:visible(), "workspace stays for the post-mortem")
  expect("terminated", assert(hint_in("source")), { "continue" }, { "pause", "stop", "Step" })
  layout:hide()
  Statusline.changed()
  H.eq(nil, Statusline.text(), "hidden workspace: no hint")
  H.eq({}, dap_calls, "rendering never runs actions")

  controls:dispose()
  Statusline.changed()
  H.eq(nil, Statusline.text(), "disposed controls: no hint")
  layout:dispose()
  session:dispose()
  api.nvim_del_augroup_by_name("RdbgStatusline")
  package.loaded.lualine, package.loaded.rdbg = nil, nil
end)
