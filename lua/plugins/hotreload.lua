-- Reload visible buffers when their files change on disk (fs_event watchers).
return {
  {
    "diogo464/hotreload.nvim",
    event = "VeryLazy",
    opts = {},
  },
}
