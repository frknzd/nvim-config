-- Live preview for tests/rdbg-live/capture.sh (.19): the composed workspace stopped in a real
-- CodeLLDB session, after two steps (changed values), an expanded struct and a watch.
-- Needs RDBG_DAP / RDBG_CODELLDB in the environment (capture isolates XDG_DATA_HOME).
local root = assert(vim.env.RDBG_CAPTURE_ROOT, "run through tests/rdbg-live/capture.sh")
local H = dofile(root .. "/tests/rdbg-live/harness.lua")
local api = vim.api

local function signal(path, text)
  local tmp = path .. ".tmp"
  local f = assert(io.open(tmp, "w"))
  f:write(text)
  f:close()
  assert(os.rename(tmp, path))
end

vim.schedule(function()
  local ok, err = xpcall(function()
    H.run(function(t)
      vim.env.XDG_STATE_HOME = t.dir .. "/state"
      local rdbg = require("rdbg")
      local h = rdbg.setup({ dap = t.dap })
      local ok2, err2 = xpcall(function()
        t:launch()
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
        local function stop(n)
          H.wait("stop " .. n, function()
            local c = h.session:context()
            return c.stop_id == n and c.frame and P.locals.ready and P.locals.generation == c.generation
          end)
          assert(h:settle(2000))
        end
        stop(1)
        if layout:pane("watch") then
          layout:show_view("watch")
          assert(h:settle())
          vim.ui.input = function(_, cb)
            cb("total * 2")
          end
          P.watch:add()
          H.wait("watch", function()
            local r = row(P.watch, "total * 2")
            return r and r.node.value == "80"
          end)
        end
        layout:show_view("locals")
        assert(h:settle())
        for n = 2, 3 do
          assert(h:dispatch("step_over", { view = "source" }))
          stop(n)
        end
        H.wait("record row", function()
          return row(P.locals, "record") ~= nil
        end)
        P.locals:expand(row(P.locals, "record"))
        H.wait("record children", function()
          return row(P.locals, "origin") ~= nil
        end)
        layout:show_view("source")
        assert(h:settle())
        vim.cmd("redraw!")
        signal(vim.env.RDBG_CAPTURE_READY, "exit\n")
        H.wait("capture done", function()
          return vim.uv.fs_stat(vim.env.RDBG_CAPTURE_DONE) ~= nil
        end, 120000)
      end, debug.traceback)
      rdbg.teardown()
      assert(ok2, err2)
    end)
  end, debug.traceback)
  if not ok and vim.env.RDBG_CAPTURE_ERROR then
    signal(vim.env.RDBG_CAPTURE_ERROR, tostring(err) .. "\n")
  end
  vim.cmd("qa!")
end)
