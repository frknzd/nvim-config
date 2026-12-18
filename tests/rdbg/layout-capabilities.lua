local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  H.load("rdbg.capabilities")
  local Layout = H.load("rdbg.layout")
  local function screen(cols, lines)
    vim.o.columns, vim.o.lines = cols, lines
  end
  screen(200, 50)
  vim.o.hidden = true
  local origin = api.nvim_get_current_win()
  local origin_tab = api.nvim_get_current_tabpage()

  -- Real, modified source buffer bound like the source panel would.
  local source = api.nvim_create_buf(true, false)
  local lines = {}
  for i = 1, 100 do
    lines[i] = "unsaved " .. i
  end
  api.nvim_buf_set_lines(source, 0, -1, false, lines)
  local layout = Layout.new()
  local notified, created = 0, 0
  layout:subscribe(function()
    notified = notified + 1
    local win = layout:win("source")
    if win and api.nvim_win_get_buf(win) ~= source then
      api.nvim_win_set_buf(win, source)
    end
  end)
  api.nvim_create_autocmd("WinNew", {
    callback = function()
      created = created + 1
    end,
  })
  local function wins()
    local result = {}
    for _, id in ipairs(layout:panes()) do
      result[id] = layout.windows[id]
    end
    return result
  end
  local function tabs()
    local result = {}
    for _, id in ipairs(layout:panes()) do
      result[id] = layout:views(id)
    end
    return result
  end
  -- Policy must never send requests.
  local function session()
    return {
      request = function()
        error("layout must not send DAP requests")
      end,
    }
  end
  local native = session()
  local ctx = { phase = "starting", session = native, session_id = 1, capabilities = {} }
  local registers = { { name = "Locals" }, { name = "Registers", presentationHint = "registers" } }

  -- Unknown startup shows every view, including assembly and registers.
  layout:update(ctx, "session")
  H.eq({ "code", "asm", "inspector", "navigation", "console" }, layout:panes(), "startup panes")
  H.eq({ "locals", "watch", "registers", "memory" }, layout:views("inspector"))
  local code = layout:win("source")
  local code_width = api.nvim_win_get_width(code)
  api.nvim_win_set_cursor(code, { 40, 2 })
  api.nvim_buf_set_lines(source, 0, 1, false, { "edited" })
  lines[1] = "edited"
  local asm_wide = api.nvim_win_get_width(layout.windows.asm)

  -- Initialization omits the flag: assembly gone, source gets its space back.
  ctx = vim.tbl_extend("force", ctx, { phase = "running" })
  layout:update(ctx, "phase")
  H.eq({ "code", "inspector", "navigation", "console" }, layout:panes(), "absent flag")
  H.eq(code, layout:win("source"), "same source window")
  H.eq(code, api.nvim_get_current_win(), "focus kept")
  assert(api.nvim_win_get_width(code) > code_width + asm_wide / 2, "source reclaims width")
  H.eq(source, api.nvim_win_get_buf(code))
  H.eq({ 40, 2 }, api.nvim_win_get_cursor(code), "cursor kept")
  H.eq(lines, api.nvim_buf_get_lines(source, 0, -1, false))
  assert(vim.bo[source].modified)
  H.eq(nil, layout:pane("assembly"))

  -- Stop without registers scope omits Registers; data refresh does not rebuild.
  local frame =
    { id = 1, name = "main", line = 4, source = { path = "/src/main.rs" }, scopes = { { name = "Locals" } } }
  ctx = vim.tbl_extend("force", ctx, { phase = "paused", frame = frame })
  layout:update(ctx, "stop")
  H.eq({ "locals", "watch" }, layout:views("inspector"), "no registers")
  local stable, sizes, before, made = wins(), {}, notified, created
  for id, win in pairs(stable) do
    sizes[id] = { api.nvim_win_get_width(win), api.nvim_win_get_height(win) }
  end
  for _ = 1, 3 do
    layout:update(ctx, "data")
    layout:update(ctx, "selection", { { name = "Locals" } })
  end
  H.eq(stable, wins(), "no rebuild on refresh")
  for id, win in pairs(stable) do
    H.eq(sizes[id], { api.nvim_win_get_width(win), api.nvim_win_get_height(win) }, "geometry " .. id)
  end
  H.eq(before, notified, "no notifications on refresh")
  H.eq(made, created, "no windows on refresh")

  -- Explicit request pins hidden views until reset; refresh keeps them.
  layout:show_view("registers")
  H.eq("registers", layout:active())
  layout:show_view("assembly")
  H.eq("assembly", layout:active())
  H.eq({ "code", "asm", "inspector", "navigation", "console" }, layout:panes(), "override")
  layout:update(ctx, "data")
  H.eq("assembly", layout:active(), "override survives refresh")
  H.eq({ "locals", "watch", "registers" }, layout:views("inspector"))
  layout:show_view("source")
  layout:reset()
  H.eq({ "code", "inspector", "navigation", "console" }, layout:panes(), "reset clears overrides")
  H.eq({ "locals", "watch" }, layout:views("inspector"))
  H.eq("source", layout:active())
  H.eq(source, api.nvim_win_get_buf(layout:win("source")))

  -- Compact tools tab omits unsupported views.
  screen(80, 24)
  layout:reflow()
  H.eq({ "code", "tools" }, layout:panes())
  H.eq({ "locals", "watch", "stack", "threads", "breakpoints", "output", "repl" }, layout:views("tools"))
  layout:update(vim.tbl_extend("force", ctx, { frame = { id = 2, scopes = registers } }), "data")
  layout:show_view("locals")
  layout:show_view("stack")
  layout:show_view("registers")
  layout:update(ctx, "data", {})
  H.eq("locals", layout:active(), "compact fallback wins over recent stack in same pane")
  screen(200, 50)
  layout:reflow()
  H.eq({ "code", "inspector", "navigation", "console" }, layout:panes())

  -- Manual move and zoom survive a capability change; focus stays put.
  layout:move("locals", "navigation")
  layout:zoom()
  H.eq({ "navigation" }, layout:panes())
  local zoomed = api.nvim_get_current_win()
  ctx = vim.tbl_extend("force", ctx, { capabilities = { supportsDisassembleRequest = true } })
  layout:update(ctx, "data")
  H.eq({ "navigation" }, layout:panes(), "zoom kept")
  H.eq(zoomed, api.nvim_get_current_win())
  H.eq("locals", layout:active())
  layout:zoom()
  H.eq({ "code", "asm", "inspector", "navigation", "console" }, layout:panes(), "assembly returns")
  H.eq("navigation", layout:pane("locals"), "move kept")
  layout:reset()

  -- Switch to a source-only session while assembly has focus.
  layout:show_view("assembly")
  local script = session()
  ctx = { phase = "running", session = script, session_id = 2, capabilities = {} }
  layout:update(ctx, "session")
  H.eq({ "code", "inspector", "navigation", "console" }, layout:panes(), "source-only")
  H.eq("source", layout:active(), "focus falls back to source")
  H.eq({ "locals", "watch", "registers" }, layout:views("inspector"), "unknown scopes keep registers")

  -- Hidden: updates change no windows; show applies the new plan.
  layout:hide()
  H.eq(origin, api.nvim_get_current_win())
  local count = #api.nvim_list_wins()
  made = created
  local pc = { id = 7, name = "_start", instructionPointerReference = "0x1000", scopes = registers }
  ctx = {
    phase = "paused",
    session = script,
    session_id = 2,
    capabilities = { supportsDisassembleRequest = true },
    frame = pc,
  }
  layout:update(ctx, "phase")
  layout:update(ctx, "stop")
  assert(not layout:visible(), "stays hidden")
  H.eq(count, #api.nvim_list_wins())
  H.eq(made, created)
  layout:show()
  H.eq({ "code", "asm", "inspector", "navigation", "console" }, layout:panes(), "native no-source frame")
  H.eq({ "locals", "watch", "registers" }, layout:views("inspector"))
  H.eq("source", layout:active())

  -- Visible but in another tab: no focus or tab change until the user returns.
  local debug_tab = api.nvim_get_current_tabpage()
  api.nvim_set_current_tabpage(origin_tab)
  local frozen = wins()
  ctx = { phase = "running", session = script, session_id = 4, capabilities = {} }
  layout:update(ctx, "session")
  H.eq(origin, api.nvim_get_current_win(), "no focus steal")
  H.eq(frozen, wins(), "deferred while away")
  api.nvim_set_current_tabpage(debug_tab)
  H.wait(function()
    return not layout.windows.asm
  end, "apply on return")
  H.eq({ "code", "inspector", "navigation", "console" }, layout:panes())
  H.eq("source", layout:active())

  -- Unowned window in the debug tab keeps focus too.
  vim.cmd("split")
  local extra = api.nvim_get_current_win()
  ctx = vim.tbl_extend("force", ctx, { capabilities = { supportsDisassembleRequest = true } })
  layout:update(ctx, "phase")
  H.eq(extra, api.nvim_get_current_win(), "unowned window keeps focus")
  api.nvim_win_close(extra, true)
  H.wait(function()
    return layout.windows.asm ~= nil and layout:win("assembly") ~= nil
  end, "apply on WinEnter")

  -- No capabilities (partial context) means unknown: every view stays.
  layout:update({ phase = "paused", session_id = 4, frame = { id = 1, scopes = {} } }, "data")
  H.eq({ "locals", "watch", "registers", "memory" }, layout:views("inspector"), "partial context")

  layout:dispose()
  H.eq(lines, api.nvim_buf_get_lines(source, 0, -1, false))
  assert(api.nvim_buf_is_valid(source) and vim.bo[source].modified)
end)
