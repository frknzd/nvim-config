-- A single, non-focusable diagnostic preview. Never add text or rows to the source buffer.
local api = vim.api
local M = { delay = 300 }
local names = { "Error", "Warn", "Info", "Hint" }
local ns = api.nvim_create_namespace("diagbox.card")
local visible = {} -- buffer -> namespaces currently shown by vim.diagnostic
local timer, card

local function dismiss()
  if timer then
    timer:stop()
    timer:close()
    timer = nil
  end
  local old = card
  card = nil
  if old and api.nvim_win_is_valid(old.win) then
    api.nvim_win_close(old.win, true)
  end
end

local function blocked()
  local mc = package.loaded.mcursor
  if api.nvim_get_mode().mode ~= "n" or vim.fn.pumvisible() == 1 or (mc and mc.active()) then
    return true
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local cfg = api.nvim_win_get_config(win)
    -- Satellite's persistent scrollbar lives below normal popup windows (zindex 40).
    if cfg.relative ~= "" and cfg.zindex >= 50 and (not card or win ~= card.win) then
      return true
    end
  end
  return false
end

local function diagnostics(buf, row, col)
  local items = {}
  -- Query at display time: Neovim tracks diagnostic ranges through edits with extmarks.
  for namespace, severity in pairs(visible[buf]) do
    vim.list_extend(
      items,
      vim.diagnostic.get(buf, { namespace = namespace, lnum = row, severity = severity or nil, enabled = true })
    )
  end
  local function hit(d)
    return (row > d.lnum or col >= d.col) and (row < d.end_lnum or col < d.end_col or (row == d.lnum and col == d.col))
  end
  table.sort(items, function(a, b)
    if hit(a) ~= hit(b) then
      return hit(a)
    end
    if a.severity ~= b.severity then
      return a.severity < b.severity
    end
    if a.col ~= b.col then
      return a.col < b.col
    end
    return a.message < b.message
  end)
  return items
end

-- Fit a bounded preview by display cells, including wide characters. Full text stays on <leader>cd.
local function preview(message, width, limit)
  local lines, line = {}, ""
  for word in message:gmatch("%S+") do
    if line ~= "" and api.nvim_strwidth(line .. " " .. word) > width then
      lines[#lines + 1], line = line, ""
    end
    if #lines >= limit then
      break
    end
    while api.nvim_strwidth(word) > width and #lines < limit do
      local cut = vim.fn.strcharpart(word, 0, width)
      while api.nvim_strwidth(cut) > width do
        cut = vim.fn.strcharpart(cut, 0, vim.fn.strchars(cut) - 1)
      end
      lines[#lines + 1], word = cut, word:sub(#cut + 1)
    end
    line = line == "" and word or line .. " " .. word
  end
  if #lines >= limit then
    lines[limit] = "… <leader>cd"
  elseif line ~= "" then
    lines[#lines + 1] = line
  end
  return lines
end

local function show(items, index)
  if not items[index] or blocked() then
    return
  end
  local d = items[index]
  local row = api.nvim_win_get_cursor(0)[1]
  local pos = vim.fn.screenpos(0, row, row == d.lnum + 1 and d.col + 1 or 1)
  if pos.row == 0 then
    pos = vim.fn.screenpos(0, row, vim.fn.col("."))
  end
  local above, below = pos.row - 1, vim.o.lines - vim.o.cmdheight - pos.row
  local cap = math.min(64, api.nvim_win_get_width(0) - 4)
  local room = math.min(7, math.max(above, below) - 2)
  if pos.row == 0 or cap < 20 or room < 3 then
    return
  end

  local title = M.icons[d.severity] .. " " .. names[d.severity]
  local counter = #items > 1 and ("   %d/%d"):format(index, #items) or ""
  local meta = d.source or ""
  if d.code ~= nil then
    meta = meta .. (meta ~= "" and " · " or "") .. tostring(d.code)
  end
  local lines = { title .. counter }
  vim.list_extend(lines, preview(d.message, cap, room - (meta ~= "" and 2 or 1)))
  if meta ~= "" then
    lines[#lines + 1] = meta:gsub("[\r\n]", " ")
  end
  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, api.nvim_strwidth(line))
  end
  width = math.min(width, cap) + 2
  for i, line in ipairs(lines) do
    lines[i] = " " .. line
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_set_extmark(buf, ns, 0, 1, { end_col = #title + 1, hl_group = "Diagnostic" .. names[d.severity] })
  if meta ~= "" then
    api.nvim_buf_set_extmark(buf, ns, #lines - 1, 0, { end_col = #lines[#lines], hl_group = "Comment" })
  end
  local win = api.nvim_open_win(buf, false, {
    relative = "editor",
    row = below >= #lines + 2 and pos.row or pos.row - #lines - 3,
    col = math.min(pos.col - 1, vim.o.columns - width - 2),
    width = width,
    height = #lines,
    style = "minimal",
    border = require("config.popup").border(d.severity),
    focusable = false,
    mouse = false,
    noautocmd = true,
  })
  vim.wo[win].wrap = false
  card = { win = win, items = items, index = index }
end

local function refresh()
  dismiss()
  local buf = api.nvim_get_current_buf()
  if not visible[buf] or api.nvim_win_get_config(0).relative ~= "" then
    return
  end
  local pending
  pending = vim.defer_fn(function()
    if timer ~= pending then
      return
    end
    timer = nil
    if buf ~= api.nvim_get_current_buf() or not visible[buf] then
      return
    end
    local cursor = api.nvim_win_get_cursor(0)
    show(diagnostics(buf, cursor[1] - 1, cursor[2]), 1)
  end, M.delay)
  timer = pending
end

M.handler = {
  show = function(namespace, buf, _, opts)
    buf = buf == 0 and api.nvim_get_current_buf() or buf
    visible[buf] = visible[buf] or {}
    visible[buf][namespace] = opts.diagbox.severity or false
    if buf == api.nvim_get_current_buf() then
      refresh()
    end
  end,
  hide = function(namespace, buf)
    buf = buf == 0 and api.nvim_get_current_buf() or buf
    if not visible[buf] then
      return
    end
    visible[buf][namespace] = nil
    if not next(visible[buf]) then
      visible[buf] = nil
    end
    if buf == api.nvim_get_current_buf() then
      refresh()
    end
  end,
}

function M.setup(opts)
  M.icons = opts.icons
  vim.diagnostic.handlers.diagbox = M.handler
  local group = api.nvim_create_augroup("diagbox", { clear = true })
  api.nvim_create_autocmd(
    { "CursorMoved", "InsertLeave", "WinEnter", "BufEnter", "TextChanged" },
    { group = group, callback = refresh }
  )
  api.nvim_create_autocmd({ "WinScrolled", "WinResized" }, {
    group = group,
    callback = function()
      if
        vim.v.event[tostring(api.nvim_get_current_win())]
        or vim.tbl_contains(vim.v.event.windows or {}, api.nvim_get_current_win())
      then
        refresh()
      end
    end,
  })
  api.nvim_create_autocmd({ "InsertEnter", "ModeChanged", "WinLeave", "BufLeave", "VimResized" }, {
    group = group,
    callback = function(ev)
      if ev.event ~= "ModeChanged" or vim.v.event.new_mode ~= "n" then
        dismiss()
      end
    end,
  })
  api.nvim_create_autocmd("User", { group = group, pattern = "MCursorChanged", callback = refresh })
  api.nvim_create_autocmd("WinNew", {
    group = group,
    callback = function()
      if card then
        vim.schedule(function()
          if card and blocked() then
            dismiss()
          end
        end)
      end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      visible[ev.buf] = nil
    end,
  })
  for key, step in pairs({ ["]D"] = 1, ["[D"] = -1 }) do
    local original = vim.fn.maparg(key, "n", false, true).callback
    vim.keymap.set("n", key, function()
      if not card or not api.nvim_win_is_valid(card.win) or #card.items < 2 then
        return original()
      end
      local items, index = card.items, card.index
      dismiss()
      show(items, (index - 1 + step * vim.v.count1) % #items + 1)
    end, { desc = step == 1 and "Next Card / Last Diagnostic" or "Previous Card / First Diagnostic" })
  end
end

return M
