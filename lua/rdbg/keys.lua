-- Keyboard bindings plus the non-core actions (CONTRACT "Actions and chrome").
-- Requiring is side-effect free; nothing is mapped until :install() / :attach().
--
--   local keys = require("rdbg.keys").new({
--     actions = registry,            -- rdbg.actions registry (core ids already registered)
--     layout = layout, session = session, panels = panels,
--     controls = function() return controls end, -- table or getter (palette, help)
--     sync = sync,                   -- optional; return_to_pc recenters both code panes
--     navigate = fn(dir),            -- optional; default config.navigate, else wincmd
--     notify = fn(msg, level),       -- optional; disabled-action reasons
--   })
--   keys:specs()           -- global lazy.nvim-style specs { lhs, rhs, mode, desc, id } for cutover
--   keys:install()         -- opt-in: apply specs globally, originals restored by :dispose()
--   keys:attach(buf, view) -- tool-local maps (never Source); idempotent per buffer
--   keys:detach(buf)
--   keys:dispose()         -- removes owned maps (global + buffer), restores originals
--   Keys.display()         -- id -> displayed keys; pass to actions.new({ keys = ... })
--
-- Handler ownership (for .14): actions.lua registers the core ids (continue,
-- pause, terminate, step_*, run_to_cursor, breakpoint.toggle/clear). keys.lua
-- registers every other contract id (see M.ids) unless opts.register == false;
-- controls.lua registers nothing and only consumes the registry. Pass
-- opts.skip = { [id] = true } to let composition register a handler itself.
local api = vim.api
local types = require("rdbg.types")
local Actions = require("rdbg.actions")

local M = {}
local Keys = {}
Keys.__index = Keys

local tree_views = { "locals", "watch", "registers" }
local row_views = { "locals", "watch", "registers", "stack", "threads", "breakpoints" }

-- Global specs (normal mode unless noted). Modified F-keys also have the
-- xterm-style codes many terminals send without the kitty protocol
-- (S-F5 = F17, S-F11 = F23, C-F10 = F34) and a <leader>d alternative.
local global = {
  { "<F5>", "continue", "Debug: Start / Continue" },
  { "<S-F5>", "terminate", "Debug: Terminate" },
  { "<F17>", "terminate", "Debug: Terminate (S-F5)" },
  { "<F6>", "pause", "Debug: Pause" },
  { "<F9>", "breakpoint.toggle", "Debug: Toggle Breakpoint" },
  { "<F10>", "step_over", "Debug: Step Over" },
  { "<F11>", "step_into", "Debug: Step Into" },
  { "<S-F11>", "step_out", "Debug: Step Out" },
  { "<F23>", "step_out", "Debug: Step Out (S-F11)" },
  { "<C-F10>", "run_to_cursor", "Debug: Run to Cursor" },
  { "<F34>", "run_to_cursor", "Debug: Run to Cursor (C-F10)" },
  -- Existing LazyVim/dap-view leader workflows, now through the registry.
  { "<leader>du", "workspace.toggle", "Debug Workspace" },
  { "<leader>de", "evaluate", "Eval", { "n", "x" } },
  { "<leader>dr", "repl.toggle", "Toggle REPL" },
  { "<leader>dD", "breakpoint.clear", "Clear All Breakpoints" },
  { "<leader>dc", "continue", "Run/Continue" },
  { "<leader>dt", "terminate", "Terminate" },
  { "<leader>dR", "restart", "Restart" },
  { "<leader>db", "breakpoint.toggle", "Toggle Breakpoint" },
  { "<leader>dO", "step_over", "Step Over" },
  { "<leader>di", "step_into", "Step Into" },
  { "<leader>do", "step_out", "Step Out" },
  { "<leader>dC", "run_to_cursor", "Run to Cursor" },
  { "<leader>dJ", "goto_target", "Jump to Line (Set Next Statement)" },
  -- New: <leader>dp is LazyVim's profiler group (dpp/dph/dps), so not used.
  { "<leader>dm", "palette", "Debug Commands" },
  { "<leader>d.", "return_to_pc", "Return to Execution Point" },
  -- LazyVim dap.core dj/dk (dap.down/up), as inspected-frame selection: down
  -- moves toward the callee (stack top), up toward the caller. Never touches
  -- nvim-dap's current_frame or execution.
  { "<leader>dj", "frame.down", "Down" },
  { "<leader>dk", "frame.up", "Up" },
}

local common = {
  { "<Tab>", "view.next" },
  { "<S-Tab>", "view.prev" },
  { "q", "workspace.hide" },
  { "g?", "help" },
}
local tree = {
  { "<CR>", "row.open" },
  { "l", "row.expand" },
  { "h", "row.collapse" },
  { "s", "row.set" },
  { "m", "memory.inspect" },
  { "y", "row.yank" },
}
local local_keys = {
  assembly = {
    { "[a", "assembly.prev" }, { "]a", "assembly.next" },
    { "[s", "assembly.source.prev" }, { "]s", "assembly.source.next" },
  },
  locals = vim.list_extend(vim.deepcopy(tree), { { "B", "breakpoint.data" }, { "f", "locals.filter" } }),
  registers = tree,
  memory = {
    { "[m", "memory.previous" },
    { "]m", "memory.next" },
    { "a", "memory.goto" },
    { "f", "memory.format" },
    { "w", "memory.write" },
  },
  watch = vim.list_extend(vim.deepcopy(tree), {
    { "B", "breakpoint.data" },
    { "i", "watch.add" },
    { "e", "watch.edit" },
    { "d", "watch.delete" },
    { "f", "locals.filter" },
  }),
  stack = { { "<CR>", "row.open" }, { "l", "row.expand" }, { "y", "stack.yank" } },
  threads = { { "<CR>", "row.open" } },
  breakpoints = {
    { "<CR>", "row.open" },
    { "t", "breakpoint.enable" },
    { "d", "breakpoint.delete" },
    { "e", "breakpoint.edit" },
    { "X", "breakpoint.exception" },
    { "F", "breakpoint.function" },
  },
  output = {}, -- `i` added for the log buffer only; terminals keep native `i`
  repl = {},
}

M.ids = {
  "workspace.toggle",
  "workspace.hide",
}
for _, view in ipairs(types.views) do
  table.insert(M.ids, "view." .. view)
end
vim.list_extend(M.ids, {
  "view.next",
  "view.prev",
  "layout.move",
  "layout.zoom",
  "layout.reset",
  "palette",
  "help",
  "return_to_pc",
  "frame.up",
  "frame.down",
  "assembly.prev",
  "assembly.next",
  "assembly.source.prev",
  "assembly.source.next",
  "evaluate",
  "repl.toggle",
  "output.input",
  "row.open",
  "row.expand",
  "row.collapse",
  "row.set",
  "row.yank",
  "restart",
  "stack.yank",
  "locals.filter",
  "memory.inspect",
  "memory.previous",
  "memory.next",
  "memory.goto",
  "memory.format",
  "memory.write",
  "goto_target",
  "watch.add",
  "watch.edit",
  "watch.delete",
  "breakpoint.enable",
  "breakpoint.delete",
  "breakpoint.edit",
  "breakpoint.data",
  "breakpoint.exception",
  "breakpoint.function",
})

local labels = {
  source = "Source",
  assembly = "Assembly",
  locals = "Locals",
  watch = "Watch",
  registers = "Registers",
  memory = "Memory",
  stack = "Call Stack",
  threads = "Threads",
  breakpoints = "Breakpoints",
  output = "Output",
  repl = "REPL",
}

-- Keys bound to `view` buffers (mode, lhs, id), excluding navigation.
function M.tool_keys(view, terminal)
  if view == "source" or not local_keys[view] then
    return {}
  end
  local result = {}
  for _, k in ipairs(common) do
    table.insert(result, { "n", k[1], k[2] })
  end
  for _, k in ipairs(local_keys[view]) do
    table.insert(result, { "n", k[1], k[2] })
  end
  if view == "output" and not terminal then
    table.insert(result, { "n", "i", "output.input" })
  end
  return result
end

-- id -> keys for palette/footer display (global first, then tool-local).
function M.display()
  local result = {}
  local function add(id, lhs)
    result[id] = result[id] or {}
    if not vim.tbl_contains(result[id], lhs) then
      table.insert(result[id], lhs)
    end
  end
  for _, g in ipairs(global) do
    if g[1] ~= "<F17>" and g[1] ~= "<F23>" and g[1] ~= "<F34>" then -- terminal aliases
      add(g[2], g[1])
    end
  end
  for _, view in ipairs(types.views) do
    for _, k in ipairs(M.tool_keys(view, false)) do
      add(k[3], k[2])
    end
  end
  return result
end

local function raw(lhs)
  return api.nvim_replace_termcodes(lhs, true, true, true)
end

local function find(maps, lhs)
  local want = raw(lhs)
  for _, m in ipairs(maps) do
    if m.lhsraw == want or m.lhsrawalt == want then
      return m
    end
  end
end

function Keys:controls()
  local c = self.opts.controls
  if type(c) == "function" then
    c = c()
  end
  return c
end

function Keys:dispatch(id, target)
  if self.disposed then
    return false, "Debugger workspace closed"
  end
  local ok, reason = self.actions:dispatch(id, target)
  if not ok and reason then
    self.notify(reason, vim.log.levels.WARN)
  end
  return ok, reason
end

local function navigate_default(dir)
  local ok, nav = pcall(require, "config.navigate")
  if ok and type(nav.navigate) == "function" then
    nav.navigate(dir)
  else
    vim.cmd("wincmd " .. dir)
  end
end

local function focus(t)
  if t.win and api.nvim_win_is_valid(t.win) and api.nvim_get_current_win() ~= t.win then
    api.nvim_set_current_win(t.win)
  end
end

local function cexpr(t)
  if not t.win then
    return
  end
  return api.nvim_win_call(t.win, function()
    local view = vim.fn.winsaveview()
    api.nvim_win_set_cursor(0, { t.line, t.col })
    local text = vim.fn.expand("<cexpr>")
    vim.fn.winrestview(view)
    return text
  end)
end

local function show_result(lines, origin)
  if origin and api.nvim_win_is_valid(origin) and api.nvim_get_current_win() ~= origin then
    return -- never move focus or pop up elsewhere for a late reply
  end
  vim.lsp.util.open_floating_preview(lines, "", { border = require("config.popup").border(), focus_id = "rdbg_evaluate" })
end

function Keys:register()
  local actions, layout, keys = self.actions, self.layout, M.display()
  local skip = self.opts.skip or {}
  local function add(action)
    if skip[action.id] then
      return
    end
    action.keys = action.keys or keys[action.id] or {}
    actions:register(action)
  end
  local function panel(view)
    return self.panels[view]
  end

  add({
    id = "workspace.toggle",
    label = "Toggle debug workspace",
    hint = "toggle",
    run = function()
      -- layout.tab: the debug tabpage (nil while hidden).
      local here = layout.tab and layout.tab == api.nvim_get_current_tabpage()
      if layout:visible() and (here or layout:active()) then
        layout:hide()
      else
        layout:show()
      end
    end,
  })
  add({
    id = "workspace.hide",
    label = "Hide debug workspace",
    hint = "hide",
    enabled = function()
      return layout:visible(), "Workspace is hidden"
    end,
    run = function()
      layout:hide()
    end,
  })
  for _, view in ipairs(types.views) do
    add({
      id = "view." .. view,
      label = "Show " .. labels[view],
      hint = view,
      inactive = true,
      run = function()
        layout:show_view(view)
      end,
    })
  end
  for _, pair in ipairs({ { "view.next", 1 }, { "view.prev", -1 } }) do
    local id, delta = pair[1], pair[2]
    add({
      id = id,
      label = delta > 0 and "Next view in pane" or "Previous view in pane",
      hint = delta > 0 and "next" or "prev",
      needs = "view",
      enabled = function(_, t)
        if #layout:views(layout:pane(t.view)) < 2 then
          return false, "No other view in this pane; use the command palette"
        end
        return true
      end,
      run = function(_, t)
        focus(t)
        layout:cycle(delta)
      end,
    })
  end
  add({
    id = "layout.move",
    label = "Move view to pane",
    hint = "move",
    needs = "view",
    enabled = function(_, t)
      if not t.pane then
        -- The palette must enable this action before it can ask for a destination.
        return #layout:panes() > 1, "No other pane is visible"
      end
      if not vim.tbl_contains(layout:panes(), t.pane) then
        return false, "Pane is not visible: " .. tostring(t.pane)
      end
      return true
    end,
    run = function(_, t)
      if not t.pane then
        return false, "Choose a destination pane in the command palette"
      end
      layout:move(t.view, t.pane)
    end,
  })
  add({
    id = "layout.zoom",
    label = "Zoom / restore pane",
    hint = "zoom",
    needs = "view",
    run = function(_, t)
      focus(t)
      layout:zoom()
    end,
  })
  add({
    id = "layout.reset",
    label = "Reset layout",
    hint = "reset",
    enabled = function()
      return layout:visible(), "Workspace is hidden"
    end,
    run = function()
      layout:reset()
    end,
  })
  for _, id in ipairs({ "palette", "help" }) do
    local method = id
    add({
      id = id,
      label = id == "palette" and "Debug commands" or "Keys for this view",
      hint = id == "palette" and "commands" or "help",
      enabled = function()
        local c = self:controls()
        return c ~= nil and type(c[method]) == "function", "Commands are unavailable"
      end,
      run = function()
        local c = self:controls()
        return c[method](c)
      end,
    })
  end
  add({
    id = "return_to_pc",
    label = "Return to execution point",
    hint = "to PC",
    enabled = function(ctx)
      if ctx.phase ~= "paused" or not ctx.stopped_frame then
        return false, "No stopped frame"
      end
      return true
    end,
    run = function()
      if self.opts.sync then
        return self.opts.sync:return_to_pc()
      end
      return self.session:return_to_pc() ~= false, "No stopped frame"
    end,
  })
  -- Inspected frame list for the selected thread: the session's native stack
  -- plus frames the Call Stack panel paged in for that same stack.
  local function frames_of(ctx)
    local native = self.session.stacks and self.session.stacks[ctx.thread_id]
    if not native or not native[1] then
      return
    end
    local p = panel("stack")
    local page = p and p.pages and p.pages[ctx.thread_id]
    if page and page.native == native and page.offset == #native and page.extra and page.extra[1] then
      return vim.list_extend(vim.list_extend({}, native), page.extra)
    end
    return native
  end
  local function neighbour(ctx, delta)
    if ctx.phase ~= "paused" or not ctx.session then
      return nil, "No stopped frame"
    end
    local thread = ctx.session.threads and ctx.session.threads[ctx.thread_id]
    if not thread or not thread.stopped then
      return nil, "Thread is not stopped"
    end
    local frames = frames_of(ctx)
    if not frames or not ctx.frame then
      return nil, "Waiting for stack"
    end
    for i, f in ipairs(frames) do
      if f.id == ctx.frame.id then
        local frame = frames[i + delta]
        if not frame then
          return nil, delta > 0 and "Already at outermost frame" or "Already at innermost frame"
        end
        return frame
      end
    end
    return nil, "Frame is no longer available"
  end
  for _, pair in ipairs({ { "frame.up", 1 }, { "frame.down", -1 } }) do
    local id, delta = pair[1], pair[2]
    add({
      id = id,
      label = delta > 0 and "Inspect caller frame" or "Inspect callee frame",
      hint = delta > 0 and "up" or "down",
      enabled = function(ctx)
        local frame, reason = neighbour(ctx, delta)
        return frame ~= nil, reason
      end,
      run = function(ctx)
        local frame, reason = neighbour(ctx, delta)
        if not frame then
          return false, reason
        end
        return self.session:select_frame(ctx.thread_id, frame) ~= false, "Frame is no longer available"
      end,
    })
  end
  for _, pair in ipairs({ { "assembly.prev", -1 }, { "assembly.next", 1 } }) do
    local id, direction = pair[1], pair[2]
    add({
      id = id,
      label = direction < 0 and "Load previous instructions" or "Load next instructions",
      needs = "view",
      enabled = function(ctx, t)
        if t.view ~= "assembly" or not t.panel or not t.panel.can_page then
          return false, "Focus Assembly to load instructions"
        end
        return t.panel:can_page(ctx)
      end,
      run = function(ctx, t)
        return t.panel:page(ctx, direction)
      end,
    })
  end
  for _, pair in ipairs({ { "prev", -1 }, { "next", 1 } }) do
    local name, direction = pair[1], pair[2]
    add({
      id = "assembly.source." .. name,
      label = direction < 0 and "Jump to previous source run" or "Jump to next source run",
      needs = "view",
      enabled = function(ctx, t)
        if t.view ~= "assembly" or not t.panel or not t.panel.source_run then
          return false, "Focus Assembly to jump between source runs"
        end
        local line, reason = t.panel:source_run(ctx, t.line, direction)
        return line ~= nil, reason
      end,
      run = function(ctx, t)
        local line = t.panel:source_run(ctx, t.line, direction)
        api.nvim_win_set_cursor(t.win, { line, 0 })
      end,
    })
  end
  add({
    id = "evaluate",
    label = "Evaluate expression",
    hint = "eval",
    enabled = function(ctx)
      if not ctx.session or ctx.phase ~= "paused" then
        return false, "Pause to evaluate"
      end
      if not ctx.frame then
        return false, "Select a frame first"
      end
      return true
    end,
    run = function(ctx, t)
      local data = t.row and t.row.data or {}
      local expr = self.expression or data.evaluateName or data.expression
      if not expr and (t.source or not t.view or t.view == "source" or t.view == "assembly") then
        expr = cexpr(t)
      end
      expr = expr and vim.trim(expr)
      if not expr or expr == "" then
        return false, "No expression under cursor"
      end
      local origin = api.nvim_get_current_win()
      self.session:request(
        ctx,
        "evaluate",
        { expression = expr, frameId = ctx.frame.id, context = "hover" },
        function(err, body)
          if self.disposed then
            return
          end
          local lines
          if err then
            lines = { expr .. ": " .. (err.message or "evaluation failed") }
          else
            lines = vim.split(body.result or "", "\n", { plain = true })
            lines[1] = expr .. " = " .. lines[1]
            if body.type and body.type ~= "" then
              table.insert(lines, ": " .. body.type)
            end
          end
          show_result(lines, origin)
        end
      )
    end,
  })
  add({
    id = "repl.toggle",
    label = "Toggle REPL",
    hint = "repl",
    run = function()
      return (self.opts.repl_toggle or require("rdbg.output").toggle)(layout)
    end,
  })
  add({
    id = "output.input",
    label = "Type into program",
    hint = "input",
    enabled = function()
      local p = panel("output")
      return p ~= nil and type(p.input) == "function", "Program output is unavailable"
    end,
    run = function()
      return panel("output"):input()
    end,
  })
  local function row(id, label, hint, views, method, enabled)
    add(Actions.row_action({ id = id, label = label, hint = hint, views = views, method = method, enabled = enabled }))
  end
  row("row.open", "Open / inspect row", "open", row_views, "open")
  row("row.expand", "Expand", "expand", { "locals", "watch", "registers", "stack" }, "expand", function(_, t)
    if not t.row.expandable or (t.row.expanded and t.view ~= "stack") then
      return false, "Nothing to expand"
    end
    return true
  end)
  row("row.collapse", "Collapse / parent", "collapse", tree_views, "collapse")
  row("row.set", "Set value", "set", tree_views, "set", function(_, t)
    if type(t.panel.can_set) == "function" then
      return t.panel:can_set(t.row)
    end
    return true
  end)
  row("row.yank", "Copy value", "copy", tree_views, "yank")
  add({
    id = "restart",
    label = "Restart session",
    hint = "restart",
    enabled = function(ctx)
      if not ctx.session or ctx.session.closed or ctx.phase == "idle" or ctx.phase == "disconnected" then
        return false, "No active debug session"
      end
      if ctx.capabilities and ctx.capabilities.supportsRestartRequest == false then
        return false, "Adapter does not support restart"
      end
      return true
    end,
    run = function()
      local ok, dap = pcall(require, "dap")
      if not ok or type(dap.restart) ~= "function" then
        return false, "Adapter restart is unavailable"
      end
      dap.restart()
    end,
  })
  add({
    id = "stack.yank",
    label = "Copy stack trace",
    hint = "copy stack",
    enabled = function(ctx)
      local p = panel("stack")
      if not p or type(p.yank) ~= "function" then
        return false, "Call Stack is unavailable"
      end
      if ctx.phase ~= "paused" or not ctx.thread_id then
        return false, "Pause before copying stack trace"
      end
      return true
    end,
    run = function()
      return panel("stack"):yank()
    end,
  })
  add({
    id = "locals.filter",
    label = "Filter variables",
    hint = "filter",
    enabled = function(_, t)
      local p = t.panel
      if not p or type(p.set_filter) ~= "function" then
        return false, "Filter is only available in Locals and Watch"
      end
      return true
    end,
    run = function(_, t)
      local p = t.panel
      vim.ui.input({ prompt = "Filter (empty clears): ", default = p.filter or "" }, function(text)
        if text == nil or self.disposed then
          return
        end
        p:set_filter(text)
      end)
    end,
  })
  add({
    id = "memory.inspect",
    label = "Inspect memory",
    hint = "memory",
    needs = "row",
    enabled = function(ctx, t)
      if not panel("memory") or not t.panel or not t.panel.can_inspect_memory then
        return false, "Select a variable or register"
      end
      local ok, reason = panel("memory"):supported(ctx)
      if not ok then
        return false, reason
      end
      return t.panel:can_inspect_memory(t.row)
    end,
    run = function(ctx, t)
      -- Remembered and re-evaluated on every stop, like a Watch.
      local data, name = t.row.data, t.row.node and t.row.node.name
      local expr = data.expression or (t.view == "registers" and name and "$" .. name:gsub("^%$", "") or name)
      panel("memory"):inspect(ctx, data.memoryReference, 0, expr)
      layout:show_view("memory")
    end,
  })
  add({
    id = "memory.goto",
    label = "Go to memory address or expression",
    hint = "address",
    enabled = function(ctx)
      if not panel("memory") then
        return false, "Memory is unavailable"
      end
      return panel("memory"):supported(ctx)
    end,
    run = function(_, t)
      local p = panel("memory")
      local default = t and t.view == "memory" and p.expr or ""
      vim.ui.input({ prompt = "Address or expression (0x…, &var, $sp): ", default = default }, function(text)
        if text == nil or self.disposed then
          return
        end
        local ok, reason = p:go(self.session:context(), text)
        if not ok then
          self.notify(reason, vim.log.levels.WARN)
          return
        end
        layout:show_view("memory")
      end)
    end,
  })
  add({
    id = "memory.format",
    label = "Cycle memory display format",
    hint = "format",
    needs = "view",
    enabled = function(_, t)
      if t.view ~= "memory" or not t.panel or not t.panel.cycle_format then
        return false, "Focus Memory first"
      end
      return true
    end,
    run = function(_, t)
      return t.panel:cycle_format()
    end,
  })
  for _, page in ipairs({ { "previous", -1 }, { "next", 1 } }) do
    local name, delta = page[1], page[2]
    add({
      id = "memory." .. name,
      label = "Read " .. name .. " memory page",
      hint = name,
      needs = "view",
      enabled = function(ctx, t)
        if t.view ~= "memory" or not t.panel then
          return false, "Focus Memory first"
        end
        return t.panel:can_page(ctx, delta)
      end,
      run = function(ctx, t)
        t.panel:page(ctx, delta)
      end,
    })
  end
  add({
    id = "watch.add",
    label = "Add watch",
    hint = "add",
    needs = "view",
    enabled = function(_, t)
      if t.view ~= "watch" or not t.panel or type(t.panel.add) ~= "function" then
        return false, "Focus Watch to add an expression"
      end
      return true
    end,
    run = function(_, t)
      return t.panel:add()
    end,
  })
  row("watch.edit", "Edit watch", "edit", { "watch" }, "edit")
  row("watch.delete", "Delete watch", "delete", { "watch" }, "delete")
  row("breakpoint.enable", "Enable / disable breakpoint", "toggle", { "breakpoints" }, "enable")
  row("breakpoint.delete", "Delete breakpoint", "delete", { "breakpoints" }, "delete")
  -- Source line (Source view or any file window) or a source Breakpoints row.
  add({
    id = "breakpoint.edit",
    label = "Edit breakpoint condition / hit count / log message",
    hint = "edit",
    enabled = function(ctx, t)
      local p = panel("breakpoints")
      if not p or type(p.edit) ~= "function" then
        return false, "Breakpoints are unavailable"
      end
      if t.view == "breakpoints" then
        if not t.row then
          return false, "No row at cursor"
        end
        if not t.row.location then
          return false, "Only source breakpoints have editable settings"
        end
      elseif not t.source then
        return false, "Place the cursor on a source line or breakpoint row"
      end
      local fields, reason = p:editable_fields(ctx)
      return fields ~= nil, reason
    end,
    run = function(_, t)
      local p = panel("breakpoints")
      if t.view == "breakpoints" then
        return p:edit(t.row)
      end
      return p:edit_source(t.source.buf, t.source.line)
    end,
  })
  -- Variables asks dataBreakpointInfo; Breakpoints owns setDataBreakpoints.
  local data = Actions.row_action({
    id = "breakpoint.data",
    label = "Add data breakpoint",
    hint = "watchpoint",
    views = { "locals", "watch" },
    method = "watchpoint",
    enabled = function(_, t)
      local bp = panel("breakpoints")
      if not bp or type(bp.add_data) ~= "function" then
        return false, "Breakpoints are unavailable"
      end
      if type(t.panel.can_watch) ~= "function" then
        return false, "Data breakpoints are not available in this view"
      end
      return t.panel:can_watch(t.row)
    end,
  })
  data.run = function(_, t)
    return t.panel:watchpoint(t.row, function(spec)
      local bp = panel("breakpoints")
      if not bp then
        return false, "Breakpoints are unavailable"
      end
      return bp:add_data(spec)
    end)
  end
  add(data)
  add({
    id = "memory.write",
    label = "Write memory bytes",
    hint = "write",
    enabled = function(ctx)
      local p = panel("memory")
      if not p or type(p.write) ~= "function" then
        return false, "Memory is unavailable"
      end
      if ctx.phase ~= "paused" or not ctx.session or ctx.session.closed then
        return false, "Pause before writing memory"
      end
      if not (ctx.capabilities and ctx.capabilities.supportsWriteMemoryRequest) then
        return false, "Adapter does not support memory writes"
      end
      if not p.ref then
        return false, "Inspect a memory region first"
      end
      return true
    end,
    run = function(_, t)
      local p = panel("memory")
      local row_offset = t.row and t.row.data and t.row.data.offset or 0
      vim.ui.input({ prompt = ("Write hex bytes at +0x%x: "):format(row_offset) }, function(text)
        if text == nil or self.disposed then
          return
        end
        local ok, reason = p:write(self.session:context(), row_offset, text)
        if not ok then
          self.notify(reason, vim.log.levels.WARN)
        end
      end)
    end,
  })
  add({
    id = "goto_target",
    label = "Jump to line (set next statement)",
    hint = "jump pc",
    enabled = function(ctx, t)
      if ctx.phase ~= "paused" or not ctx.session or ctx.session.closed or not ctx.thread_id then
        return false, "Pause before jumping to a line"
      end
      if not (ctx.capabilities and ctx.capabilities.supportsGotoTargetsRequest) then
        return false, "Adapter does not support jump to line"
      end
      if not t.source then
        return false, "Place the cursor on a source line"
      end
      return true
    end,
    run = function(ctx, t)
      self.session:request(ctx, "gotoTargets", {
        source = { path = t.source.path },
        line = t.source.line,
      }, function(err, body)
        if err or not body or not body.targets or #body.targets == 0 then
          self.notify("Cannot jump to line: " .. (err and err.message or "no target"), vim.log.levels.WARN)
          return
        end
        local function jump(target)
          if not target or self.disposed then
            return
          end
          local cur = self.session:context()
          self.session:request(cur, "goto", { threadId = cur.thread_id, targetId = target.id }, function(gerr)
            if gerr then
              self.notify("Jump failed: " .. (gerr.message or "error"), vim.log.levels.WARN)
            end
          end)
        end
        if #body.targets == 1 then
          jump(body.targets[1])
        else
          vim.ui.select(body.targets, {
            prompt = "Jump to target",
            format_item = function(item)
              return item.label or ("line " .. tostring(item.line))
            end,
          }, jump)
        end
      end)
    end,
  })
  add({
    id = "breakpoint.exception",
    label = "Toggle exception breakpoint filter",
    hint = "exceptions",
    enabled = function()
      local bp = panel("breakpoints")
      if not bp or type(bp.exception_filters) ~= "function" then
        return false, "Breakpoints are unavailable"
      end
      local filters, reason = bp:exception_filters()
      return filters ~= nil, reason
    end,
    run = function()
      return panel("breakpoints"):toggle_exception_filter()
    end,
  })
  add({
    id = "breakpoint.function",
    label = "Add function breakpoint",
    hint = "fn break",
    enabled = function(ctx)
      local bp = panel("breakpoints")
      if not bp or type(bp.add_function_breakpoint) ~= "function" then
        return false, "Breakpoints are unavailable"
      end
      if not ctx.session or ctx.session.closed then
        return false, "Start a debug session first"
      end
      if not (ctx.capabilities and ctx.capabilities.supportsFunctionBreakpoints) then
        return false, "Adapter does not support function breakpoints"
      end
      return true
    end,
    run = function()
      local bp = panel("breakpoints")
      vim.ui.input({ prompt = "Function name: " }, function(text)
        if text == nil or self.disposed then
          return
        end
        local ok, reason = bp:add_function_breakpoint(text)
        if not ok then
          self.notify(reason, vim.log.levels.WARN)
        end
      end)
    end,
  })
end

function Keys:_rhs(id, mode)
  return function()
    if mode == "x" then
      -- Capture the selection, leave Visual mode, then evaluate it.
      local mode_now = vim.fn.mode()
      local text = vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode_now })
      api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
      self.expression = table.concat(text, "\n")
      local ok, a, b = pcall(self.dispatch, self, id)
      self.expression = nil
      if not ok then
        error(a, 0)
      end
      return a, b
    end
    return self:dispatch(id)
  end
end

function Keys:specs()
  local result = {}
  local disable = self.opts.disable or {}
  for _, g in ipairs(global) do
    if not disable[g[1]] then
      for _, mode in ipairs(g[4] or { "n" }) do
        table.insert(result, { g[1], self:_rhs(g[2], mode), mode = mode, desc = g[3], id = g[2] })
      end
    end
  end
  return result
end

-- Apply specs globally. Originals are restored by :dispose(). Idempotent.
function Keys:install()
  if self.installed or self.disposed then
    return
  end
  self.installed = {}
  for _, spec in ipairs(self:specs()) do
    local old = find(api.nvim_get_keymap(spec.mode), spec[1])
    vim.keymap.set(spec.mode, spec[1], spec[2], { desc = spec.desc, silent = true })
    table.insert(self.installed, { mode = spec.mode, lhs = spec[1], rhs = spec[2], old = old })
  end
end

local function owned(maps, entry)
  local current = find(maps, entry.lhs)
  return current and current.callback == entry.rhs
end

function Keys:_uninstall()
  for i = #(self.installed or {}), 1, -1 do
    local e = self.installed[i]
    if owned(api.nvim_get_keymap(e.mode), e) then
      vim.keymap.del(e.mode, e.lhs)
      if e.old then
        vim.fn.mapset(e.mode, false, e.old)
      end
    end
  end
  self.installed = nil
end

local function stop_then(fn)
  return function()
    vim.cmd.stopinsert()
    vim.schedule(fn)
  end
end

-- Tool-local mappings for a debug buffer. Source buffers are never mapped.
function Keys:attach(buf, view)
  if self.disposed or view == "source" or not local_keys[view] or not api.nvim_buf_is_valid(buf) then
    return false
  end
  local terminal = vim.bo[buf].buftype == "terminal"
  local current = self.attached[buf]
  if current and current.view == view and current.terminal == terminal then
    return true
  end
  if current then
    self:detach(buf)
  end
  local maps = {}
  for _, k in ipairs(M.tool_keys(view, terminal)) do
    table.insert(maps, { mode = k[1], lhs = k[2], rhs = self:_rhs(k[3], "n"), desc = k[3] })
  end
  for _, dir in ipairs({ "h", "j", "k", "l" }) do
    local move = function()
      self.navigate(dir)
    end
    local lhs = "<C-" .. dir .. ">"
    table.insert(maps, { mode = "n", lhs = lhs, rhs = move, desc = "Go to window" })
    if view == "repl" then
      table.insert(maps, { mode = "i", lhs = lhs, rhs = stop_then(move), desc = "Go to window" })
    end
    if terminal then
      table.insert(maps, { mode = "t", lhs = lhs, rhs = stop_then(move), desc = "Go to window" })
    end
  end
  for _, m in ipairs(maps) do
    m.old = find(api.nvim_buf_get_keymap(buf, m.mode), m.lhs)
    vim.keymap.set(m.mode, m.lhs, m.rhs, { buffer = buf, nowait = true, silent = true, desc = "rdbg: " .. m.desc })
  end
  self.attached[buf] = { view = view, terminal = terminal, maps = maps }
  return true
end

function Keys:detach(buf)
  local entry = self.attached[buf]
  self.attached[buf] = nil
  if not entry or not api.nvim_buf_is_valid(buf) then
    return
  end
  for i = #entry.maps, 1, -1 do
    local m = entry.maps[i]
    if owned(api.nvim_buf_get_keymap(buf, m.mode), m) then
      vim.keymap.del(m.mode, m.lhs, { buffer = buf })
      if m.old then
        api.nvim_buf_call(buf, function()
          vim.fn.mapset(m.mode, false, m.old)
        end)
      end
    end
  end
end

-- Attach every visible tool view's current buffer (call after layout changes).
function Keys:reconcile()
  for _, view in ipairs(types.views) do
    local win = self.layout:win(view)
    if win then
      self:attach(api.nvim_win_get_buf(win), view)
    end
  end
end

function Keys:dispose()
  if self.disposed then
    return
  end
  for buf in pairs(self.attached) do
    self:detach(buf)
  end
  self:_uninstall()
  self.disposed = true
end

function M.new(opts)
  local self = setmetatable({
    opts = opts,
    actions = assert(opts.actions, "actions required"),
    layout = assert(opts.layout, "layout required"),
    session = opts.session,
    panels = opts.panels or {},
    navigate = opts.navigate or navigate_default,
    notify = opts.notify or function(msg, level)
      vim.notify(msg, level, { title = "Debugger" })
    end,
    attached = {},
  }, Keys)
  if opts.register ~= false then
    self:register()
  end
  return self
end

return M
