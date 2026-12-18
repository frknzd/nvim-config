local H = dofile("tests/rdbg/helpers.lua")
local api = vim.api

H.run(function()
  local Controls = H.load("rdbg.controls")
  local Layout = require("rdbg.layout")
  local Session = require("rdbg.session")
  local Tree = require("rdbg.table")
  local Stack = require("rdbg.stack")
  local views = require("rdbg.types").views

  local orig_mouse = vim.o.mouse
  local orig_laststatus = vim.o.laststatus
  local orig_statusline = vim.go.statusline
  local orig_showtabline = vim.o.showtabline

  vim.o.columns, vim.o.lines = 200, 50
  local origin_win = api.nvim_get_current_win()
  local orig_win_stl = vim.wo[origin_win][0].statusline

  -- Real session + fake DAP for stack & context
  local fake = H.fake()
  local mix = H.mix()
  local session = Session.new({ dap = fake.dap })
  local s = fake:session()
  s.capabilities = { supportsSteppingGranularity = false }
  s.threads = {
    [7] = { id = 7, name = "main", stopped = true },
    [8] = { id = 8, name = "worker", stopped = false },
  }
  fake.dap.set_session(s)
  fake:event(s, "stopped", mix.stopped)
  fake:deliver()
  -- Populate stack cache via fake stackTrace response
  fake:expect("stackTrace", { threadId = 7, startFrame = 0, levels = 20 })
  s:request("stackTrace", { threadId = 7, startFrame = 0, levels = 20 })
  fake:reply(1, mix.stackTrace)
  fake:deliver()

  local layout = Layout.new()
  layout:update(session:context(), "session")
  assert(layout:visible(), "layout should open")

  -- Build real panels: Tree-backed locals panel, real Stack panel, and dummy source/output buffers
  local source_buf = api.nvim_create_buf(true, false)
  api.nvim_buf_set_lines(source_buf, 0, -1, false, { "fn main() {", "  let x = 42;", "}" })
  local output_buf = api.nvim_create_buf(false, true)
  local repl_buf = api.nvim_create_buf(false, true)
  local watch_buf = api.nvim_create_buf(false, true)
  local asm_buf = api.nvim_create_buf(false, true)

  local tree = Tree.new({ id = "locals" })
  local nodes = {}
  for i = 1, 30 do
    table.insert(nodes, {
      name = "var_" .. i,
      value = "val_" .. i .. "_long_payload",
      type = "i32",
      expandable = (i == 2 or i == 25),
      children = (i == 2 or i == 25) and {
        { name = "child_a", value = "100", type = "u8" },
        { name = "child_b", value = "200", type = "u8" },
      } or nil,
    })
  end

  local locals_panel = {
    id = "locals",
    tree = tree,
    row = function(self, line)
      return self.tree:row(line)
    end,
    render = function(self, win, ctx)
      self.tree:render(win, nodes, ctx)
    end,
    dispose = function(self)
      self.tree:dispose()
    end,
  }

  local stack_panel = Stack.new({
    id = "stack",
    session = session,
    layout = layout,
    refresh = function()
      local w = layout:win("stack")
      if w then
        stack_panel:attach(w)
        stack_panel:render(session:context())
      end
    end,
  })

  local panels = {
    locals = locals_panel,
    stack = stack_panel,
  }

  local function bind_buffers()
    local map = {
      source = source_buf,
      assembly = asm_buf,
      watch = watch_buf,
      output = output_buf,
      repl = repl_buf,
    }
    for view, buf in pairs(map) do
      local w = layout:win(view)
      if w and api.nvim_win_get_buf(w) ~= buf then
        api.nvim_win_set_buf(w, buf)
      end
    end
    local lw = layout:win("locals")
    if lw then
      locals_panel:render(lw, session:context())
    end
    local sw = layout:win("stack")
    if sw then
      stack_panel:attach(sw)
      stack_panel:render(session:context())
    end
  end
  local unsub_bind = layout:subscribe(bind_buffers)
  bind_buffers()

  -- Shared action registry matching CONTRACT.md (.13)
  local dispatched = {}
  local actions_list = {}
  local actions_by_id = {}
  local actions = { session = session }

  function actions:register(action)
    assert(not actions_by_id[action.id], "duplicate action: " .. action.id)
    actions_by_id[action.id] = action
    table.insert(actions_list, action)
  end

  function actions:list()
    return actions_list
  end

  function actions:dispatch(id, target)
    local action = actions_by_id[id]
    if not action then
      return false, "Unknown action: " .. tostring(id)
    end
    local ctx = session:context()
    target = target or {}
    if not target.view then
      local w = target.win or api.nvim_get_current_win()
      target = vim.tbl_extend("keep", target, { view = layout:view(w), win = w })
    end
    if not target.row and target.view and panels[target.view] and target.win and api.nvim_win_is_valid(target.win) then
      target.row = panels[target.view]:row(api.nvim_win_get_cursor(target.win)[1])
    end
    local ok, reason = true, nil
    if action.enabled then
      ok, reason = action.enabled(ctx, target)
    end
    if not ok then
      return false, reason or "Disabled"
    end
    table.insert(
      dispatched,
      { id = id, view = target.view, win = target.win, row_id = target.row and target.row.id, pane = target.pane }
    )
    action.run(ctx, target)
    return true
  end

  -- Register standard actions per CONTRACT.md
  actions:register({
    id = "row.expand",
    label = "Expand node",
    hint = "expand",
    keys = { "l" },
    enabled = function(_, target)
      if not target.row or not target.row.expandable then
        return false, "Row is not expandable"
      end
      if target.row.expanded then
        return false, "Already expanded"
      end
      return true
    end,
    run = function(_, target)
      tree:expand(target.row)
    end,
  })
  actions:register({
    id = "row.collapse",
    label = "Collapse node",
    hint = "collapse",
    keys = { "h" },
    enabled = function(_, target)
      if not target.row or (not target.row.expanded and not target.row.parent_id) then
        return false, "Cannot collapse"
      end
      return true
    end,
    run = function(_, target)
      tree:collapse(target.row)
    end,
  })
  actions:register({
    id = "row.open",
    label = "Inspect or select row",
    hint = "open",
    keys = { "<CR>" },
    enabled = function(_, target)
      if not target.row then
        return false, "No row selected"
      end
      return true
    end,
    run = function(_, target)
      if target.view == "locals" then
        tree:open(target.row)
      elseif target.view == "stack" then
        stack_panel:open(target.row)
      end
    end,
  })
  actions:register({
    id = "step_over",
    label = "Step over / instruction",
    hint = "over",
    keys = { "<F10>" },
    enabled = function(ctx, target)
      if ctx.phase ~= "paused" then
        return false, "Not paused"
      end
      if target.view == "assembly" and not ctx.capabilities.supportsSteppingGranularity then
        return false, "Adapter does not support instruction stepping"
      end
      return true
    end,
    run = function() end,
  })
  actions:register({
    id = "return_to_pc",
    label = "Return to PC",
    hint = "PC",
    keys = { "<leader>dP" },
    enabled = function(ctx)
      if ctx.phase ~= "paused" then
        return false, "Not paused"
      end
      return true
    end,
    run = function()
      session:return_to_pc()
    end,
  })
  actions:register({
    id = "layout.move",
    label = "Move view to pane",
    hint = "move",
    keys = {},
    enabled = function(_, target)
      if not target.view then
        return false, "Focus a debug pane first"
      end
      if #layout:panes() < 2 then
        return false, "No other destination pane"
      end
      return true
    end,
    run = function(_, target)
      layout:move(target.view, target.pane)
    end,
  })
  actions:register({
    id = "layout.zoom",
    label = "Zoom / restore pane",
    hint = "zoom",
    keys = { "<leader>dz" },
    enabled = function(_, target)
      return target.view ~= nil, "Focus a debug pane first"
    end,
    run = function()
      layout:zoom()
    end,
  })
  actions:register({
    id = "layout.reset",
    label = "Reset layout",
    hint = "reset",
    keys = {},
    enabled = function()
      return layout:visible(), "Workspace is hidden"
    end,
    run = function()
      layout:reset()
    end,
  })
  actions:register({
    id = "workspace.hide",
    label = "Hide workspace",
    hint = "hide",
    keys = { "q" },
    enabled = function()
      return layout:visible(), "Already hidden"
    end,
    run = function()
      layout:hide()
    end,
  })
  actions:register({
    id = "palette",
    label = "Debug command palette",
    hint = "palette",
    keys = { "<leader>dp" },
    enabled = function()
      return true
    end,
    run = function() end,
  })
  actions:register({
    id = "help",
    label = "Local pane help",
    hint = "help",
    keys = { "g?" },
    enabled = function(_, target)
      return target.view ~= nil and target.view ~= "source", "Tool panes only"
    end,
    run = function() end,
  })
  -- Action with adversarial user text to verify escaping in footer, help, palette, and statusline
  actions:register({
    id = "custom.escaped",
    label = "Inspect %{oops}\n100% [val]",
    hint = "%{boom}\t100%",
    keys = { "Z" },
    enabled = function()
      return false, "Bad %{expr}\nline2 100%"
    end,
    run = function() end,
  })
  actions:register({
    id = "memory.inspect",
    label = "Safe %{ok}\n100%",
    hint = "%{ok}\n100%",
    keys = { "Y" },
    enabled = function()
      return true
    end,
    run = function() end,
  })
  for _, v in ipairs(views) do
    actions:register({
      id = "view." .. v,
      label = "Show " .. v,
      keys = {},
      enabled = function()
        return true
      end,
      run = function()
        layout:show_view(v)
      end,
    })
  end

  local controls = Controls.new({
    actions = actions,
    layout = layout,
    panels = panels,
    session = session,
  })

  -- Verify global settings were NOT modified
  H.eq(orig_mouse, vim.o.mouse, "global mouse untouched")
  H.eq(orig_laststatus, vim.o.laststatus, "global laststatus untouched")
  H.eq(orig_statusline, vim.go.statusline, "global statusline untouched")
  H.eq(orig_showtabline, vim.o.showtabline, "global showtabline untouched")
  H.eq(orig_win_stl, vim.wo[origin_win][0].statusline, "non-debug editing window statusline untouched")

  -- Verify no global Ctrl-P mapping was created
  H.eq("", vim.fn.maparg("<C-p>", "n"), "no global normal C-p")
  H.eq("", vim.fn.maparg("<C-p>", "i"), "no global insert C-p")

  -- Verify buffer-local mouse maps only on tool buffers, never on source/output/repl
  assert(vim.fn.maparg("<LeftMouse>", "n", false, true) ~= nil)
  local function has_buf_mouse(buf)
    local maps = {}
    for _, m in ipairs(api.nvim_buf_get_keymap(buf, "n")) do
      maps[m.lhs] = true
    end
    for _, key in ipairs({ "<LeftMouse>", "<LeftRelease>", "<2-LeftMouse>", "<2-LeftRelease>" }) do
      H.eq(maps["<LeftMouse>"], maps[key], "mouse map lifecycle: " .. key)
    end
    return maps["<LeftMouse>"]
  end
  assert(has_buf_mouse(tree.buf), "locals scratch buffer should have mouse handler")
  assert(has_buf_mouse(stack_panel.buf), "stack scratch buffer should have mouse handler")
  assert(not has_buf_mouse(source_buf), "source buffer must not get mouse override")
  assert(not has_buf_mouse(output_buf), "output buffer must not get mouse override")
  assert(not has_buf_mouse(repl_buf), "repl buffer must not get mouse override")

  -- 1. Single focused-pane footer & narrow footer prioritization & escaped statusline
  layout:show_view("locals")
  local locals_win = layout:win("locals")
  local stack_win = layout:win("stack")
  local source_win = layout:win("source")
  api.nvim_win_set_cursor(locals_win, { 3, 0 }) -- var_2 (expandable)
  controls:_sync()

  -- Only active debug pane has non-empty statusline
  assert(vim.wo[locals_win][0].statusline ~= "", "focused pane has footer")
  H.eq("", vim.wo[stack_win][0].statusline, "inactive stack pane has no footer")
  H.eq("", vim.wo[source_win][0].statusline, "inactive source pane has no footer")

  -- Evaluate statusline to ensure %{ok} and 100% are escaped and not executed
  local eval_stl = api.nvim_eval_statusline(vim.wo[locals_win][0].statusline, { winid = locals_win }).str
  assert(eval_stl:find("l expand", 1, true), "locals footer prioritizes expand")
  assert(not eval_stl:find("\n", 1, true), "no raw newline in statusline")
  -- Check wide footer contains escaped %{ok} 100% literally when evaluated
  local wide_footer = controls:footer(240)
  assert(wide_footer:find("l expand", 1, true), "wide footer has local action")
  assert(vim.endswith(wide_footer, "g? more"), wide_footer)
  H.eq(6, #vim.split(wide_footer, " · ", { plain = true }), "five hints plus help")
  assert(wide_footer:find("Y %{ok} 100%", 1, true), "escaped user text sanitized cleanly")
  assert(not wide_footer:find("\n", 1, true), "footer strips newlines")
  local escaped_eval = api.nvim_eval_statusline((wide_footer:gsub("%%", "%%%%")), { winid = locals_win }).str
  assert(escaped_eval:find("%{ok} 100%", 1, true), "statusline evaluates escaped user text literally")

  -- Narrow footer drops lower-priority hints before clipping content
  local narrow_20 = controls:footer(20)
  assert(vim.fn.strdisplaywidth(narrow_20) <= 20, "narrow footer respects width 20")
  assert(narrow_20:find("l expand", 1, true), "narrow footer keeps highest priority local action")
  assert(not narrow_20:find("reset", 1, true), "narrow footer drops low priority reset")

  local ultra_narrow = controls:footer(5)
  assert(vim.fn.strdisplaywidth(ultra_narrow) <= 5, "ultra-narrow footer respects width 5")
  local width_one = controls:footer(1)
  H.eq(1, vim.fn.strdisplaywidth(width_one), "width 1 footer has display width 1")
  assert(width_one == "…" or width_one == "." or #width_one == 1, "width 1 footer emits valid UTF-8")
  H.eq(1, vim.fn.strchars(width_one), "width 1 footer is a single valid UTF-8 char")
  H.eq("", controls:footer(0), "zero width footer is empty")

  -- 1b. A statusline plugin (lualine) owns the hint row: no competing writes
  do
    local saved_lualine, saved_rdbg = package.loaded.lualine, package.loaded.rdbg
    local refreshes = 0
    package.loaded.lualine = {
      refresh = function(o)
        H.eq({ "statusline" }, o.place, "hint refresh targets statusline only")
        refreshes = refreshes + 1
      end,
    }
    package.loaded.rdbg = {
      handle = function()
        return { controls = controls }
      end,
    }
    local Statusline = require("rdbg.statusline")
    local path_cond = function()
      return true
    end
    local opts = {
      sections = {
        lualine_a = { "mode" },
        lualine_c = { { "path", cond = path_cond } },
        lualine_x = {
          function()
            return "x"
          end,
        },
      },
    }
    H.eq(opts, Statusline.lualine(opts), "lualine opts returned for setup")
    local hint_c = opts.sections.lualine_c[1]
    local regular = { opts.sections.lualine_a[1], opts.sections.lualine_c[2], opts.sections.lualine_x[1] }
    H.eq("mode", regular[1][1], "string component wrapped as table")
    H.eq("path", regular[2][1], "table component kept")
    local before_stl = vim.wo[locals_win][0].statusline

    for _, cols in ipairs({ 200, 80 }) do
      vim.o.columns = cols
      api.nvim_set_current_win(locals_win)
      assert(hint_c.cond(), "hint shown in focused pane at " .. cols)
      local text = hint_c[1]()
      assert(text:find("l expand", 1, true), "hint is the pane's footer")
      local shown = api.nvim_eval_statusline(text, { winid = locals_win }).str
      H.eq(controls:footer(cols - 2), shown, "hint shows the escaped footer literally")
      assert(vim.fn.strdisplaywidth(shown) <= cols - 2, "hint fits inside padding at " .. cols)
      for i, c in ipairs(regular) do
        H.eq(false, c.cond(), "regular component " .. i .. " hidden in pane")
      end
    end
    vim.o.columns = 200

    -- Focus/row changes notify the provider instead of writing window options.
    api.nvim_win_set_cursor(locals_win, { 1, 0 })
    controls:_sync()
    local first = refreshes
    assert(first >= 1, "hint change refreshes lualine")
    controls:_sync()
    H.eq(first, refreshes, "unchanged hint does not refresh")
    api.nvim_set_current_win(stack_win)
    controls:_sync()
    assert(refreshes > first, "focus change refreshes lualine")
    H.eq(before_stl, vim.wo[locals_win][0].statusline, "no window-local write under provider")
    H.eq("", vim.wo[stack_win][0].statusline, "focused pane statusline not written under provider")

    -- Outside the workspace the regular statusline is untouched.
    api.nvim_set_current_win(origin_win)
    H.eq(false, hint_c.cond(), "no hint in editing window")
    for i, c in ipairs(regular) do
      H.eq(true, c.cond(), "regular component " .. i .. " visible in editing window")
    end

    package.loaded.lualine, package.loaded.rdbg = saved_lualine, saved_rdbg
    api.nvim_del_augroup_by_name("RdbgStatusline")
    api.nvim_set_current_win(locals_win)
    api.nvim_win_set_cursor(locals_win, { 3, 0 })
    controls:_sync()
    assert(vim.wo[locals_win][0].statusline:find("l expand", 1, true), "window-local footer resumes")
  end

  -- 2. Keyboard / mouse dispatch parity & inactive pane hit testing
  -- Focus source (so locals and stack are INACTIVE panes)
  layout:show_view("source")
  H.eq("source", layout:active())

  -- Click on source / output / repl returns false (preserves native editing/terminal)
  local ok, reason = controls:click({ win = source_win, line = 1, col = 0 })
  H.eq(false, ok, "source click does not hijack editing")
  H.eq("Native interaction", reason)

  -- Click on header line (line 1) in inactive locals pane -> no actionable row
  ok, reason = controls:click({ win = locals_win, line = 1, col = 0 })
  H.eq(false, ok, "header click ignored")

  -- Click on expression name (not disclosure, not value) -> native selection preserved
  local row2 = locals_panel:row(3) -- line 3 is var_2 (expandable)
  assert(row2 and row2.expandable and row2.disclosure ~= nil and row2.value_col ~= nil)
  ok, reason = controls:click({ win = locals_win, line = 3, col = row2.disclosure + 3 })
  H.eq(false, ok, "expression name click preserves native selection")

  -- Click on disclosure (+ ) of var_2 in INACTIVE locals pane -> dispatches row.expand
  dispatched = {}
  ok = controls:click({ win = locals_win, line = 3, col = row2.disclosure })
  H.eq(true, ok, "inactive pane disclosure click succeeds")
  H.eq("row.expand", dispatched[#dispatched].id, "disclosure click dispatches row.expand")
  H.eq(row2.id, dispatched[#dispatched].row_id, "disclosure click targets exact row")
  assert(locals_panel:row(3).expanded, "var_2 is now expanded")
  H.eq("child_a", locals_panel:row(4).node.name, "children rendered after mouse expand")

  -- Click again on disclosure (- ) -> dispatches row.collapse (parity with keyboard h)
  ok = controls:click({ win = locals_win, line = 3, col = row2.disclosure + 1 })
  H.eq(true, ok, "disclosure collapse click succeeds")
  H.eq("row.collapse", dispatched[#dispatched].id, "collapse click dispatches row.collapse")
  assert(not locals_panel:row(3).expanded, "var_2 is collapsed")

  -- Keyboard dispatch parity: dispatch row.expand with same target
  ok = actions:dispatch("row.expand", { view = "locals", win = locals_win, row = locals_panel:row(3) })
  H.eq(true, ok, "keyboard expand succeeds")
  assert(locals_panel:row(3).expanded, "keyboard expand matches mouse")
  actions:dispatch("row.collapse", { view = "locals", win = locals_win, row = locals_panel:row(3) })

  -- Click on value cell in inactive locals pane -> dispatches row.open (value inspector float)
  local row2_fresh = locals_panel:row(3)
  ok = controls:click({ win = locals_win, line = 3, col = row2_fresh.value_col + 1 })
  H.eq(true, ok, "value click opens inspector")
  H.eq("row.open", dispatched[#dispatched].id, "value click dispatches row.open")
  assert(tree.inspector and api.nvim_win_is_valid(tree.inspector), "value inspector opened")
  -- Close value inspector and verify focus returns
  api.nvim_win_close(tree.inspector, true)
  tree.inspector = nil
  api.nvim_set_current_win(source_win)

  -- 3. Scrolled tree hit testing & after resize
  -- Scroll locals window down so var_25 (line 26) is visible while topline > 10
  api.nvim_win_call(locals_win, function()
    api.nvim_win_set_cursor(locals_win, { 26, 0 })
    vim.fn.winrestview({ lnum = 26, topline = 20, col = 0 })
  end)
  -- Resize locals window narrower so value_col shifts, then re-render
  api.nvim_win_set_width(locals_win, 70)
  locals_panel:render(locals_win, session:context())
  api.nvim_win_call(locals_win, function()
    vim.fn.winrestview({ lnum = 26, topline = 20, col = 0 })
  end)
  local scrolled_view = api.nvim_win_call(locals_win, vim.fn.winsaveview)
  assert(scrolled_view.topline >= 15, "tree is scrolled")
  local row25 = locals_panel:row(26)
  H.eq("var_25", row25.node.name, "line 26 is var_25")
  assert(row25.expandable and not row25.expanded)

  -- Still focused on source_win! Click var_25 disclosure in scrolled, resized, inactive locals_win
  H.eq("source", layout:active())
  ok = controls:click({ win = locals_win, line = 26, col = row25.disclosure })
  H.eq(true, ok, "scrolled resized tree disclosure click succeeds")
  assert(locals_panel:row(26).expanded, "var_25 expanded after scrolled click")
  H.eq("child_a", locals_panel:row(27).node.name, "var_25 child visible")

  -- 4. Frame selection click in inactive stack pane (keyboard/mouse parity)
  H.eq(11, session:context().frame.id, "initially on frame 11 (mix)")
  -- Line 3 in stack is frame 12 (main); line 1 is the thread header
  local frame2_row = stack_panel:row(3)
  H.eq(12, frame2_row.data.frame_id, "line 3 is frame 12")
  ok = controls:click({ win = stack_win, line = 3, col = 4 })
  H.eq(true, ok, "inactive stack frame click succeeds")
  H.eq("row.open", dispatched[#dispatched].id, "stack click dispatches row.open")
  H.eq(12, session:context().frame.id, "session frame updated to 12")

  -- 5. Clickable tab labels via layout:set_click (even in inactive pane)
  H.eq("source", layout:active())
  -- Simulate layout winbar click callback for 'watch' tab in inactive inspector pane
  assert(layout.click, "controls registered layout:set_click")
  layout.click({ view = "watch", win = locals_win })
  H.eq("watch", layout:active(), "tab click activated and focused watch")
  H.eq("view.watch", dispatched[#dispatched].id, "tab click routed through view.watch action")

  -- 6. Tool g? help: shortcuts, disabled reasons, escaped text, disabled <CR>, focus restoration
  layout:show_view("assembly")
  local asm_win = layout:win("assembly")
  H.eq(asm_win, api.nvim_get_current_win())
  local help_ui = controls:help()
  assert(help_ui and api.nvim_win_is_valid(help_ui.win), "help float opened")
  local help_lines = api.nvim_buf_get_lines(help_ui.buf, 0, -1, false)
  local help_text = table.concat(help_lines, "\n")
  assert(help_text:find("<F10>", 1, true), "help shows shortcut")
  assert(help_text:find("Adapter does not support instruction stepping", 1, true), "help shows disabled reason")
  assert(help_text:find("Bad %{expr} line2 100%", 1, true), "help sanitizes control chars in disabled reason")

  -- Find the disabled step_over line in help and try to confirm -> must be rejected
  local disabled_line
  for i, entry in ipairs(help_ui.entries) do
    if entry.id == "step_over" then
      disabled_line = i
      break
    end
  end
  assert(disabled_line, "step_over present in help")
  api.nvim_win_set_cursor(help_ui.win, { disabled_line, 0 })
  local hok, hreason = help_ui:confirm()
  H.eq(false, hok, "disabled action rejected in help")
  H.eq("Adapter does not support instruction stepping", hreason)
  assert(api.nvim_win_is_valid(help_ui.win), "help stays open on disabled confirm")

  -- Close help and verify focus restoration
  help_ui:close()
  assert(not api.nvim_win_is_valid(help_ui.win), "help float closed")
  H.eq(asm_win, api.nvim_get_current_win(), "focus restored to assembly after help close")

  -- 7. Fuzzy palette: search, disabled action, special chars, cancel & focus restoration
  local pal = controls:palette()
  H.eq(false, vim.b[pal.prompt_buf].completion, "editor completion must not intercept palette Enter")
  assert(pal and api.nvim_win_is_valid(pal.prompt_win) and api.nvim_win_is_valid(pal.list_win), "palette floats opened")
  -- Search with Lua pattern metacharacters must not error
  pal:filter("%[().*+-?%{oops}")
  H.eq(0, #pal.filtered, "non-matching pattern chars return 0 safely")

  -- Search for disabled step_over in assembly
  pal:filter("step instruction")
  assert(#pal.filtered >= 1 and pal.filtered[1].id == "step_over", "fuzzy search finds step_over")
  local pal_lines = api.nvim_buf_get_lines(pal.list_buf, 0, -1, false)
  assert(pal_lines[1]:find("disabled", 1, true), "palette displays disabled state")
  local pok, preason = pal:confirm()
  H.eq(false, pok, "palette rejects disabled action")
  H.eq("Adapter does not support instruction stepping", preason)
  assert(api.nvim_win_is_valid(pal.prompt_win), "palette stays open on disabled action")

  -- Cancel palette restores prior focus and exits insert mode
  pal:cancel()
  assert(not api.nvim_win_is_valid(pal.prompt_win), "palette prompt closed")
  assert(not api.nvim_win_is_valid(pal.list_win), "palette list closed")
  H.eq(asm_win, api.nvim_get_current_win(), "focus restored to assembly on cancel")
  H.eq("n", vim.fn.mode(), "exited insert mode on cancel")

  -- 8. Palette actions: return to PC, zoom/restore, reset layout, show view, move view + destination chooser
  -- Return to PC via palette
  H.eq(12, session:context().frame.id, "still inspecting older frame 12")
  pal = controls:palette()
  pal:filter("return to pc")
  H.eq("return_to_pc", pal.filtered[1].id, "fuzzy finds return_to_pc")
  ok = pal:confirm()
  H.eq(true, ok, "return_to_pc dispatched via palette")
  H.eq(11, session:context().frame.id, "returned to PC frame 11")

  -- Synchronous palette():filter():confirm() must not leave a pending startinsert
  pal = controls:palette()
  pal:filter("return to pc")
  H.eq(true, pal:confirm(), "synchronous confirm")
  local cur_win, cur_buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local scratch = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(scratch, 0, -1, false, { "abcdef" })
  api.nvim_win_set_buf(cur_win, scratch)
  api.nvim_win_set_cursor(cur_win, { 1, 1 })
  api.nvim_feedkeys("l", "tx", false)
  H.eq("n", vim.fn.mode(), "no pending startinsert after synchronous confirm")
  H.eq({ 1, 2 }, api.nvim_win_get_cursor(cur_win), "normal-mode key not swallowed by pending startinsert")
  api.nvim_win_set_buf(cur_win, cur_buf)
  api.nvim_buf_delete(scratch, { force = true })

  -- Show view via palette
  pal = controls:palette()
  pal:filter("show locals")
  H.eq("view.locals", pal.filtered[1].id)
  ok = pal:confirm()
  H.eq(true, ok)
  H.eq("locals", layout:active(), "palette show locals focused locals")

  -- Move view via palette -> destination chooser -> cancel restores focus
  local before_move_win = api.nvim_get_current_win()
  pal = controls:palette()
  pal:filter("move view")
  H.eq("layout.move", pal.filtered[1].id)
  local mok, mstage = pal:confirm()
  H.eq(true, mok)
  H.eq("choose_pane", mstage, "entered destination chooser")
  H.eq("move_pane", pal.mode)
  -- Current pane (inspector) must NOT be in destination list
  for _, dest in ipairs(pal.filtered) do
    assert(dest.pane ~= "inspector", "current pane excluded from move destinations")
  end
  pal:cancel()
  H.eq(before_move_win, api.nvim_get_current_win(), "cancel in move chooser restores focus")
  H.eq("inspector", layout:pane("locals"), "locals not moved on cancel")

  -- Move view via palette -> destination chooser -> confirm moves locals to navigation
  pal = controls:palette()
  pal:filter("move view")
  pal:confirm()
  pal:filter("navigation")
  H.eq("navigation", pal.filtered[1].pane, "destination chooser filters to navigation")
  ok = pal:confirm()
  H.eq(true, ok, "move view confirmed")
  H.eq("navigation", layout:pane("locals"), "locals moved to navigation")
  H.eq("locals", layout:active(), "moved locals is focused")

  -- Verify hit testing works on moved view AND stale old window tab click is rejected
  local moved_locals_win = layout:win("locals")
  assert(moved_locals_win and moved_locals_win ~= locals_win, "locals now lives in navigation window")
  local old_inspector_win = layout:win("watch") -- watch is now displayed in inspector
  ok, reason = controls:click({ view = "locals", win = old_inspector_win })
  H.eq(false, ok, "stale tab click on old pane rejected")
  H.eq("Stale tab target", reason)

  -- Switch focus to source, then click disclosure in moved locals window!
  layout:show_view("source")
  local moved_row2 = locals_panel:row(3)
  assert(moved_row2 and moved_row2.expandable and not moved_row2.expanded)
  ok = controls:click({ win = moved_locals_win, line = 3, col = moved_row2.disclosure })
  H.eq(true, ok, "disclosure click works on moved view in inactive pane")
  assert(locals_panel:row(3).expanded, "moved view tree expanded")

  -- Zoom / restore via palette
  pal = controls:palette()
  pal:filter("zoom")
  H.eq("layout.zoom", pal.filtered[1].id)
  pal:confirm()
  H.eq(1, #layout:panes(), "zoomed to 1 pane")
  pal = controls:palette()
  pal:filter("zoom")
  pal:confirm()
  H.eq(5, #layout:panes(), "restored 5 panes")

  -- Reset layout via palette
  pal = controls:palette()
  pal:filter("reset layout")
  H.eq("layout.reset", pal.filtered[1].id)
  pal:confirm()
  H.eq("inspector", layout:pane("locals"), "reset layout restored locals to inspector")

  -- Verify real keymap <Esc> cancels palette and restores focus
  local key_origin = api.nvim_get_current_win()
  local kpal = controls:palette()
  assert(api.nvim_win_is_valid(kpal.prompt_win))
  api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "xt", false)
  assert(not api.nvim_win_is_valid(kpal.prompt_win), "<Esc> keymap closed palette")
  H.eq(key_origin, api.nvim_get_current_win(), "<Esc> keymap restored focus")

  -- Verify :close on palette/help cleans up sibling float, self.ui, and keeps footer live
  layout:show_view("locals")
  local close_origin = api.nvim_get_current_win()
  local cpal = controls:palette()
  local clist = cpal.list_win
  assert(api.nvim_win_is_valid(cpal.prompt_win) and api.nvim_win_is_valid(clist))
  vim.cmd("stopinsert")
  vim.cmd("close")
  assert(not api.nvim_win_is_valid(clist), ":close on prompt_win closed sibling list_win")
  H.eq(nil, controls.ui, ":close cleared controls.ui")
  H.wait(function()
    return api.nvim_get_current_win() == close_origin
  end, "focus restored after :close on palette")
  layout:show_view("source")
  assert(vim.wo[layout:win("source")][0].statusline ~= "", "footer still updates after palette :close")
  assert(vim.endswith(controls:footer(240), "<leader>dp more"), "Source uses its mapped palette shortcut")
  H.eq("", vim.wo[layout:win("locals")][0].statusline, "old pane footer cleared after palette :close")

  local chelp = controls:help()
  assert(api.nvim_win_is_valid(chelp.win))
  vim.cmd("close")
  H.eq(nil, controls.ui, ":close on help cleared controls.ui")
  H.wait(function()
    return api.nvim_get_current_win() == layout:win("source")
  end, "focus restored after :close on help")
  layout:show_view("locals")
  assert(vim.wo[layout:win("locals")][0].statusline ~= "", "footer still updates after help :close")

  -- 9. Complete teardown (including open transient UI) & idempotence
  local open_pal = controls:palette()
  local pwin, lwin = open_pal.prompt_win, open_pal.list_win
  local augroup = controls.augroup
  assert(api.nvim_win_is_valid(pwin) and api.nvim_win_is_valid(lwin))

  controls:dispose()
  controls:dispose() -- idempotent

  assert(not api.nvim_win_is_valid(pwin), "palette prompt closed on dispose")
  assert(not api.nvim_win_is_valid(lwin), "palette list closed on dispose")
  H.eq(nil, layout.click, "layout click callback cleared")
  assert(not pcall(api.nvim_get_autocmds, { group = augroup }), "augroup deleted on dispose")
  assert(not has_buf_mouse(tree.buf), "locals buffer mouse maps removed on dispose")
  assert(not has_buf_mouse(stack_panel.buf), "stack buffer mouse maps removed on dispose")
  H.eq("", controls:footer(80), "footer returns empty after dispose")
  local dok, dreason = controls:click({ view = "locals", win = layout:win("locals") })
  H.eq(false, dok, "click rejected after dispose")
  H.eq("Disposed", dreason)
  H.eq(orig_mouse, vim.o.mouse, "global mouse still untouched after dispose")
  H.eq(orig_laststatus, vim.o.laststatus, "global laststatus still untouched after dispose")
  H.eq(orig_statusline, vim.go.statusline, "global statusline still untouched after dispose")
  H.eq(orig_win_stl, vim.wo[origin_win][0].statusline, "editing window statusline untouched after dispose")

  -- Cleanup remaining test resources
  unsub_bind()
  locals_panel:dispose()
  stack_panel:dispose()
  layout:dispose()
  session:dispose()

  -- 9b. .21-style registry integration: resolve() called ONCE per _collect_entries,
  -- target() snapshot, .panel/.source populated, and action.needs == 'row'/'view'.
  do
    local layout2 = Layout.new()
    layout2:show()
    local src_buf = api.nvim_create_buf(true, false)
    api.nvim_buf_set_lines(src_buf, 0, -1, false, { "fn main() {}" })
    api.nvim_win_set_buf(layout2:win("source"), src_buf)
    local tree2 = Tree.new({ id = "locals" })
    tree2:render(layout2:win("locals"), { { name = "a", value = "1", type = "i32" } }, {
      phase = "paused",
      stop_id = 1,
      generation = 1,
      frame = { name = "main" },
    })
    local panels2 = { locals = tree2 }
    local resolve_calls = 0
    local reg2_list = {
      {
        id = "row.open",
        label = "Open row",
        hint = "open",
        keys = { "<CR>" },
        needs = "row",
        enabled = function(_, t)
          return t.panel ~= nil, "Missing panel"
        end,
        run = function() end,
      },
      {
        id = "run_to_cursor",
        label = "Run to cursor",
        hint = "run-to",
        keys = { "<C-F10>" },
        needs = "view",
        enabled = function(_, t)
          return t.source ~= nil and t.source.buf == src_buf, "Source buffer required"
        end,
        run = function() end,
      },
      {
        id = "layout.zoom",
        label = "Zoom",
        hint = "zoom",
        keys = { "<leader>dz" },
        needs = "view",
        enabled = function()
          return true
        end,
        run = function() end,
      },
    }
    local reg2 = {
      list = function()
        return reg2_list
      end,
      target = function()
        local w = api.nvim_get_current_win()
        local b = api.nvim_win_get_buf(w)
        local c = api.nvim_win_get_cursor(w)
        local v = layout2:view(w)
        return { win = w, buf = b, view = v, line = c[1], col = c[2], row = v == "locals" and tree2:row(c[1]) or nil }
      end,
      resolve = function(_, input)
        resolve_calls = resolve_calls + 1
        local out = vim.tbl_extend("force", {}, input or {})
        out.panel = out.view and panels2[out.view] or nil
        if out.view == "source" and out.buf == src_buf then
          out.source = { buf = src_buf, line = out.line, col = out.col, path = "/tmp/main.rs" }
        end
        return out
      end,
      dispatch = function()
        return true
      end,
    }
    local ctrl2 = Controls.new({ actions = reg2, layout = layout2, panels = panels2 })

    -- In source: run_to_cursor enabled (.source populated), row.open disabled (needs='row')
    layout2:show_view("source")
    resolve_calls = 0
    local f_src = ctrl2:footer(120)
    H.eq(1, resolve_calls, "resolve() called once for footer")
    assert(f_src:find("run-to", 1, true), "source action enabled via resolved .source")
    assert(not f_src:find("open", 1, true), "row action disabled when needs='row' and no row")

    -- In locals on data row (line 2): row.open enabled (.panel populated), run_to_cursor disabled
    layout2:show_view("locals")
    api.nvim_win_set_cursor(layout2:win("locals"), { 2, 0 })
    resolve_calls = 0
    local pal2 = ctrl2:palette()
    H.eq(1, resolve_calls, "resolve() called once for palette")
    local by_id = {}
    for _, e in ipairs(pal2.entries) do
      by_id[e.id] = e
    end
    H.eq(true, by_id["row.open"].enabled, "row.open enabled with resolved .panel and row")
    H.eq(false, by_id["run_to_cursor"].enabled, "run_to_cursor disabled in locals")
    pal2:cancel()

    -- On header line (line 1) in locals: row.open disabled by action.needs == 'row'
    api.nvim_win_set_cursor(layout2:win("locals"), { 1, 0 })
    local f_hdr = ctrl2:footer(120)
    assert(not f_hdr:find("open", 1, true), "row.open disabled on header line via needs='row'")

    -- Outside debug windows: needs='view' actions disabled
    api.nvim_set_current_win(origin_win)
    local h2 = ctrl2:help()
    local h_by_id = {}
    for _, e in ipairs(h2.entries) do
      h_by_id[e.id] = e
    end
    H.eq(false, h_by_id["layout.zoom"].enabled, "needs='view' disabled outside debug windows")
    h2:close()

    ctrl2:dispose()
    tree2:dispose()
    layout2:dispose()
  end

  -- 10. Real nvim_input_mouse in embedded Neovim UI:
  -- Verify first-click from Source into inactive tool buffer dispatches without
  -- global remaps or Source keymaps, and drag-selection does NOT activate actions.
  local root = assert(vim.uv.fs_realpath("."))
  local chan = vim.fn.jobstart({ vim.v.progpath, "--embed", "--clean", "--headless" }, { rpc = true })
  assert(chan > 0, "failed to start embedded nvim")
  local ok_rpc, err_rpc = pcall(function()
    vim.rpcrequest(chan, "nvim_ui_attach", 200, 50, {})
    local setup = vim.rpcrequest(
      chan,
      "nvim_exec_lua",
      [[
        local root = ...
        vim.opt.runtimepath:prepend(root)
        local api = vim.api
        local Layout = require("rdbg.layout")
        local Tree = require("rdbg.table")
        local Controls = require("rdbg.controls")

        local orig_mouse = vim.o.mouse
        local layout = Layout.new()
        layout:show()

        local source_buf = api.nvim_create_buf(true, false)
        api.nvim_buf_set_lines(source_buf, 0, -1, false, { "fn main() {", "  let x = 1;", "}" })
        api.nvim_win_set_buf(layout:win("source"), source_buf)

        local tree = Tree.new({ id = "locals" })
        local nodes = {
          {
            name = "first",
            value = "10",
            type = "i32",
            expandable = true,
            children = { { name = "inner", value = "1", type = "u8" } },
          },
          {
            name = "second",
            value = "20",
            type = "i32",
            expandable = true,
            children = { { name = "inner2", value = "2", type = "u8" } },
          },
        }
        local locals_win = layout:win("locals")
        tree:render(locals_win, nodes, { phase = "paused", stop_id = 1, generation = 1, frame = { name = "main" } })

        local log = {}
        local actions = {
          list = function()
            return {}
          end,
          dispatch = function(_, id, target)
            table.insert(log, { id = id, view = target.view, row_id = target.row and target.row.id })
            if id == "row.expand" then
              return tree:expand(target.row)
            elseif id == "row.collapse" then
              return tree:collapse(target.row)
            elseif id == "row.open" then
              return tree:open(target.row)
            end
            return true
          end,
        }

        local controls = Controls.new({
          actions = actions,
          layout = layout,
          panels = { locals = tree },
        })
        layout:show_view("source")

        local pos = api.nvim_win_get_position(locals_win)
        local winbar_h = vim.wo[locals_win].winbar ~= "" and 1 or 0
        local r1 = tree:row(2)
        local r2 = tree:row(3)
        _G._mouse_test = {
          tree = tree,
          layout = layout,
          controls = controls,
          source_buf = source_buf,
          log = log,
          orig_mouse = orig_mouse,
        }
        return {
          mouse_unchanged = vim.o.mouse == orig_mouse,
          source_maps = #api.nvim_buf_get_keymap(source_buf, "n"),
          global_leftmouse = vim.fn.maparg("<LeftMouse>", "n"),
          global_leftrelease = vim.fn.maparg("<LeftRelease>", "n"),
          r1_row = pos[1] + winbar_h + 1, -- line 2 (0-based screen row)
          r1_col = pos[2] + r1.disclosure,
          r2_row = pos[1] + winbar_h + 2, -- line 3 (0-based screen row)
          r2_col = pos[2] + r2.disclosure,
        }
      ]],
      { root }
    )

    H.eq(true, setup.mouse_unchanged, "embedded: global mouse unchanged")
    H.eq(0, setup.source_maps, "embedded: source buffer has no added keymaps")
    H.eq("", setup.global_leftmouse, "embedded: no global <LeftMouse> remap")
    H.eq("", setup.global_leftrelease, "embedded: no global <LeftRelease> remap")

    local function mouse(action, row, col)
      vim.rpcrequest(chan, "nvim_input_mouse", "left", action, "", 0, row, col)
      vim.rpcrequest(chan, "nvim_eval", "1")
    end

    -- First click from Source directly onto inactive Locals disclosure (+ )
    mouse("press", setup.r1_row, setup.r1_col)
    mouse("release", setup.r1_row, setup.r1_col)
    local after_first = vim.rpcrequest(
      chan,
      "nvim_exec_lua",
      [[
        vim.wait(300, function() return #_G._mouse_test.log >= 1 end, 5)
        return {
          count = #_G._mouse_test.log,
          id = _G._mouse_test.log[1] and _G._mouse_test.log[1].id,
          expanded = _G._mouse_test.tree:row(2).expanded,
        }
      ]],
      {}
    )
    H.eq(1, after_first.count, "embedded: first click from Source dispatched")
    H.eq("row.expand", after_first.id, "embedded: first click dispatched row.expand")
    H.eq(true, after_first.expanded, "embedded: first click expanded row")

    -- Drag-selection starting on second row's disclosure (line 4 now because first row expanded!)
    -- First return focus to Source, then drag across second row in Locals
    local drag_coords = vim.rpcrequest(
      chan,
      "nvim_exec_lua",
      [[
        local t = _G._mouse_test
        t.layout:show_view("source")
        vim.cmd("redraw")
        local lw = t.layout:win("locals")
        local pos = vim.api.nvim_win_get_position(lw)
        local winbar_h = vim.wo[lw].winbar ~= "" and 1 or 0
        local r = t.tree:row(4) -- second row shifted to line 4 after row 2 expanded
        return {
          row = pos[1] + winbar_h + 3,
          col = pos[2] + r.disclosure,
          val_col = pos[2] + r.value_col,
        }
      ]],
      {}
    )
    mouse("press", drag_coords.row, drag_coords.col)
    mouse("drag", drag_coords.row, drag_coords.val_col + 2)
    mouse("release", drag_coords.row, drag_coords.val_col + 2)
    local after_drag = vim.rpcrequest(
      chan,
      "nvim_exec_lua",
      [[
        vim.wait(50)
        return {
          count = #_G._mouse_test.log,
          mode = vim.fn.mode(),
          expanded = _G._mouse_test.tree:row(4).expanded,
        }
      ]],
      {}
    )
    H.eq(1, after_drag.count, "embedded: drag-selection from Source must not dispatch")
    H.eq("v", after_drag.mode, "embedded: drag-selection preserved native visual mode")
    H.eq(false, after_drag.expanded, "embedded: dragged row stayed collapsed")

    -- Also verify drag-selection within already-focused Locals does not dispatch
    vim.rpcrequest(chan, "nvim_input", "<Esc>")
    vim.rpcrequest(chan, "nvim_eval", "1")
    mouse("press", drag_coords.row, drag_coords.col)
    mouse("drag", drag_coords.row, drag_coords.col + 4)
    mouse("release", drag_coords.row, drag_coords.col + 4)
    local after_local_drag = vim.rpcrequest(
      chan,
      "nvim_exec_lua",
      [[
        vim.wait(50)
        local t = _G._mouse_test
        local res = { count = #t.log, mode = vim.fn.mode(), expanded = t.tree:row(4).expanded }
        t.controls:dispose()
        t.tree:dispose()
        t.layout:dispose()
        return res
      ]],
      {}
    )
    H.eq(1, after_local_drag.count, "embedded: drag-selection inside Locals must not dispatch")
    H.eq("v", after_local_drag.mode, "embedded: local drag preserved native visual mode")
    H.eq(false, after_local_drag.expanded, "embedded: local dragged row stayed collapsed")
  end)
  pcall(vim.fn.jobstop, chan)
  if not ok_rpc then
    error(err_rpc, 0)
  end
end)
