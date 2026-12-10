local compat_applied = false

-- Guard for legacy `nvim-treesitter` master branch still on disk before `:Lazy sync` pulls `main`.
-- Once `main` is checked out, `query_predicates.lua` no longer exists and this is a complete no-op.
local function apply_legacy_master_compat()
  if compat_applied then
    return
  end
  local legacy_file = vim.fs.joinpath(
    vim.fn.stdpath("data"),
    "lazy",
    "nvim-treesitter",
    "lua",
    "nvim-treesitter",
    "query_predicates.lua"
  )
  local uv = vim.uv or vim.loop
  if not (uv and uv.fs_stat(legacy_file)) then
    return
  end
  compat_applied = true

  local function wrap_match_handler(handler)
    return function(match, pattern, bufnr, pred, metadata)
      local proxy_match = setmetatable({}, {
        __index = function(_, k)
          local v = match[k]
          if type(v) == "table" and not getmetatable(v) then
            return v[1]
          end
          return v
        end,
        __newindex = match,
      })
      return handler(proxy_match, pattern, bufnr, pred, metadata)
    end
  end

  if vim.treesitter.query then
    local orig_add_directive = vim.treesitter.query.add_directive
    vim.treesitter.query.add_directive = function(name, handler, opts)
      if opts and opts.all == false then
        handler = wrap_match_handler(handler)
      end
      return orig_add_directive(name, handler, opts)
    end

    local orig_add_predicate = vim.treesitter.query.add_predicate
    vim.treesitter.query.add_predicate = function(name, handler, opts)
      if opts and opts.all == false then
        handler = wrap_match_handler(handler)
      end
      return orig_add_predicate(name, handler, opts)
    end
  end

  if vim.treesitter.get_node_text then
    local orig_get_node_text = vim.treesitter.get_node_text
    vim.treesitter.get_node_text = function(node, source, opts)
      if type(node) == "table" and not getmetatable(node) then
        node = node[1]
      end
      if not node then
        return ""
      end
      return orig_get_node_text(node, source, opts)
    end
  end

  if vim.treesitter.get_range then
    local orig_get_range = vim.treesitter.get_range
    vim.treesitter.get_range = function(node, source, metadata)
      if type(node) == "table" and not getmetatable(node) then
        node = node[1]
      end
      if not node then
        return { 0, 0, 0, 0, 0, 0 }
      end
      return orig_get_range(node, source, metadata)
    end
  end
end

return {
  "nvim-treesitter/nvim-treesitter",
  branch = "main",
  build = ":TSUpdate",
  event = { "BufReadPost", "BufNewFile" },
  cmd = { "TSUpdate", "TSInstall", "TSUninstall", "TSLog" },
  init = function()
    apply_legacy_master_compat()
  end,
  config = function()
    apply_legacy_master_compat()
    if compat_applied and package.loaded["nvim-treesitter.query_predicates"] then
      package.loaded["nvim-treesitter.query_predicates"] = nil
      pcall(require, "nvim-treesitter.query_predicates")
    end

    local ok_ts, ts = pcall(require, "nvim-treesitter")
    if ok_ts and type(ts.setup) == "function" then
      ts.setup({})

      local ensure_installed = { "prisma", "lua", "vim", "vimdoc", "markdown", "markdown_inline", "rust" }
      if vim.fn.executable("tree-sitter") == 1 then
        table.insert(ensure_installed, "latex")
      end

      if type(ts.install) == "function" then
        local installed = {}
        if type(ts.get_installed) == "function" then
          for _, lang in ipairs(ts.get_installed()) do
            installed[lang] = true
          end
        end
        local missing = vim.tbl_filter(function(lang)
          return not installed[lang]
        end, ensure_installed)
        if #missing > 0 then
          pcall(ts.install, missing)
        end
      end
    end

    -- Enable Neovim's native treesitter highlighting for any buffer with an installed parser
    local group = vim.api.nvim_create_augroup("UserTreesitterStart", { clear = true })
    vim.api.nvim_create_autocmd("FileType", {
      group = group,
      callback = function(ev)
        pcall(function()
          vim.treesitter.start(ev.buf)
        end)
      end,
    })

    -- Also start on the current buffer if already loaded before this config ran
    pcall(function()
      vim.treesitter.start()
    end)
  end,
}
