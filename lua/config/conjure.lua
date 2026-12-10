-- Conjure shares one client across all Clojure extensions. Use independent
-- client states for JVM and shadow-cljs, with buffer-local port discovery.
-- Run before plugin startup so auto-REPL is disabled and the first BufEnter
-- is covered, without replacing the Clojure extra's Conjure init hook.
local M = {}

function M.setup()
  vim.g["conjure#client#clojure#nrepl#connection#auto_repl#enabled"] = false
  vim.g["conjure#client#clojure#nrepl#mapping#auto_repl_restart"] = false -- \car: no auto-REPL to restart

  local port_files = {
    jvm = { ".nrepl-port" },
    cljs = { ".shadow-cljs/nrepl.port" },
  }
  local group = vim.api.nvim_create_augroup("conjure_state_by_extension", { clear = true })

  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
    group = group,
    pattern = { "*.clj", "*.cljs", "*.cljc", "*.edn" },
    callback = function(event)
      -- Reading the shared log must not switch the active REPL. Keep one log:
      -- Conjure batches output per filetype, not per client state, so separate
      -- logs can receive results from the wrong connection during a switch.
      if vim.startswith(vim.fn.fnamemodify(event.file, ":t"), "conjure-log-") then
        return
      end
      if vim.bo[event.buf].buftype ~= "" then
        return
      end

      local state = vim.endswith(event.file, ".cljs") and "cljs" or "jvm"
      vim.b[event.buf]["conjure#client#clojure#nrepl#connection#port_files"] = port_files[state]

      -- The client state is global; reassert it when entering another buffer.
      if vim.g.conjure_state_key ~= state then
        vim.g.conjure_state_key = state
        vim.cmd("ConjureClientState " .. state)
      end
    end,
  })
end

return M
