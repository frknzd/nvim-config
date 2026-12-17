-- Keyboard behaviour for the nvim-dap-view panel (set up from plugins/dap.lua):
--   * Scopes/Watches: `l` expands, `h` collapses or jumps to the parent (like a file tree).
--   * The cursor keeps its place across steps: dap-view restores it before the (async) Scopes
--     render finishes, so it lands on line 1. We remember the row by its text and put it back.
--   * <C-h/j/k/l> also works from the REPL (insert mode) and the console (terminal mode).
--   * `q` closes the panel.
--   * Breakpoints tab: skip source highlights that don't fit the copied line (dap-view 1.4 errors).
local M = {}

local api = vim.api
local navigate = require("config.navigate").navigate

-- Sections whose rows are restored by text after a re-render. Threads is left alone: dap-view
-- moves its cursor to the current frame, which is what you want there.
local restore_sections = { scopes = true, watches = true, breakpoints = true, exceptions = true }

---@type table<string, { line: integer, key: string, off: integer }>
local saved = {}
local rendering_until = 0
local attached = {} ---@type table<integer, boolean>

--- A row's identity without its value: "\tcount = 3" -> "\tcount" (indent kept, so depth counts).
local function key_of(text)
  return text:match("^(.-)%s+=%s") or text
end

local function now()
  return vim.uv.now()
end

local function state()
  return require("dap-view.state")
end

local function save_position()
  local st = state()
  if now() < rendering_until or not st.winnr or api.nvim_get_current_win() ~= st.winnr then
    return
  end
  local section = st.current_section
  if not restore_sections[section] then
    return
  end
  local line = api.nvim_win_get_cursor(st.winnr)[1]
  local text = api.nvim_buf_get_lines(st.bufnr, line - 1, line, false)[1] or ""
  local top = vim.fn.line("w0", st.winnr)
  saved[section] = { line = line, key = key_of(text), off = line - top }
end

local function restore_position()
  local st = state()
  local section = st.current_section
  local pos = saved[section]
  if not pos or not restore_sections[section] then
    return
  end
  if not (st.winnr and api.nvim_win_is_valid(st.winnr)) or api.nvim_win_get_buf(st.winnr) ~= st.bufnr then
    return
  end
  local lines = api.nvim_buf_get_lines(st.bufnr, 0, -1, false)
  -- The row with the same name nearest to where it was; else the same line number.
  local target, best
  for i, text in ipairs(lines) do
    if key_of(text) == pos.key then
      local d = math.abs(i - pos.line)
      if not best or d < best then
        target, best = i, d
      end
    end
  end
  target = target or math.min(pos.line, #lines)
  if target < 1 then
    return
  end
  api.nvim_win_call(st.winnr, function()
    vim.fn.winrestview({ lnum = target, col = 0, topline = math.max(1, target - pos.off) })
  end)
end

local restore_timer = assert(vim.uv.new_timer())

--- Re-renders arrive as several set_lines calls; restore once they settle.
local function on_render()
  rendering_until = now() + 150
  restore_timer:stop()
  restore_timer:start(40, 0, vim.schedule_wrap(restore_position))
end

--- Call the buffer's own mapping for `lhs` (dap-view's toggle / jump-to-parent actions).
local function press(lhs)
  local map = vim.fn.maparg(lhs, "n", false, true)
  if map.callback then
    map.callback()
  elseif map.rhs then
    api.nvim_feedkeys(api.nvim_replace_termcodes(map.rhs, true, false, true), "m", false)
  end
end

--- `h` / `l` in the tree views: collapse+parent / expand. Elsewhere they move the cursor.
local function tree_key(dir)
  return function()
    local st = state()
    local section = st.current_section
    if section ~= "scopes" and section ~= "watches" then
      vim.cmd("normal! " .. vim.v.count1 .. dir)
      return
    end
    local lnum = api.nvim_win_get_cursor(0)[1]
    local text = api.nvim_get_current_line()
    local icons = require("dap-view.setup").config.icons
    local expanded = text:find(vim.trim(icons.expanded), 1, true) ~= nil
    local collapsed = text:find(vim.trim(icons.collapsed), 1, true) ~= nil
    local scope = section == "scopes" and st.line_to_scope_name and st.line_to_scope_name[lnum]
    if scope then
      collapsed = vim.tbl_contains(st.collapsed_scopes or {}, scope)
      expanded = not collapsed
    end
    if dir == "l" then
      if collapsed then
        press("<CR>")
      end
    elseif expanded then
      press("<CR>")
    else
      press("[[")
    end
  end
end

local function nav_from_insert(dir)
  return function()
    vim.cmd.stopinsert()
    vim.schedule(function()
      navigate(dir)
    end)
  end
end

local function close_panel()
  require("dap-view").close()
end

--- dap-view 1.4 copies the source line's highlight extmarks into the Breakpoints list; ones that
--- span lines or end past the line make nvim_buf_set_extmark throw and the tab stops rendering.
--- Same as upstream's copy_extmarks, but each mark is copied on its own and bad ones are skipped.
local function patch_breakpoint_extmarks()
  local mod = require("dap-view.breakpoints.util.extmarks")
  local globals = require("dap-view.globals")
  mod.copy_extmarks = function(src_bufnr, src_row, target_row, col_offset)
    local marks = api.nvim_buf_get_extmarks(src_bufnr, -1, { src_row, 0 }, { src_row + 1, 0 }, {
      details = true,
      type = "highlight",
    })
    for _, mark in ipairs(marks) do
      local col, opts = mark[3], mark[4]
      if opts and (opts.end_row == nil or opts.end_row == src_row) then
        pcall(api.nvim_buf_set_extmark, state().bufnr, opts.ns_id or globals.NAMESPACE, target_row, col + col_offset, {
          end_col = opts.end_col and opts.end_col + col_offset,
          priority = opts.priority,
          hl_group = opts.hl_group,
          right_gravity = opts.right_gravity,
          hl_eol = opts.hl_eol,
          hl_mode = opts.hl_mode,
          spell = opts.spell,
        })
      end
    end
  end
end

function M.setup()
  patch_breakpoint_extmarks()

  local group = api.nvim_create_augroup("dap_panel_keys", { clear = true })
  api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = { "dap-view", "dap-repl", "dap-view-term", "dap-disassembly" },
    callback = function(ev)
      local buf, ft = ev.buf, vim.bo[ev.buf].filetype
      local function map(mode, lhs, rhs, desc)
        vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true, desc = desc })
      end

      map("n", "q", close_panel, "Close Debug Panel")

      if ft == "dap-view" then
        map("n", "l", tree_key("l"), "Expand")
        map("n", "h", tree_key("h"), "Collapse / Parent")
        if not attached[buf] then
          attached[buf] = true
          api.nvim_buf_attach(buf, false, {
            on_lines = function()
              on_render()
            end,
            on_detach = function()
              attached[buf] = nil
            end,
          })
          api.nvim_create_autocmd("CursorMoved", { group = group, buffer = buf, callback = save_position })
        end
      elseif ft == "dap-repl" then
        for _, d in ipairs({ "h", "j", "k", "l" }) do
          map("i", "<C-" .. d .. ">", nav_from_insert(d), "Go to Window")
        end
      elseif ft == "dap-view-term" then
        for _, d in ipairs({ "h", "j", "k", "l" }) do
          map("t", "<C-" .. d .. ">", nav_from_insert(d), "Go to Window")
        end
      end
    end,
  })
end

return M
