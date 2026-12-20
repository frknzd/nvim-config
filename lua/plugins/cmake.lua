-- CMake formatting on top of LazyVim's `lang.cmake` extra.
return {
  {
    "stevearc/conform.nvim",
    opts = {
      formatters_by_ft = {
        cmake = { "cmake_format" },
      },
    },
  },
}
