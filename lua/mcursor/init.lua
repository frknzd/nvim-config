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
end

local function set_phase(phase)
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

local function search(pattern, flags)
  vim.fn.setreg("/", pattern)
  vim.o.hlsearch = true
  vim.fn.search(pattern, flags or "w")
end

--- <C-n>: keep the main cursor's match as a cursor and move to the next match of the word
--- (Normal) or of the selected text (Visual). Like Ctrl-D in VS Code; hlsearch previews the rest.
function M.next_match()
  local mode = api.nvim_get_mode().mode
  if mode == "v" or mode == "V" or mode == "\22" then
    local text = table.concat(vim.fn.getregion(vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode }), "\n")
    api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
    local start = vim.fn.getpos("'<")
    api.nvim_win_set_cursor(0, { start[2], start[3] - 1 })
    M.place()
    search("\\V" .. vim.fn.escape(text, "\\"):gsub("\n", "\\n"))
    return
  end
  local word = vim.fn.expand("<cword>")
  if word == "" then
    return
  end
  local pattern = "\\V\\<" .. vim.fn.escape(word, "\\") .. "\\>"
  if vim.fn.getreg("/") ~= pattern or not M.active() then
    -- First <C-n>: start on the word itself.
    vim.fn.search(pattern, "bcW", vim.fn.line("."))
  end
  M.place()
  search(pattern)
end

--- <C-x>: skip the main cursor's match, move to the next one without leaving a cursor.
function M.skip_match()
  local pattern = vim.fn.getreg("/")
  if pattern ~= "" then
    vim.fn.search(pattern, "w")
  end
end

function M._placed()
  set_phase("place")
end

--- Native keys, then Place: Q disables 'follow' but v_Q, zq and gQ may enable it. <Cmd> runs right
--- after the keys, in order with whatever is typed next (a vim.schedule could run after it).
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
      if ev.data and ev.data.changed and M.phase() == "place" then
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
