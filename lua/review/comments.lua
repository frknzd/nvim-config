local ipc = require("review.ipc")

local M = {}

local NS = vim.api.nvim_create_namespace("pi_review_comments")
local TAGS = { "change", "question", "nit", "keep" }

M.TAGS = TAGS
M.NS = NS

function M.load(comments_path)
  if not comments_path or vim.fn.filereadable(comments_path) == 0 then
    return {}
  end
  local parsed = ipc.read_json(comments_path)
  if type(parsed) ~= "table" then
    return {}
  end
  return parsed
end

function M.save(comments_path, items)
  return ipc.write_json(comments_path, items)
end

function M.for_file(items, rel_path, side)
  local out = {}
  for _, c in ipairs(items) do
    if c.path == rel_path and (side == nil or (c.side or "after") == side) then
      table.insert(out, c)
    end
  end
  table.sort(out, function(a, b)
    if a.startLine ~= b.startLine then
      return a.startLine < b.startLine
    end
    return (a.endLine or a.startLine) < (b.endLine or b.startLine)
  end)
  return out
end

function M.count_for_file(items, rel_path)
  local n = 0
  for _, c in ipairs(items) do
    if c.path == rel_path then
      n = n + 1
    end
  end
  return n
end

function M.find_at_line(items, rel_path, side, line)
  for idx, c in ipairs(items) do
    local s = c.side or "after"
    local e = c.endLine or c.startLine
    if c.path == rel_path and s == side and line >= c.startLine and line <= e then
      return idx, c
    end
  end
  return nil, nil
end

function M.render_buf(buf, items, rel_path, side)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  local max_line = vim.api.nvim_buf_line_count(buf)
  if max_line == 0 then
    return
  end

  local file_comments = M.for_file(items, rel_path, side)
  for _, c in ipairs(file_comments) do
    local row = math.max(0, math.min(c.startLine - 1, max_line - 1))
    local range_lbl = (c.endLine and c.endLine > c.startLine) and ("L" .. c.startLine .. "-" .. c.endLine) or ("L" .. c.startLine)
    local tag_lbl = c.tag and (" [" .. c.tag .. "]") or ""
    local virt_lines = {}
    local body_lines = vim.split(c.text or "", "\n", { plain = true })
    for i, bl in ipairs(body_lines) do
      if i == 1 then
        table.insert(virt_lines, {
          { "  ▌ " .. range_lbl .. tag_lbl .. ": ", "PiReviewCommentHeader" },
          { bl, "PiReviewCommentText" },
        })
      else
        table.insert(virt_lines, {
          { "  ▌ ", "PiReviewCommentHeader" },
          { bl, "PiReviewCommentText" },
        })
      end
    end
    vim.api.nvim_buf_set_extmark(buf, NS, row, 0, {
      sign_text = "󰆉",
      sign_hl_group = "PiReviewCommentSign",
      virt_lines = virt_lines,
      virt_lines_above = false,
      hl_mode = "combine",
    })
  end
end

function M.format_markdown(turn_id, items, note, edited_files)
  local sections = { "Review feedback for turn #" .. tostring(turn_id) .. ":" }
  if edited_files and #edited_files > 0 then
    local quoted = {}
    for _, p in ipairs(edited_files) do
      table.insert(quoted, "`" .. p .. "`")
    end
    table.insert(sections, "I manually edited: " .. table.concat(quoted, ", ") .. " (please re-read if needed).")
  end

  local order = {}
  local by_file = {}
  for _, c in ipairs(items) do
    if c.path and c.text and vim.trim(c.text) ~= "" then
      if not by_file[c.path] then
        by_file[c.path] = {}
        table.insert(order, c.path)
      end
      table.insert(by_file[c.path], c)
    end
  end

  for _, path in ipairs(order) do
    local list = by_file[path]
    table.sort(list, function(a, b)
      return a.startLine < b.startLine
    end)
    local lines = { "### `" .. path .. "`" }
    for _, c in ipairs(list) do
      local range = (c.endLine and c.endLine > c.startLine) and ("L" .. c.startLine .. "–L" .. c.endLine) or ("L" .. c.startLine)
      local side = (c.side == "before") and " (before)" or ""
      local tag = c.tag and (" [" .. c.tag .. "]") or ""
      local text = vim.trim(c.text):gsub("\r?\n", "\n  ")
      table.insert(lines, "- **" .. range .. "**" .. side .. tag .. ": " .. text)
    end
    table.insert(sections, table.concat(lines, "\n"))
  end

  if note and vim.trim(note) ~= "" then
    table.insert(sections, "### General note\n" .. vim.trim(note))
  end

  return table.concat(sections, "\n\n")
end

--- Open a floating editor to create/edit a comment. Calls on_save(comment) or on_delete().
function M.open_editor(opts)
  local existing = opts.existing
  local tag = (existing and existing.tag) or "change"
  local initial_lines = existing and vim.split(existing.text or "", "\n", { plain = true }) or { "" }

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, initial_lines)

  local width = math.max(52, math.min(80, vim.o.columns - 12))
  local height = math.max(5, math.min(12, #initial_lines + 3))
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  local range_lbl = (opts.end_line and opts.end_line > opts.start_line)
      and ("L" .. opts.start_line .. "-" .. opts.end_line)
    or ("L" .. opts.start_line)

  local function title_for(t)
    return " Comment " .. opts.path .. ":" .. range_lbl .. " [" .. t .. "]  (<C-s> save · <C-t> tag · <Esc> cancel) "
  end

  local ok_popup, popup = pcall(require, "config.popup")
  local border = ok_popup and popup.border("info") or "single"

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = row,
    col = col,
    style = "minimal",
    border = border,
    title = title_for(tag),
    title_pos = "left",
  })
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  local function cycle_tag()
    local idx = 1
    for i, t in ipairs(TAGS) do
      if t == tag then
        idx = i
        break
      end
    end
    tag = TAGS[(idx % #TAGS) + 1]
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_set_config(win, { title = title_for(tag) })
    end
  end

  local function save()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    close()
    if text == "" then
      if existing and opts.on_delete then
        opts.on_delete()
      end
      return
    end
    opts.on_save({
      id = (existing and existing.id) or tostring(vim.fn.localtime()) .. "-" .. tostring(math.random(1000, 9999)),
      path = opts.path,
      startLine = opts.start_line,
      endLine = (opts.end_line and opts.end_line > opts.start_line) and opts.end_line or nil,
      side = opts.side or "after",
      tag = tag,
      text = text,
    })
  end

  local map = function(mode, lhs, fn)
    vim.keymap.set(mode, lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  map({ "n", "i" }, "<C-s>", save)
  map("n", "<CR>", save)
  map({ "n", "i" }, "<C-t>", cycle_tag)
  map("n", "q", close)
  map("n", "<Esc>", close)
  vim.cmd("startinsert!")
end

return M
