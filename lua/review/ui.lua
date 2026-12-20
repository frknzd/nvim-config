local comments = require("review.comments")
local ipc = require("review.ipc")

local M = {}

local active = nil

local function setup_highlights()
  local function set(name, spec)
    vim.api.nvim_set_hl(0, name, spec)
  end
  set("PiReviewTitle", { link = "Title", default = true })
  set("PiReviewMeta", { link = "Comment", default = true })
  set("PiReviewAdd", { link = "DiffAdd", default = true })
  set("PiReviewDel", { link = "DiffDelete", default = true })
  set("PiReviewReviewed", { link = "DiagnosticOk", default = true })
  set("PiReviewWarn", { link = "DiagnosticWarn", default = true })
  set("PiReviewCommentSign", { link = "DiagnosticInfo", default = true })
  set("PiReviewCommentHeader", { link = "DiagnosticInfo", default = true })
  set("PiReviewCommentText", { link = "NormalFloat", default = true })
  set("PiReviewActiveFile", { link = "CursorLine", default = true })
end

local function popup_border(role)
  local ok, popup = pcall(require, "config.popup")
  if ok then
    return popup.border(role or "info")
  end
  return "single"
end

local function file_sha256(path)
  if not path or vim.fn.filereadable(path) == 0 then
    return nil
  end
  local ok, res = pcall(function()
    local f = io.open(path, "rb")
    if not f then
      return nil
    end
    local data = f:read("*a")
    f:close()
    return vim.fn.sha256(data)
  end)
  return ok and res or nil
end

local function detect_edited_files(session)
  local edited = {}
  for _, entry in ipairs(session.manifest.files or {}) do
    if entry.postTurnHash and entry.afterPath and entry.status ~= "D" then
      local cur = file_sha256(entry.afterPath)
      if cur and cur ~= entry.postTurnHash then
        table.insert(edited, entry.path)
      end
    end
  end
  return edited
end

local function save_modified_review_buffers(session)
  local seen = {}
  for _, entry in ipairs(session.manifest.files or {}) do
    seen[vim.fn.resolve(entry.afterPath or "")] = true
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].modified then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= "" and seen[vim.fn.resolve(name)] then
        local ok, err = pcall(vim.api.nvim_buf_call, buf, function()
          vim.cmd("silent write")
        end)
        if not ok then
          vim.notify("review: failed to save " .. name .. ": " .. tostring(err), vim.log.levels.ERROR)
          return false
        end
      end
    end
  end
  return true
end

local function close_tab(session)
  if session and session.tab and vim.api.nvim_tabpage_is_valid(session.tab) then
    if #vim.api.nvim_list_tabpages() > 1 then
      pcall(vim.cmd, "tabclose " .. vim.api.nvim_tabpage_get_number(session.tab))
    end
  end
  if active == session then
    active = nil
  end
end

local function current_entry(session)
  return session.manifest.files[session.index]
end

local function refresh_sidebar(session)
  local buf = session.sidebar_buf
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local mf = session.manifest
  local lines = {}
  local line_to_idx = {}
  local hls = {}

  local function add(text, hl)
    table.insert(lines, text)
    if hl then
      table.insert(hls, { #lines - 1, 0, -1, hl })
    end
  end

  add(string.format(" Turn #%d  (+%d -%d)", mf.turnId, mf.summary.additions or 0, mf.summary.deletions or 0), "PiReviewTitle")
  local total_comments = #session.comments
  add(string.format(" %d files · %d comment%s", #mf.files, total_comments, total_comments == 1 and "" or "s"), "PiReviewMeta")
  add(string.rep("─", 32), "PiReviewMeta")

  for i, entry in ipairs(mf.files) do
    local mark = session.reviewed[entry.path] and "[x]" or "[ ]"
    local status = entry.status or "M"
    local label = entry.path
    if status == "R" and entry.oldPath then
      label = entry.oldPath .. " → " .. entry.path
    end
    local stat = string.format("+%d -%d", entry.additions or 0, entry.deletions or 0)
    if entry.binary then
      stat = "bin"
    elseif entry.oversized then
      stat = "large"
    end
    local text = string.format(" %s %s %s  %s", mark, status, label, stat)
    add(text, (i == session.index) and "PiReviewActiveFile" or (session.reviewed[entry.path] and "PiReviewReviewed" or nil))
    line_to_idx[#lines] = i

    local ccount = comments.count_for_file(session.comments, entry.path)
    if ccount > 0 then
      add(string.format("     ↳ %d comment%s", ccount, ccount == 1 and "" or "s"), "PiReviewCommentHeader")
      line_to_idx[#lines] = i
    end
  end

  if (mf.unknown and #mf.unknown > 0) or (mf.gaps and #mf.gaps > 0) then
    add("", nil)
    add(" Warnings", "PiReviewWarn")
    for _, u in ipairs(mf.unknown or {}) do
      add("  ! " .. u.path .. " (" .. (u.reason or "unknown") .. ")", "PiReviewWarn")
    end
    for _, g in ipairs(mf.gaps or {}) do
      add("  ! " .. (g.message or g.kind), "PiReviewWarn")
    end
  end

  add("", nil)
  add(string.rep("─", 32), "PiReviewMeta")
  add(" Sidebar keys (<leader>r* diff)", "PiReviewMeta")
  add(" <CR> open    m reviewed", "PiReviewMeta")
  add(" a approve    A approve+msg", "PiReviewMeta")
  add(" f feedback   x/X revert", "PiReviewMeta")
  add(" ]f/[f file   ]c/[c note", "PiReviewMeta")
  add(" q defer      ? help", "PiReviewMeta")

  session.line_to_idx = line_to_idx
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local ns = vim.api.nvim_create_namespace("pi_review_sidebar")
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(hls) do
    vim.api.nvim_buf_add_highlight(buf, ns, h[4], h[1], h[2], h[3])
  end
end

local function refresh_comments(session)
  local entry = current_entry(session)
  if not entry then
    return
  end
  comments.render_buf(session.before_buf, session.comments, entry.path, "before")
  comments.render_buf(session.after_buf, session.comments, entry.path, "after")
  refresh_sidebar(session)
end

local function show_help()
  local lines = {
    " Pi Review Mode Keymaps",
    "",
    " Inside diff buffers (normal Vim keys stay untouched!):",
    "   <leader>rc  Add comment on line (or visual range)",
    "   <leader>re  Edit comment on current line",
    "   <leader>rd  Delete comment on current line",
    "   <leader>r]  / <leader>r[  Next / prev comment",
    "   <leader>rn  / <leader>rp  Next / prev changed file",
    "   <leader>rm  Toggle file as reviewed ([x]/[ ])",
    "   <leader>ra  Approve turn & close tab",
    "   <leader>rA  Approve turn & send next instruction to Pi",
    "   <leader>rf  Send comments + optional note to Pi",
    "   <leader>rx  Revert current file to BEFORE snapshot",
    "   <leader>rX  Revert entire turn to BEFORE snapshots",
    "   <leader>rq  Close/defer tab (keeps state & comments)",
    "   <leader>r?  Show this help",
    "   ]c / [c     Native Vim diff hunk navigation",
    "",
    " Inside the sidebar (non-editable):",
    "   <CR> open · ]f/[f file · ]c/[c note · m · a/A · f · x/X · q · ?",
  }
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local w = 58
  local h = #lines + 1
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((vim.o.lines - h) / 2),
    col = math.floor((vim.o.columns - w) / 2),
    style = "minimal",
    border = popup_border("info"),
    title = " Review Help ",
    title_pos = "left",
  })
  for _, k in ipairs({ "q", "<Esc>", "?" }) do
    vim.keymap.set("n", k, function()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
    end, { buffer = buf, nowait = true, silent = true })
  end
end

local function side_of_win(session, win)
  if win == session.before_win then
    return "before"
  end
  return "after"
end

local function attach_keymaps(session, buf, is_sidebar)
  local function map(mode, lhs, fn, desc)
    vim.keymap.set(mode, lhs, fn, { buffer = buf, nowait = true, silent = true, desc = desc })
  end

  local function jump_file(delta)
    local count = #session.manifest.files
    if count == 0 then
      return
    end
    local next_idx = ((session.index - 1 + delta) % count) + 1
    M.show_file(session, next_idx)
  end

  local function jump_comment(delta)
    if #session.comments == 0 then
      vim.notify("review: no comments yet", vim.log.levels.INFO)
      return
    end
    local cur = current_entry(session)
    local ordered = {}
    for _, f in ipairs(session.manifest.files) do
      for _, c in ipairs(comments.for_file(session.comments, f.path, nil)) do
        table.insert(ordered, c)
      end
    end
    if #ordered == 0 then
      return
    end
    local cur_line = vim.api.nvim_win_get_cursor(0)[1]
    local target = ordered[1]
    if delta > 0 then
      target = ordered[1]
      for _, c in ipairs(ordered) do
        if cur and c.path == cur.path and c.startLine > cur_line then
          target = c
          break
        elseif cur and c.path ~= cur.path then
          -- Pick first comment in a later file if none remain in current.
          local ci, ti = 0, 0
          for i, f in ipairs(session.manifest.files) do
            if f.path == cur.path then
              ci = i
            end
            if f.path == c.path then
              ti = i
            end
          end
          if ti > ci then
            target = c
            break
          end
        end
      end
    else
      target = ordered[#ordered]
      for i = #ordered, 1, -1 do
        local c = ordered[i]
        if cur and c.path == cur.path and c.startLine < cur_line then
          target = c
          break
        elseif cur and c.path ~= cur.path then
          local ci, ti = 0, 0
          for j, f in ipairs(session.manifest.files) do
            if f.path == cur.path then
              ci = j
            end
            if f.path == c.path then
              ti = j
            end
          end
          if ti < ci then
            target = c
            break
          end
        end
      end
    end
    for i, f in ipairs(session.manifest.files) do
      if f.path == target.path then
        M.show_file(session, i)
        local win = (target.side == "before") and session.before_win or session.after_win
        if win and vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_set_current_win(win)
          local max_l = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
          vim.api.nvim_win_set_cursor(win, { math.max(1, math.min(target.startLine, max_l)), 0 })
        end
        break
      end
    end
  end

  local function add_comment(start_line, end_line)
    local entry = current_entry(session)
    if not entry then
      return
    end
    local side = side_of_win(session, vim.api.nvim_get_current_win())
    comments.open_editor({
      path = entry.path,
      side = side,
      start_line = start_line,
      end_line = end_line,
      on_save = function(c)
        table.insert(session.comments, c)
        comments.save(session.manifest.commentsPath, session.comments)
        refresh_comments(session)
      end,
    })
  end

  local function edit_comment()
    local entry = current_entry(session)
    if not entry then
      return
    end
    local side = side_of_win(session, vim.api.nvim_get_current_win())
    local line = vim.api.nvim_win_get_cursor(0)[1]
    local idx, existing = comments.find_at_line(session.comments, entry.path, side, line)
    if not idx then
      add_comment(line, line)
      return
    end
    comments.open_editor({
      path = entry.path,
      side = side,
      start_line = existing.startLine,
      end_line = existing.endLine,
      existing = existing,
      on_save = function(updated)
        session.comments[idx] = updated
        comments.save(session.manifest.commentsPath, session.comments)
        refresh_comments(session)
      end,
      on_delete = function()
        table.remove(session.comments, idx)
        comments.save(session.manifest.commentsPath, session.comments)
        refresh_comments(session)
      end,
    })
  end

  local function delete_comment()
    local entry = current_entry(session)
    if not entry then
      return
    end
    local side = side_of_win(session, vim.api.nvim_get_current_win())
    local line = vim.api.nvim_win_get_cursor(0)[1]
    local idx = comments.find_at_line(session.comments, entry.path, side, line)
    if not idx then
      vim.notify("review: no comment on this line", vim.log.levels.INFO)
      return
    end
    table.remove(session.comments, idx)
    comments.save(session.manifest.commentsPath, session.comments)
    refresh_comments(session)
  end

  local function send_approve(with_prompt)
    if not save_modified_review_buffers(session) then
      return
    end
    local edited = detect_edited_files(session)
    local function dispatch(follow_up)
      ipc.send(session.manifest.piSocket, {
        action = "approve",
        turnId = session.manifest.turnId,
        followUp = follow_up,
        editedFiles = edited,
      }, function(ok, resp)
        if not ok then
          vim.notify("review: approve failed: " .. vim.inspect(resp), vim.log.levels.ERROR)
          return
        end
        close_tab(session)
        local msg = follow_up and ("Turn #" .. session.manifest.turnId .. " approved & sent to Pi")
          or ("Turn #" .. session.manifest.turnId .. " approved")
        vim.notify(msg, vim.log.levels.INFO)
      end)
    end
    if with_prompt then
      vim.ui.input({ prompt = "Approve & send to Pi: " }, function(input)
        if input == nil then
          return
        end
        dispatch(vim.trim(input) ~= "" and input or nil)
      end)
    else
      dispatch(nil)
    end
  end

  local function send_feedback()
    if not save_modified_review_buffers(session) then
      return
    end
    local edited = detect_edited_files(session)
    local note_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[note_buf].buftype = "nofile"
    vim.bo[note_buf].bufhidden = "wipe"
    vim.bo[note_buf].filetype = "markdown"

    local preview = comments.format_markdown(session.manifest.turnId, session.comments, nil, edited)
    local preview_lines = vim.split(preview, "\n", { plain = true })
    local sep_marker = "<!-- --- Preview sent to Pi (lines below are read-only reference) --- -->"
    local lines = {
      "<!-- Optional general note below. Press <C-s> to send to Pi, <Esc>/q to cancel. -->",
      "",
      "",
      sep_marker,
    }
    for _, pl in ipairs(preview_lines) do
      table.insert(lines, pl)
    end
    vim.api.nvim_buf_set_lines(note_buf, 0, -1, false, lines)

    local width = math.max(64, math.min(96, vim.o.columns - 10))
    local height = math.max(10, math.min(20, #lines + 2))
    local win = vim.api.nvim_open_win(note_buf, true, {
      relative = "editor",
      width = width,
      height = height,
      row = math.floor((vim.o.lines - height) / 2),
      col = math.floor((vim.o.columns - width) / 2),
      style = "minimal",
      border = popup_border("info"),
      title = string.format(" Send Feedback to Pi (%d comment%s)  <C-s> send · <Esc> cancel ", #session.comments, #session.comments == 1 and "" or "s"),
      title_pos = "left",
    })
    vim.wo[win].wrap = true

    local function close()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
    end

    local function submit()
      local raw = vim.api.nvim_buf_get_lines(note_buf, 0, -1, false)
      local filtered = {}
      for _, l in ipairs(raw) do
        if l == sep_marker then
          break
        end
        if not l:match("^<!%-%-.*%-%->$") then
          table.insert(filtered, l)
        end
      end
      local note = vim.trim(table.concat(filtered, "\n"))
      if #session.comments == 0 and note == "" and #edited == 0 then
        vim.notify("review: nothing to send (add a comment or note first)", vim.log.levels.WARN)
        return
      end
      close()
      ipc.send(session.manifest.piSocket, {
        action = "feedback",
        turnId = session.manifest.turnId,
        comments = session.comments,
        note = note ~= "" and note or nil,
        editedFiles = edited,
      }, function(ok, resp)
        if not ok then
          vim.notify("review: feedback failed: " .. vim.inspect(resp), vim.log.levels.ERROR)
          return
        end
        close_tab(session)
        vim.notify("Sent feedback for turn #" .. session.manifest.turnId .. " to Pi", vim.log.levels.INFO)
      end)
    end

    vim.keymap.set({ "n", "i" }, "<C-s>", submit, { buffer = note_buf, nowait = true, silent = true })
    vim.keymap.set("n", "q", close, { buffer = note_buf, nowait = true, silent = true })
    vim.keymap.set("n", "<Esc>", close, { buffer = note_buf, nowait = true, silent = true })
    vim.api.nvim_win_set_cursor(win, { 2, 0 })
    vim.cmd("startinsert!")
  end

  local function revert_file(force)
    local entry = current_entry(session)
    if not entry then
      return
    end
    ipc.send(session.manifest.piSocket, {
      action = "revert_file",
      turnId = session.manifest.turnId,
      path = entry.path,
      force = force or false,
    }, function(ok, resp)
      if not ok then
        if type(resp) == "table" and resp.conflict then
          local choice = vim.fn.confirm(entry.path .. " was edited after the turn ended.\nDiscard your edits and revert?", "&Yes\n&No", 2)
          if choice == 1 then
            revert_file(true)
          end
          return
        end
        vim.notify("review: revert failed: " .. vim.inspect(resp), vim.log.levels.ERROR)
        return
      end
      vim.notify("Reverted " .. entry.path, vim.log.levels.INFO)
      pcall(vim.cmd, "checktime")
      M.show_file(session, session.index)
    end)
  end

  local function revert_turn(force)
    if not force then
      local choice = vim.fn.confirm("Revert ALL " .. #session.manifest.files .. " file(s) in turn #" .. session.manifest.turnId .. "?", "&Yes\n&No", 2)
      if choice ~= 1 then
        return
      end
    end
    ipc.send(session.manifest.piSocket, {
      action = "revert_turn",
      turnId = session.manifest.turnId,
      force = force or false,
    }, function(ok, resp)
      if not ok then
        if type(resp) == "table" and resp.conflicts and #resp.conflicts > 0 then
          local msg = "These files were edited after the turn ended:\n" .. table.concat(resp.conflicts, "\n") .. "\n\nDiscard your edits and revert all?"
          if vim.fn.confirm(msg, "&Yes\n&No", 2) == 1 then
            revert_turn(true)
          end
          return
        end
        vim.notify("review: revert turn failed: " .. vim.inspect(resp), vim.log.levels.ERROR)
        return
      end
      pcall(vim.cmd, "checktime")
      close_tab(session)
      vim.notify("Reverted turn #" .. session.manifest.turnId, vim.log.levels.INFO)
    end)
  end

  local function toggle_reviewed()
    local entry = current_entry(session)
    if not entry then
      return
    end
    session.reviewed[entry.path] = not session.reviewed[entry.path]
    refresh_sidebar(session)
  end

  local function defer_review()
    ipc.send(session.manifest.piSocket, { action = "defer", turnId = session.manifest.turnId })
    close_tab(session)
  end

  if is_sidebar then
    -- Non-editable sidebar: fast single-key actions.
    map("n", "<CR>", function()
      local line = vim.api.nvim_win_get_cursor(0)[1]
      local idx = session.line_to_idx and session.line_to_idx[line]
      if idx then
        M.show_file(session, idx)
      end
    end, "Open file diff")
    map("n", "]f", function() jump_file(1) end, "Next review file")
    map("n", "[f", function() jump_file(-1) end, "Previous review file")
    map("n", "]c", function() jump_comment(1) end, "Next review comment")
    map("n", "[c", function() jump_comment(-1) end, "Previous review comment")
    map("n", "m", toggle_reviewed, "Toggle reviewed")
    map("n", "a", function() send_approve(false) end, "Approve turn")
    map("n", "A", function() send_approve(true) end, "Approve turn & continue")
    map("n", "f", send_feedback, "Send feedback to Pi")
    map("n", "x", function() revert_file(false) end, "Revert file")
    map("n", "X", function() revert_turn(false) end, "Revert turn")
    map("n", "q", defer_review, "Defer/close review")
    map("n", "?", show_help, "Review help")
  else
    -- Diff buffers (especially editable AFTER): keep all standard Vim keys &
    -- motions (a, A, c, d, e, f, m, x, X, q, ]c/[c, etc.) completely untouched.
    map("n", "<leader>rn", function() jump_file(1) end, "Next review file")
    map("n", "<leader>rp", function() jump_file(-1) end, "Previous review file")
    map("n", "<leader>r]", function() jump_comment(1) end, "Next review comment")
    map("n", "<leader>r[", function() jump_comment(-1) end, "Previous review comment")
    map("n", "<leader>rm", toggle_reviewed, "Toggle reviewed")
    map("n", "<leader>ra", function() send_approve(false) end, "Approve turn")
    map("n", "<leader>rA", function() send_approve(true) end, "Approve turn & continue")
    map("n", "<leader>rf", send_feedback, "Send feedback to Pi")
    map("n", "<leader>rc", function()
      local line = vim.api.nvim_win_get_cursor(0)[1]
      add_comment(line, line)
    end, "Add comment")
    map("x", "<leader>rc", function()
      local s = vim.fn.line("v")
      local e = vim.fn.line(".")
      if s > e then
        s, e = e, s
      end
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
      add_comment(s, e)
    end, "Add range comment")
    map("n", "<leader>re", edit_comment, "Edit comment")
    map("n", "<leader>rd", delete_comment, "Delete comment")
    map("n", "<leader>rx", function() revert_file(false) end, "Revert file")
    map("n", "<leader>rX", function() revert_turn(false) end, "Revert turn")
    map("n", "<leader>rq", defer_review, "Defer/close review")
    map("n", "<leader>r?", show_help, "Review help")
  end
end

local function make_placeholder_buf(title, lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  pcall(vim.api.nvim_buf_set_name, buf, title)
  return buf
end

function M.show_file(session, idx)
  local entry = session.manifest.files[idx]
  if not entry then
    return
  end
  session.index = idx

  if not session.before_win or not vim.api.nvim_win_is_valid(session.before_win) then
    return
  end
  if not session.after_win or not vim.api.nvim_win_is_valid(session.after_win) then
    return
  end

  pcall(vim.api.nvim_win_call, session.before_win, function() vim.cmd("diffoff") end)
  pcall(vim.api.nvim_win_call, session.after_win, function() vim.cmd("diffoff") end)

  -- BEFORE buffer (read-only snapshot)
  local before_buf
  if entry.binary then
    before_buf = make_placeholder_buf("BEFORE://" .. entry.path, { "[binary file — diff skipped]" })
  elseif entry.unavailable then
    before_buf = make_placeholder_buf("BEFORE://" .. entry.path, { "[BEFORE snapshot unavailable: " .. entry.unavailable .. "]" })
  elseif not entry.beforeExists then
    before_buf = make_placeholder_buf("BEFORE://" .. entry.path, {})
  elseif entry.beforePath and vim.fn.filereadable(entry.beforePath) == 1 then
    before_buf = vim.fn.bufadd(entry.beforePath)
    vim.fn.bufload(before_buf)
    vim.bo[before_buf].readonly = true
    vim.bo[before_buf].modifiable = false
    vim.bo[before_buf].buftype = "nofile"
    local ft = vim.filetype.match({ filename = entry.path })
    if ft then
      vim.bo[before_buf].filetype = ft
    end
  else
    before_buf = make_placeholder_buf("BEFORE://" .. entry.path, { "[BEFORE snapshot missing]" })
  end

  -- AFTER buffer (real working-tree file, editable!)
  local after_buf
  if entry.binary then
    after_buf = make_placeholder_buf("AFTER://" .. entry.path, { "[binary file — diff skipped]" })
  elseif entry.status == "D" or vim.fn.filereadable(entry.afterPath) == 0 then
    after_buf = make_placeholder_buf("AFTER://" .. entry.path, { "[file deleted in this turn]" })
  else
    after_buf = vim.fn.bufadd(entry.afterPath)
    vim.fn.bufload(after_buf)
  end

  session.before_buf = before_buf
  session.after_buf = after_buf

  vim.api.nvim_win_set_buf(session.before_win, before_buf)
  vim.api.nvim_win_set_buf(session.after_win, after_buf)

  vim.wo[session.before_win].winbar = "%#PiReviewMeta# BEFORE (ro) · " .. entry.path
  vim.wo[session.after_win].winbar = "%#PiReviewTitle# AFTER (editable) · " .. entry.path

  if not entry.binary then
    vim.api.nvim_win_call(session.before_win, function() vim.cmd("diffthis") end)
    vim.api.nvim_win_call(session.after_win, function() vim.cmd("diffthis") end)
  end

  attach_keymaps(session, before_buf, false)
  attach_keymaps(session, after_buf, false)
  refresh_comments(session)
end

function M.open_manifest(manifest)
  setup_highlights()

  -- Replace previous active review tab if it's still around.
  if active and active.tab and vim.api.nvim_tabpage_is_valid(active.tab) then
    close_tab(active)
  end

  vim.cmd("tabnew")
  local tab = vim.api.nvim_get_current_tabpage()
  local after_win = vim.api.nvim_get_current_win()

  vim.cmd("vsplit")
  local before_win = vim.api.nvim_get_current_win()
  vim.cmd("wincmd l")
  after_win = vim.api.nvim_get_current_win()

  vim.cmd("topleft vnew")
  local sidebar_win = vim.api.nvim_get_current_win()
  local sidebar_buf = vim.api.nvim_get_current_buf()
  vim.bo[sidebar_buf].buftype = "nofile"
  vim.bo[sidebar_buf].bufhidden = "wipe"
  vim.bo[sidebar_buf].swapfile = false
  vim.bo[sidebar_buf].filetype = "pi_review"
  vim.wo[sidebar_win].number = false
  vim.wo[sidebar_win].relativenumber = false
  vim.wo[sidebar_win].signcolumn = "no"
  vim.wo[sidebar_win].wrap = false
  vim.wo[sidebar_win].winfixwidth = true
  vim.api.nvim_win_set_width(sidebar_win, 34)

  local session = {
    manifest = manifest,
    tab = tab,
    sidebar_win = sidebar_win,
    sidebar_buf = sidebar_buf,
    before_win = before_win,
    after_win = after_win,
    before_buf = nil,
    after_buf = nil,
    index = 1,
    reviewed = {},
    comments = comments.load(manifest.commentsPath),
    line_to_idx = {},
  }
  active = session

  attach_keymaps(session, sidebar_buf, true)
  refresh_sidebar(session)
  if #manifest.files > 0 then
    M.show_file(session, 1)
    if vim.api.nvim_win_is_valid(after_win) then
      vim.api.nvim_set_current_win(after_win)
    end
  end
  return true
end

function M.active()
  return active
end

return M
