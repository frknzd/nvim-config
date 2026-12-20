-- `m` on a Locals row -> Memory view with real nvim-dap + CodeLLDB (nvim-7oa).
--   nvim --headless --clean -l tests/rdbg-live/memory.lua
-- CodeLLDB only sends Variable.memoryReference when initialize advertises
-- supportsMemoryReferences; pinned nvim-dap omits it, rdbg.adapter adds it.
local H = dofile("tests/rdbg-live/harness.lua")
local api = vim.api

local function hex(addr)
  local match = (addr or ""):lower():match("0x(%x+)")
  return match and match:gsub("^0+", "") or (addr or ""):lower():gsub("^0x0*", "")
end

H.run(function(t)
  vim.env.XDG_STATE_HOME = t.dir .. "/state"
  vim.o.columns, vim.o.lines = 200, 50
  local rdbg = require("rdbg")
  local file = vim.uv.fs_realpath(debug.getinfo(rdbg.setup, "S").source:sub(2))
  assert(vim.startswith(file, H.root .. "/lua/"), "rdbg not from checkout: " .. file)
  local h = rdbg.setup({ dap = t.dap })
  local key, init = "rdbg-memory", {}
  t.dap.listeners.after.initialize[key] = function(_, _, body, args)
    init.args, init.caps = args, body
  end
  local ok, err = xpcall(function()
    t:launch()
    assert(init.args and init.args.supportsMemoryReferences == true, vim.inspect(init.args))
    assert(init.caps.supportsReadMemoryRequest == true, "CodeLLDB lacks readMemory")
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
    H.wait("locals total", function()
      local ctx = h.session:context()
      local r = row(P.locals, "total")
      return ctx.phase == "paused" and P.locals.ready and r and r.node.value == "40"
    end)
    assert(h:settle())
    local total = row(P.locals, "total")
    local ref = total.data.memoryReference
    assert(type(ref) == "string" and ref:find("%S"), "total has no memoryReference: " .. vim.inspect(total.data))
    print("total memoryReference=" .. ref)

    -- Real key press in the Locals window.
    local lwin = assert(layout:win("locals"))
    api.nvim_set_current_win(lwin)
    api.nvim_win_set_cursor(lwin, { total.line, 0 })
    api.nvim_feedkeys("m", "x", false)
    local function page(label, base)
      local lines
      H.wait(label, function()
        local win = layout:win("memory")
        lines = win and api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false) or {}
        return lines[2] ~= nil and P.memory:row(2) ~= nil
      end)
      assert(hex(lines[1]) == hex(base), ("base %s, expected %s"):format(lines[1], base))
      return lines
    end
    local lines = page("memory view", ref)
    -- i32 40 little-endian.
    assert(lines[2]:find("^0x%x+  28 00 00 00  .*|%(%.%.%..*|$"), lines[2])
    print("m -> " .. lines[1] .. " | " .. lines[2])

    -- ]m pages forward by 128 bytes from the same reference.
    api.nvim_set_current_win(assert(layout:win("memory")))
    api.nvim_feedkeys("]m", "x", false)
    local nextbase = ("0x%x"):format(tonumber(hex(ref), 16) + 128)
    H.wait("next page", function()
      local first = api.nvim_buf_get_lines(P.memory.buf, 0, 1, false)[1]
      return P.memory.offset == 128 and first and hex(first) == hex(nextbase)
    end)
    print("]m -> " .. api.nvim_buf_get_lines(P.memory.buf, 0, 1, false)[1])
  end, debug.traceback)
  t.dap.listeners.after.initialize[key] = nil
  rdbg.teardown()
  assert(ok, err)
end)
print("rdbg-live memory: ok")
