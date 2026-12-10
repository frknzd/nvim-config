-- The LazyVim Clojure extra loads Conjure and nvim-paredit for *every* file (LazyFile) and baleia at
-- startup. Load them only for Clojure buffers (.clj/.cljs/.cljc/.edn are all `clojure`).
-- `event` is replaced (not merged) by returning an empty list; `init` hooks stay untouched.
local no_events = function()
  return {}
end

return {
  {
    "Olical/conjure",
    event = no_events,
    ft = { "clojure" },
    -- baleia colours the Conjure log; it must be set up before the log window opens.
    dependencies = { "m00qek/baleia.nvim" },
  },
  { "m00qek/baleia.nvim", lazy = true },
  { "julienvincent/nvim-paredit", event = no_events, ft = { "clojure" } },
}
