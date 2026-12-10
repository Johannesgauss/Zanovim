-- ============================================================================
-- Optional Module: Markdown WebView (lua/modules/markdown_webview.lua)
-- ============================================================================
-- Launches a 100% offline standalone GTK3/WebKit2 Markdown preview window
-- with GitHub-dark CSS, native MathML math, offline Mermaid diagrams, and
-- live-reload on save.
-- Controlled via `markdown_webview = true/false` in features.conf.
-- ============================================================================
local M = {}

M.name = "markdown_webview"
M.plugins = {}

local active_job = nil
local active_file = nil
local prewarm_jobs = {}
local kitty_sessions = {}
local kitty_buf_to_session = {}

local function get_script_path()
    return vim.fs.joinpath(vim.fn.stdpath("config"), "scripts", "md_webview.py")
end

local function resolve_target(filepath)
    local target = filepath
    if not target or target == "" then
        local buf = vim.api.nvim_get_current_buf()
        target = vim.api.nvim_buf_get_name(buf)
        if target == "" then
            vim.notify("Save the buffer to a .md file before opening Markdown preview.", vim.log.levels.WARN)
            return nil
        end
        if vim.bo[buf].modified and vim.bo[buf].modifiable and not vim.bo[buf].readonly then
            vim.cmd("silent! update")
        end
    end

    target = vim.fn.fnamemodify(target, ":p")
    if vim.fn.filereadable(target) ~= 1 then
        vim.notify("Markdown file not found: " .. target, vim.log.levels.ERROR)
        return nil
    end

    local script = get_script_path()
    if vim.fn.filereadable(script) ~= 1 then
        vim.notify("WebView script not found: " .. script, vim.log.levels.ERROR)
        return nil
    end

    if vim.fn.executable("python3") ~= 1 then
        vim.notify("python3 is required for Markdown WebView.", vim.log.levels.ERROR)
        return nil
    end

    return target, script
end

function M.close()
    if active_job then
        pcall(vim.fn.jobstop, active_job)
        active_job = nil
        active_file = nil
    end
end

function M.open(filepath)
    if vim.g.tty_mode then
        vim.notify("Markdown WebView is unavailable in TTY mode.", vim.log.levels.WARN)
        return
    end

    local target, script = resolve_target(filepath)
    if not target then
        return
    end

    M.close()

    local stderr_lines = {}
    local job_id = vim.fn.jobstart({ "python3", script, "--mode", "gtk", target }, {
        stderr_buffered = true,
        on_stderr = function(_, data)
            if type(data) == "table" then
                for _, line in ipairs(data) do
                    if line and line ~= "" then
                        table.insert(stderr_lines, line)
                    end
                end
            end
        end,
        on_exit = function(id, code)
            if active_job == id then
                active_job = nil
                active_file = nil
            end
            if code ~= 0 and code ~= 143 and code ~= 130 and #stderr_lines > 0 then
                vim.schedule(function()
                    vim.notify(
                        "Markdown WebView exited (" .. code .. "): " .. table.concat(stderr_lines, "\n"),
                        vim.log.levels.ERROR
                    )
                end)
            end
        end,
    })

    if job_id <= 0 then
        vim.notify("Failed to launch Markdown WebView process.", vim.log.levels.ERROR)
        return
    end

    active_job = job_id
    active_file = target
    vim.notify("Markdown WebView opened: " .. vim.fn.fnamemodify(target, ":t"), vim.log.levels.INFO)
end

function M.toggle(filepath)
    local target = filepath
    if not target or target == "" then
        target = vim.api.nvim_buf_get_name(0)
    end
    target = target ~= "" and vim.fn.fnamemodify(target, ":p") or ""

    if active_job and (target == "" or active_file == target) then
        M.close()
        vim.notify("Markdown WebView closed", vim.log.levels.INFO)
        return
    end

    M.open(filepath)
end

local function write_win_pos(session)
    if session.win and vim.api.nvim_win_is_valid(session.win) then
        local p = vim.api.nvim_win_get_position(session.win)
        local r = p[1] + 1
        local c = p[2] + 1
        local w = vim.api.nvim_win_get_width(session.win)
        local h = vim.api.nvim_win_get_height(session.win)
        local f = io.open(session.pos_file, "w")
        if f then
            f:write(string.format("%d,%d,%d,%d\n", c, r, w, h))
            f:close()
        end
        return c, r, w, h
    end
    return 1, 1, 80, 24
end

local function destroy_kitty_session(session)
    if not session then
        return
    end
    kitty_sessions[session.target] = nil
    if session.term_buf then
        kitty_buf_to_session[session.term_buf] = nil
    end
    if session.sync_group then
        pcall(vim.api.nvim_del_augroup_by_id, session.sync_group)
        session.sync_group = nil
    end
    if session.job_id and session.job_id > 0 then
        pcall(vim.api.nvim_chan_send, session.job_id, "Q")
        pcall(vim.fn.jobstop, session.job_id)
        session.job_id = nil
    end
    if session.pos_file then
        pcall(os.remove, session.pos_file)
    end
    if session.term_buf and vim.api.nvim_buf_is_valid(session.term_buf) then
        pcall(vim.api.nvim_buf_delete, session.term_buf, { force = true })
    end
end

local function hide_kitty_session(session, switch_back)
    if not session or not session.visible then
        return
    end
    session.visible = false
    if session.job_id and session.job_id > 0 then
        pcall(vim.api.nvim_chan_send, session.job_id, "H")
    end
    if switch_back and session.win and vim.api.nvim_win_is_valid(session.win) then
        if vim.api.nvim_win_get_buf(session.win) == session.term_buf then
            if session.orig_buf and vim.api.nvim_buf_is_valid(session.orig_buf) then
                vim.api.nvim_win_set_buf(session.win, session.orig_buf)
            end
        end
        if session.saved_wo then
            vim.wo[session.win].number = session.saved_wo.number
            vim.wo[session.win].relativenumber = session.saved_wo.relativenumber
            vim.wo[session.win].signcolumn = session.saved_wo.signcolumn
        end
    end
    vim.cmd("stopinsert")
end

function M.open_kitty(filepath)
    if vim.g.tty_mode then
        vim.notify("Markdown Kitty preview is unavailable in TTY mode.", vim.log.levels.WARN)
        return
    end

    -- If currently focused on a Kitty preview buffer, toggle back to editing in the same window
    local cur_buf = vim.api.nvim_get_current_buf()
    local cur_session = kitty_buf_to_session[cur_buf]
    if cur_session then
        hide_kitty_session(cur_session, true)
        return
    end

    local target, script = resolve_target(filepath)
    if not target then
        return
    end

    local orig_win = vim.api.nvim_get_current_win()
    local orig_buf = vim.api.nvim_get_current_buf()
    local existing = kitty_sessions[target]

    -- Toggle off if already visible
    if existing and existing.visible then
        hide_kitty_session(existing, true)
        return
    end

    -- Instant zero-delay re-show if persistent GPU session is still alive
    if
        existing
        and existing.job_id
        and existing.job_id > 0
        and existing.term_buf
        and vim.api.nvim_buf_is_valid(existing.term_buf)
    then
        existing.win = orig_win
        existing.orig_buf = orig_buf
        existing.saved_wo = {
            number = vim.wo[orig_win].number,
            relativenumber = vim.wo[orig_win].relativenumber,
            signcolumn = vim.wo[orig_win].signcolumn,
        }
        vim.api.nvim_win_set_buf(orig_win, existing.term_buf)
        vim.wo[orig_win].number = false
        vim.wo[orig_win].relativenumber = false
        vim.wo[orig_win].signcolumn = "no"
        write_win_pos(existing)
        existing.visible = true
        pcall(vim.api.nvim_chan_send, existing.job_id, "S")
        vim.cmd("stopinsert")
        return
    end

    -- Cold start: create persistent hidden-capable term_buf kept in Normal mode
    local saved_wo = {
        number = vim.wo[orig_win].number,
        relativenumber = vim.wo[orig_win].relativenumber,
        signcolumn = vim.wo[orig_win].signcolumn,
    }

    local term_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[term_buf].bufhidden = "hide"
    vim.api.nvim_win_set_buf(orig_win, term_buf)
    vim.wo[orig_win].number = false
    vim.wo[orig_win].relativenumber = false
    vim.wo[orig_win].signcolumn = "no"

    local shm_dir = vim.fn.isdirectory("/dev/shm") == 1 and "/dev/shm" or "/tmp"
    local pos_file = string.format("%s/md_kitty_pos_%d_%d", shm_dir, vim.fn.getpid(), term_buf)

    local session = {
        target = target,
        term_buf = term_buf,
        job_id = nil,
        pos_file = pos_file,
        sync_group = nil,
        win = orig_win,
        orig_buf = orig_buf,
        saved_wo = saved_wo,
        visible = true,
    }
    kitty_sessions[target] = session
    kitty_buf_to_session[term_buf] = session

    local win_col, win_row, win_w, win_h = write_win_pos(session)

    -- Keep buffer in Normal mode so ALL <leader> bindings (<leader>n, <leader>e, <leader>mk, etc.) work natively!
    local function forward(seq)
        return function()
            if session.job_id and session.job_id > 0 then
                pcall(vim.api.nvim_chan_send, session.job_id, seq)
            end
        end
    end

    local nav_maps = {
        ["j"] = "j",
        ["k"] = "k",
        ["d"] = "d",
        ["u"] = "u",
        ["g"] = "g",
        ["G"] = "G",
        ["r"] = "r",
        ["<Down>"] = "\x1b[B",
        ["<Up>"] = "\x1b[A",
        ["<PageDown>"] = "\x1b[6~",
        ["<PageUp>"] = "\x1b[5~",
        ["<ScrollWheelDown>"] = "j",
        ["<ScrollWheelUp>"] = "k",
    }
    for lhs, seq in pairs(nav_maps) do
        vim.keymap.set("n", lhs, forward(seq), { buffer = term_buf, nowait = true, silent = true })
    end

    -- 'i', 'q', and '<Esc>' flip the SAME window cleanly back to editing orig_buf
    for _, back_key in ipairs({ "i", "q", "<Esc>" }) do
        vim.keymap.set("n", back_key, function()
            hide_kitty_session(session, true)
        end, { buffer = term_buf, nowait = true, silent = true })
    end

    -- Prevent accidental Terminal-Insert mode in the preview buffer
    for _, noop_key in ipairs({ "a", "I", "A", "o", "O", "c", "C", "s", "S" }) do
        vim.keymap.set("n", noop_key, "<Nop>", { buffer = term_buf, nowait = true, silent = true })
    end

    local sync_group = vim.api.nvim_create_augroup("MarkdownKittyWin_" .. term_buf, { clear = true })
    session.sync_group = sync_group

    vim.api.nvim_create_autocmd({ "WinResized", "WinScrolled", "VimResized" }, {
        group = sync_group,
        callback = function()
            if session.visible and session.win and vim.api.nvim_win_is_valid(session.win) then
                if vim.api.nvim_win_get_buf(session.win) == term_buf then
                    write_win_pos(session)
                end
            end
        end,
    })

    vim.api.nvim_create_autocmd("BufWinLeave", {
        group = sync_group,
        buffer = term_buf,
        callback = function()
            if session.visible then
                hide_kitty_session(session, false)
            end
        end,
    })

    local job_id = vim.fn.termopen({ "python3", script, "--mode", "kitty", target }, {
        env = {
            NVIM_PID = tostring(vim.fn.getpid()),
            NVIM_WIN_COL = tostring(win_col),
            NVIM_WIN_ROW = tostring(win_row),
            NVIM_WIN_WIDTH = tostring(win_w),
            NVIM_WIN_HEIGHT = tostring(win_h),
            NVIM_WIN_POS_FILE = pos_file,
        },
        on_exit = function(_, code)
            vim.schedule(function()
                local was_visible = session.visible
                if was_visible and session.win and vim.api.nvim_win_is_valid(session.win) then
                    if vim.api.nvim_win_get_buf(session.win) == term_buf and vim.api.nvim_buf_is_valid(session.orig_buf) then
                        vim.api.nvim_win_set_buf(session.win, session.orig_buf)
                    end
                    if session.saved_wo then
                        vim.wo[session.win].number = session.saved_wo.number
                        vim.wo[session.win].relativenumber = session.saved_wo.relativenumber
                        vim.wo[session.win].signcolumn = session.saved_wo.signcolumn
                    end
                end
                kitty_sessions[target] = nil
                kitty_buf_to_session[term_buf] = nil
                pcall(os.remove, pos_file)
                if session.sync_group then
                    pcall(vim.api.nvim_del_augroup_by_id, session.sync_group)
                end
                if vim.api.nvim_buf_is_valid(term_buf) then
                    pcall(vim.api.nvim_buf_delete, term_buf, { force = true })
                end
                if code ~= 0 and code ~= 143 and code ~= 130 then
                    vim.notify("Markdown Kitty preview exited with code " .. code, vim.log.levels.ERROR)
                end
            end)
        end,
    })

    if job_id <= 0 then
        destroy_kitty_session(session)
        if vim.api.nvim_win_is_valid(orig_win) and vim.api.nvim_buf_is_valid(orig_buf) then
            vim.api.nvim_win_set_buf(orig_win, orig_buf)
            vim.wo[orig_win].number = saved_wo.number
            vim.wo[orig_win].relativenumber = saved_wo.relativenumber
            vim.wo[orig_win].signcolumn = saved_wo.signcolumn
        end
        vim.notify("Failed to start Markdown Kitty preview.", vim.log.levels.ERROR)
        return
    end

    session.job_id = job_id
    -- Stay in Normal mode (explicitly stopinsert in case term_auto_insert autocmd fired)
    vim.schedule(function()
        if vim.api.nvim_get_current_buf() == term_buf then
            vim.cmd("stopinsert")
        end
    end)
end

function M.prewarm(filepath)
    if vim.g.tty_mode or vim.fn.executable("python3") ~= 1 then
        return
    end
    local script = get_script_path()
    if vim.fn.filereadable(script) ~= 1 then
        return
    end
    if not filepath or filepath == "" or vim.fn.filereadable(filepath) ~= 1 then
        return
    end

    local target = vim.fn.fnamemodify(filepath, ":p")
    if prewarm_jobs[target] then
        pcall(vim.fn.jobstop, prewarm_jobs[target])
        prewarm_jobs[target] = nil
    end

    local job_id = vim.fn.jobstart({ "python3", script, "--snapshot-only", target }, {
        on_exit = function(id)
            if prewarm_jobs[target] == id then
                prewarm_jobs[target] = nil
            end
        end,
    })
    if job_id > 0 then
        prewarm_jobs[target] = job_id
    end
end

M.actions = {
    ["markdown_webview:toggle"] = function()
        M.toggle()
    end,
    ["markdown_webview:kitty"] = function()
        M.open_kitty()
    end,
}

function M.setup()
    vim.api.nvim_create_user_command("MarkdownWebview", function(opts)
        local arg = opts.args ~= "" and opts.args or nil
        M.toggle(arg)
    end, {
        nargs = "?",
        complete = "file",
        desc = "Toggle offline GTK/WebKit2 Markdown WebView preview",
    })

    vim.api.nvim_create_user_command("MarkdownKitty", function(opts)
        local arg = opts.args ~= "" and opts.args or nil
        M.open_kitty(arg)
    end, {
        nargs = "?",
        complete = "file",
        desc = "Open cached PNG Markdown preview in Kitty graphics protocol",
    })

    local group = vim.api.nvim_create_augroup("MarkdownWebviewCleanup", { clear = true })
    vim.api.nvim_create_autocmd({ "BufReadPost", "BufWritePost" }, {
        group = group,
        pattern = { "*.md", "*.markdown" },
        callback = function(ev)
            M.prewarm(vim.api.nvim_buf_get_name(ev.buf))
        end,
    })
    vim.api.nvim_create_autocmd("VimLeavePre", {
        group = group,
        callback = function()
            M.close()
            for _, session in pairs(kitty_sessions) do
                destroy_kitty_session(session)
            end
            for target, id in pairs(prewarm_jobs) do
                pcall(vim.fn.jobstop, id)
                prewarm_jobs[target] = nil
            end
        end,
    })
end

return M
