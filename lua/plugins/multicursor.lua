-- Multiple cursors: https://github.com/jake-stewart/multicursor.nvim
-- Once cursors exist, use Vim normally; every cursor repeats the edit.
-- <Esc> collapses back to one cursor.
return {
  {
    "jake-stewart/multicursor.nvim",
    branch = "1.0",
    event = "VeryLazy",
    config = function()
      local mc = require("multicursor-nvim")
      mc.setup()

      local function map(mode, lhs, rhs, desc)
        vim.keymap.set(mode, lhs, rhs, { desc = desc })
      end
      local nx = { "n", "x" }

      -- Everything lives under <leader>m. Lowercase = add, uppercase = skip/reverse.

      -- Lines; counts work: 3<leader>mj adds 3 cursors below.
      map(nx, "<leader>mj", function() mc.lineAddCursor(1) end, "Add cursor below")
      map(nx, "<leader>mk", function() mc.lineAddCursor(-1) end, "Add cursor above")
      map(nx, "<leader>mJ", function() mc.lineSkipCursor(1) end, "Skip line below")
      map(nx, "<leader>mK", function() mc.lineSkipCursor(-1) end, "Skip line above")

      -- Matches of word under cursor / visual selection (like VS Code Ctrl-D).
      map(nx, "<leader>mn", function() mc.matchAddCursor(1) end, "Add next match")
      map(nx, "<leader>mN", function() mc.matchAddCursor(-1) end, "Add previous match")
      map(nx, "<leader>ms", function() mc.matchSkipCursor(1) end, "Skip next match")
      map(nx, "<leader>mS", function() mc.matchSkipCursor(-1) end, "Skip previous match")
      map(nx, "<leader>mA", mc.matchAllAddCursors, "Add cursors at all matches")

      -- Cursor on each line of a motion/selection: <leader>maip, <leader>ma3j, or V…<leader>ma.
      map(nx, "<leader>ma", mc.addCursorOperator, "Add cursor per line (motion)")

      -- Insert/append on every selected line (works in v and V, not just <C-v>).
      map("x", "<leader>mi", mc.insertVisual, "Insert on each line")
      map("x", "<leader>mI", mc.appendVisual, "Append on each line")

      -- Regex inside a visual selection.
      map("x", "<leader>m/", mc.matchCursors, "Cursors at regex matches in selection")
      map("x", "<leader>mr", mc.splitCursors, "Split selection by regex")

      -- Operator: <leader>mo{what}{where}, e.g. <leader>moiwap = word under cursor in paragraph.
      map(nx, "<leader>mo", mc.operator, "Match operator (what, where)")

      map("n", "<leader>m=", mc.alignCursors, "Align cursor columns")
      map("n", "<leader>mv", mc.restoreCursors, "Restore cleared cursors")
      -- Primary workflow: <C-q> drops a cursor here, move anywhere, <C-q> again,
      -- ... then <Esc> activates them all; edit; <Esc> clears.
      -- (<C-q> is otherwise just a <C-v> duplicate; <leader>mm kept for which-key discovery.)
      map("n", "<C-q>", mc.toggleCursor, "Drop/remove cursor here")
      map("n", "<leader>mm", mc.toggleCursor, "Drop/remove cursor here")

      -- Mouse: Ctrl+click adds/removes a cursor.
      map("n", "<C-LeftMouse>", mc.handleMouse, "Toggle cursor (mouse)")
      map("n", "<C-LeftDrag>", mc.handleMouseDrag, "Drag cursors (mouse)")
      map("n", "<C-LeftRelease>", mc.handleMouseRelease, "Release (mouse)")

      -- Only active while multiple cursors exist.
      mc.addKeymapLayer(function(layer)
        layer(nx, "<leader>mh", mc.prevCursor, { desc = "Previous cursor" })
        layer(nx, "<leader>ml", mc.nextCursor, { desc = "Next cursor" })
        layer(nx, "<leader>mx", mc.deleteCursor, { desc = "Delete cursor" })
        layer(nx, "<leader>m+", mc.sequenceIncrement, { desc = "Increment as sequence" })
        layer(nx, "<leader>m-", mc.sequenceDecrement, { desc = "Decrement as sequence" })
        layer("n", "<Esc>", function()
          if not mc.cursorsEnabled() then
            mc.enableCursors()
          else
            mc.clearCursors()
          end
        end)
      end)

      local hl = vim.api.nvim_set_hl
      hl(0, "MultiCursorCursor", { reverse = true })
      hl(0, "MultiCursorVisual", { link = "Visual" })
      hl(0, "MultiCursorSign", { link = "SignColumn" })
      hl(0, "MultiCursorMatchPreview", { link = "Search" })
      hl(0, "MultiCursorDisabledCursor", { reverse = true })
      hl(0, "MultiCursorDisabledVisual", { link = "Visual" })
      hl(0, "MultiCursorDisabledSign", { link = "SignColumn" })
    end,
  },
  {
    "folke/which-key.nvim",
    opts = { spec = { { "<leader>m", group = "multicursor", mode = { "n", "x" } } } },
  },
}
