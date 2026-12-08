local opt = vim.opt
local uv = vim.uv or vim.loop

-- Automatically ensure user bin directories are in PATH across all environments (rg, fd, etc.)
local home = vim.env.HOME or vim.env.USERPROFILE or vim.fn.expand("~")
local is_win = uv and uv.os_uname().sysname:find("Windows") ~= nil or package.config:sub(1, 1) == "\\"
local path_sep = is_win and ";" or ":"
local current_path = vim.env.PATH or ""
local standard_bin_paths = {
    home .. "/.local/bin",
    home .. "/.cargo/bin",
    home .. "/.npm-global/bin",
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/opt/local/bin",
}
for _, dir in ipairs(standard_bin_paths) do
    local st = uv and uv.fs_stat(dir)
    if st and st.type == "directory" and not string.find(current_path, dir, 1, true) then
        current_path = dir .. path_sep .. current_path
    end
end
vim.env.PATH = current_path

vim.g.mapleader = " "
vim.g.maplocalleader = " "

local function load_options_conf()
    local cfg = {
        tabstop = 8,
        shiftwidth = 8,
        expandtab = false,
        smartindent = true,
        undofile = true,
        ignorecase = true,
        smartcase = true,
        term_auto_insert = true,
        term_auto_close = true,
        timeoutlen = 250,
        ttimeoutlen = 5,
        updatetime = 1000,
        synmaxcol = 300,
        redrawtime = 1500,
        lsp_log_level = "error",
        mermaid_renderer = "ascii",
    }

    local conf_path = vim.fs.joinpath(vim.fn.stdpath("config"), "options.conf")
    if vim.fn.filereadable(conf_path) ~= 1 then
        return cfg
    end

    for _, raw_line in ipairs(vim.fn.readfile(conf_path)) do
        local line = vim.trim(raw_line)
        if line ~= "" and not line:match("^#") and not line:match("^//") then
            local key, val = line:match("^([^=]+)%s*=%s*(.+)$")
            if key and val then
                key = vim.trim(key):lower()
                if val:find("#") then
                    val = vim.split(val, "#")[1]
                end
                val = vim.trim(val)
                local lower = val:lower()
                if cfg[key] ~= nil then
                    if type(cfg[key]) == "boolean" then
                        if lower == "true" or lower == "1" or lower == "yes" or lower == "on" then
                            cfg[key] = true
                        elseif lower == "false" or lower == "0" or lower == "no" or lower == "off" then
                            cfg[key] = false
                        end
                    elseif type(cfg[key]) == "number" then
                        local num = tonumber(val)
                        if num then
                            cfg[key] = num
                        end
                    else
                        cfg[key] = lower
                    end
                end
            end
        end
    end

    return cfg
end

local user_opts = load_options_conf()

opt.splitright = true
opt.laststatus = 2
opt.number = true
opt.relativenumber = true
opt.smartindent = user_opts.smartindent
opt.tabstop = user_opts.tabstop
opt.shiftwidth = user_opts.shiftwidth
opt.expandtab = user_opts.expandtab
opt.undofile = user_opts.undofile
opt.ignorecase = user_opts.ignorecase
opt.smartcase = user_opts.smartcase

-- Prevent unbounded ~/.local/state/nvim/lsp.log growth
if vim.lsp and vim.lsp.log and type(vim.lsp.log.set_level) == "function" then
    pcall(vim.lsp.log.set_level, user_opts.lsp_log_level)
elseif vim.lsp and type(vim.lsp.set_log_level) == "function" then
    pcall(vim.lsp.set_log_level, user_opts.lsp_log_level)
end

-- Ultra-low-latency input, key-chord, and redraw tuning (matching raw Linux TTY responsiveness)
opt.timeoutlen = user_opts.timeoutlen
opt.ttimeoutlen = user_opts.ttimeoutlen
opt.updatetime = user_opts.updatetime
opt.synmaxcol = user_opts.synmaxcol
opt.redrawtime = user_opts.redrawtime

if user_opts.mermaid_renderer ~= "image" and user_opts.mermaid_renderer ~= "ascii" then
    user_opts.mermaid_renderer = "ascii"
end
vim.g.mermaid_renderer = user_opts.mermaid_renderer

-- Use Neovim's built-in clipboard provider (wl-copy/wl-paste on Wayland, xclip/xsel on X11).
-- It already runs asynchronously via detached jobstart() (~0.5ms/yank), sets --type text/plain,
-- flushes stdin reliably before exit, and avoids race conditions between consecutive yanks.
opt.clipboard = "unnamedplus"

if user_opts.term_auto_insert then
    vim.api.nvim_create_autocmd({"WinEnter", "BufWinEnter", "TermOpen"}, {
        pattern = "term://*",
        callback = function() vim.cmd("startinsert") end,
    })
end

vim.api.nvim_create_autocmd("TermOpen", {
    callback = function()
        vim.opt_local.number = false
        vim.opt_local.relativenumber = false
    end,
})

if user_opts.term_auto_close then
    vim.api.nvim_create_autocmd("TermClose", {
        callback = function()
            vim.cmd("bdelete!")
        end,
    })
end

vim.filetype.add({
  extension = {
    prisma = "prisma",
  },
})

