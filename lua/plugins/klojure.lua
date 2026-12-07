vim.filetype.add({
  extension = {
    klj = "klojure",
    kljs = "klojure",
    kljc = "klojure",
  },
})

vim.api.nvim_create_autocmd("FileType", {
  pattern = "klojure",
  callback = function(event)
    vim.bo[event.buf].commentstring = "// %s"
  end,
})

return {
  {
    "neovim/nvim-lspconfig",
    opts = {
      servers = {
        klojure = {
          mason = false,
          cmd = { "klojure", "lsp" },
          filetypes = { "klojure" },
          root_markers = { "deps.klj", "deps.edn", ".git" },
        },
      },
    },
  },
}
