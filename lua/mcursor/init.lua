-- Native multicursor (:h mcursor) as two phases you can see:
--
--   Place  ('nofollow')  only the main cursor moves; dropped cursors stay put.  Dotted silver.
--   Edit   ('follow')    motions (w, f,, $ ...) move every cursor.               Solid white.
--
-- Edits always happen at every cursor (and the main one), live as you type. The first edit
-- (or entering Insert mode) switches Place -> Edit; so does <Esc>. <Esc> in Edit clears the cursors. Adding cursors
-- (<C-q>, <C-n>) goes back to Place.
--
-- Colours: MCursorPlace / MCursorEdit (colors/groove.lua); lua/termcursors puts the current one
-- on MCursor, which Neovim's TUI sends to kitty (and termcursors itself inside tmux).
local M = {}
local api = vim.api

M.ns = api.nvim_create_namespace("nvim.multicursor")

--- Does the buffer have multicursors?
function M.active(buf)
  return #api.nvim_buf_get_extmarks(buf or 0, M.ns, 0, -1, { limit = 1 }) > 0
end

--- "place", "edit", or nil without cursors.
function M.phase(buf)
  buf = buf or 0
  if not M.active(buf) then
    return nil
  end
  return vim.bo[buf].follow and "edit" or "place"
end

--- Highlight group for the current phase.
function M.group()
  return M.phase() == "place" and "MCursorPlace" or "MCursorEdit"
end

local function changed()
  require("termcursors").refresh_highlight()
  -- CmdAtom runs after every command, including navigation inside a diagnostic card.
  local active = M.active()
  if active ~= (vim.b.mcursor_active == true) then
    vim.b.mcursor_active = active
    api.nvim_exec_autocmds("User", { pattern = "MCursorChanged" })
  end
end

-- Set by the native placing commands until their action has finished (see CmdAtom below).
local pending_place = false

local function set_phase(phase)
  pending_place = false
  vim.bo.follow = phase == "edit"
  changed()
end

--- Add a cursor at the main cursor's position (no-op if one is there already), in Place.
function M.place()
  local row, col = unpack(api.nvim_win_get_cursor(0))
  if #api.nvim_buf_get_extmarks(0, M.ns, { row - 1, col }, { row - 1, col }, { limit = 1 }) == 0 then
    api.nvim_buf_set_extmark(0, M.ns, row - 1, col, {})
  end
  set_phase("place")
end

function M.clear()
  api.nvim_buf_clear_namespace(0, M.ns, 0, -1)
  vim.bo.follow = false
  changed()
end

--- Start column (0-based) of a match of `pattern` covering the cursor, or nil.
local function match_at_cursor(pattern)
  local col = api.nvim_win_get_cursor(0)[2]
  local line = api.nvim_get_current_line()
  local from = 0
  while from <= #line do
    local ok, m = pcall(vim.fn.matchstrpos, line, pattern, from)
    if not ok or m[2] == -1 or m[2] > col then
      return nil
    end
    if col < m[3] or (m[2] == m[3] and col == m[2]) then
      return m[2]
    end
    from = math.max(m[3], m[2] + 1)
  end
end

--- The pattern <C-n> follows from the cursor: the highlighted search when the cursor is on one of
--- its matches, else the word under the cursor (keywords whole-word, anything else literally).
local function pattern_at_cursor()
  local search = vim.fn.getreg("/")
  if vim.v.hlsearch == 1 and search ~= "" then
    local start = match_at_cursor(search)
    if start then
      return search, start
    end
  end
  local word = vim.fn.expand("<cword>")
  if word == "" then
    return nil
  end
  local escaped = vim.fn.escape(word, "\\")
  local pattern = vim.fn.match(word, "^\\k\\+$") == 0 and ("\\V\\<" .. escaped .. "\\>") or ("\\V" .. escaped)
  -- expand('<cword>') looks ahead across whitespace; don't drop a cursor there.
  local start = match_at_cursor(pattern)
  if start then
    return pattern, start
  end
end

--- Keep a cursor at the main cursor's match (`start` col) and move to the next match of `pattern`.
local function keep_and_next(pattern, start)
  local row = api.nvim_win_get_cursor(0)[1]
  if start then
    api.nvim_win_set_cursor(0, { row, start })
  end
  local here = api.nvim_win_get_cursor(0)
  local ok, target = pcall(vim.fn.searchpos, pattern, "nw")
  if not ok or target[1] == 0 or (target[1] == here[1] and target[2] - 1 == here[2]) then
    vim.notify("Multicursor: no other match", vim.log.levels.INFO)
    return
  end
  M.place()
  vim.fn.setreg("/", pattern)
  vim.v.hlsearch = 1
  api.nvim_win_set_cursor(0, { target[1], target[2] - 1 })
end

--- <C-n>: keep the main cursor's match as a cursor and move to the next match: of the selected text
--- (Visual), of the highlighted search when on one of its matches, else of the word under the
--- cursor. Like Ctrl-D in VS Code; hlsearch previews the rest.
function M.next_match()
  local mode = api.nvim_get_mode().mode
  if mode == "v" or mode == "V" or mode == "\22" then
    local text = table.concat(vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode }), "\n")
    -- Leave Visual mode without consuming any keys queued after <C-n>.
    vim.cmd.normal({ args = { vim.keycode("<Esc>") }, bang = true })
    local start = vim.fn.getpos("'<")
    api.nvim_win_set_cursor(0, { start[2], start[3] - 1 })
    local literal = vim.fn.escape(text, "\\"):gsub("\n", "\\n")
    keep_and_next("\\V" .. literal)
    return
  end
  local pattern, start = pattern_at_cursor()
  if pattern then
    keep_and_next(pattern, start)
  end
end

--- <C-x>: skip the main cursor's match, move to the next one without leaving a cursor.
function M.skip_match()
  local pattern = vim.fn.getreg("/")
  if pattern ~= "" then
    pcall(vim.fn.search, pattern, "w")
  end
end

function M._placed()
  set_phase("place")
  pending_place = true
end

--- Native keys, then Place. Q disables 'follow', but v_Q, zq and gQ enable it, and may do so after
--- the keys ran, so Place is set twice: right after the keys (<Cmd>, in order with what is typed
--- next) and again when the action has finished (CmdAtom), unless the phase was changed on purpose
--- in between (<Esc>, Insert mode, <leader>mf).
local function placing(keys)
  return function()
    return keys .. "<Cmd>lua require('mcursor')._placed()<CR>"
  end
end

--- <Esc> in Normal mode: Place -> Edit, Edit -> clear cursors (and hlsearch); without cursors it
--- keeps its previous behaviour (LazyVim: clear hlsearch, stop snippet). Wraps the existing
--- mapping, so it is installed after the other keymaps.
function M.wrap_esc()
  local orig = vim.fn.maparg("<Esc>", "n", false, true)
  local function fallback()
    if orig.callback then
      local keys = orig.callback()
      return orig.expr == 1 and (keys or "") or ""
    end
    return orig.rhs or "<Esc>"
  end
  vim.keymap.set("n", "<Esc>", function()
    local phase = M.phase()
    if phase == "place" then
      set_phase("edit")
      return ""
    elseif phase == "edit" then
      M.clear()
    end
    return fallback()
  end, { expr = true, replace_keycodes = true, desc = "Multicursor: place -> edit -> clear / " .. (orig.desc or "Escape") })
end

local function map(mode, lhs, rhs, desc)
  vim.keymap.set(mode, lhs, rhs, { desc = desc })
end

function M.setup()
  -- Place.
  local expr = { expr = true }
  vim.keymap.set({ "n", "x" }, "<C-q>", placing("Q"), vim.tbl_extend("force", expr, { desc = "Multicursor: toggle here / one per line" }))
  map({ "n", "x" }, "<C-n>", M.next_match, "Multicursor: keep match, go to next")
  map("n", "<C-x>", M.skip_match, "Multicursor: skip match, go to next")

  -- Less frequent.
  -- zq with a search motion: every match of the last search (wrapping), or inside the selection.
  vim.keymap.set({ "n", "x" }, "<leader>m/", placing("zqn"), vim.tbl_extend("force", expr, { desc = "Cursors on every search match" }))
  map("n", "<leader>mf", function()
    set_phase(M.phase() == "edit" and "place" or "edit")
  end, "Toggle place/edit (follow motions)")
  map("n", "<leader>m]", "]C", "Next cursor")
  map("n", "<leader>m[", "[C", "Previous cursor")
  vim.keymap.set("n", "<leader>mv", placing("gQ"), vim.tbl_extend("force", expr, { desc = "Restore last cursors" }))
  map("n", "<leader>m+", "g<C-a>", "Number the cursors 1, 2, 3...")
  map("n", "<leader>mx", "2Q", "Remove cursor here")
  map("n", "<leader>mc", M.clear, "Clear cursors")

  local group = api.nvim_create_augroup("mcursor", { clear = true })
  -- The first edit switches Place -> Edit. Any action may also add/remove cursors or toggle
  -- 'follow' (Q, q=, gQ, mouse), so the colours are re-checked after every one.
  api.nvim_create_autocmd("CmdAtom", {
    group = group,
    callback = function(ev)
      if pending_place then
        pending_place = false
        vim.bo.follow = false
      elseif ev.data and ev.data.changed and M.phase() == "place" then
        vim.bo.follow = true
      end
      changed()
    end,
  })
  -- Starting to type (i, a, c, o...) is the first edit already: show it while typing.
  api.nvim_create_autocmd("InsertEnter", {
    group = group,
    callback = function()
      if M.phase() == "place" then
        set_phase("edit")
      end
    end,
  })
  api.nvim_create_autocmd({ "BufEnter", "OptionSet" }, {
    group = group,
    callback = function(ev)
      if ev.event == "BufEnter" or ev.match == "follow" then
        changed()
      end
    end,
  })

  vim.schedule(M.wrap_esc)
end

return M
