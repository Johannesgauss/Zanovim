-- ============================================================================
-- Inline ASCII/Unicode Mermaid Renderer (lua/ui/mermaid_ascii.lua)
-- ============================================================================
-- Renders ```mermaid code blocks as virtual lines using `mermaid-ascii`
-- when `mermaid_renderer = ascii` in options.conf (default).
-- ============================================================================
local M = {}

local ns = vim.api.nvim_create_namespace("mermaid_ascii")
local cache = {}

local function find_mermaid_blocks(bufnr)
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local blocks = {}
    local in_block = false
    local start_line = nil
    local buf_lines = {}

    for i, line in ipairs(lines) do
        if not in_block then
            if line:match("^%s*```%s*mermaid%s*$") then
                in_block = true
                start_line = i
                buf_lines = {}
            end
        else
            if line:match("^%s*```%s*$") then
                table.insert(blocks, {
                    start_line = start_line - 1,
                    end_line = i - 1,
                    source = table.concat(buf_lines, "\n"),
                })
                in_block = false
                start_line = nil
                buf_lines = {}
            else
                table.insert(buf_lines, line)
            end
        end
    end

    return blocks
end

local function apply_virt_lines(bufnr, end_line, output)
    if not vim.api.nvim_buf_is_valid(bufnr) then
        return
    end
    local virt_lines = {}
    for _, l in ipairs(vim.split(output, "\n", { plain = true })) do
        table.insert(virt_lines, { { l, "Comment" } })
    end
    while #virt_lines > 0 and virt_lines[#virt_lines][1][1] == "" do
        table.remove(virt_lines)
    end
    if #virt_lines == 0 then
        return
    end
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, end_line, 0, {
        virt_lines = virt_lines,
        virt_lines_above = false,
    })
end

function M.render_buffer(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()
    if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].filetype ~= "markdown" then
        return
    end
    if vim.b[bufnr].mermaid_ascii_disabled then
        vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
        return
    end
    if vim.fn.executable("mermaid-ascii") ~= 1 then
        return
    end

    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    local blocks = find_mermaid_blocks(bufnr)
    if #blocks == 0 then
        return
    end

    local cmd = { "mermaid-ascii", "-f", "-", "-y", "2" }
    if vim.g.tty_mode then
        table.insert(cmd, "-a")
    end

    for _, block in ipairs(blocks) do
        local source = block.source
        if vim.trim(source) ~= "" then
            local key = (vim.g.tty_mode and "a:" or "u:") .. source
            if cache[key] then
                apply_virt_lines(bufnr, block.end_line, cache[key])
            else
                vim.system(cmd, { stdin = source, text = true }, function(res)
                    if res.code == 0 and res.stdout and res.stdout ~= "" then
                        cache[key] = res.stdout
                        vim.schedule(function()
                            apply_virt_lines(bufnr, block.end_line, res.stdout)
                        end)
                    end
                end)
            end
        end
    end
end

function M.toggle(bufnr)
    bufnr = bufnr or vim.api.nvim_get_current_buf()
    vim.b[bufnr].mermaid_ascii_disabled = not vim.b[bufnr].mermaid_ascii_disabled
    M.render_buffer(bufnr)
end

function M.setup()
    local group = vim.api.nvim_create_augroup("MermaidAsciiRender", { clear = true })
    vim.api.nvim_create_autocmd({ "FileType", "BufWinEnter", "InsertLeave", "TextChanged" }, {
        group = group,
        callback = function(ev)
            if vim.bo[ev.buf].filetype == "markdown" then
                M.render_buffer(ev.buf)
            end
        end,
    })

    vim.api.nvim_create_user_command("MermaidToggle", function()
        M.toggle()
    end, { desc = "Toggle inline ASCII Mermaid rendering in current buffer" })
end

return M
