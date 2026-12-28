local M = {}

--- Live configuration (merged defaults + user overrides).
---@type Config
local config = {
    ui = {
        border = "rounded",
        width = 100,
        height = 20,
        title = "Mason",
        mappings = {
            install_selected = "<CR>",
            uninstall = "X",
            toggle = "<Space>",
            reset = "R",
            suppress = "S",
            close = "q",
            up = "k",
            down = "j",
            mason = "m",
            search = "/",
            next_match = "n",
            prev_match = "N",
            clear_search = "<Esc>",
            preview_scroll_down = "<C-d>",
            preview_scroll_up = "<C-u>"
        },
    },
    excluded = {
        filetypes = {},
        buftypes = {},
    },
    detection = {
        LSP = true,
        Formatter = true,
        Linter = false,
        DAP = false,
    },
}

-- M.current is a read-only proxy over the live config table.
-- Direct writes are rejected; use config.merge() instead.
M.current = setmetatable({}, {
    __index = function(_, key)
        return config[key]
    end,
    __newindex = function()
        error("Please use config.merge() to update the config")
    end,
})

--- Deep-merge user options into the live config.
---@param opts? Config User configuration to merge in.
M.merge = function(opts)
    if opts and next(opts) then
        config = vim.tbl_deep_extend("force", config, opts)
    end
end

--- Buffers/filetypes that are always ignored, regardless of user config.
--- These are special-purpose buffers where Mason Scout should never run.
local FORCED_EXCLUDED = {
    filetypes = {
        help = true,
        terminal = true,
    },
    buftypes = {
        nofile = true,
        nvimtree = true,
        nowrite = true,
        quickfix = true,
        terminal = true,
        prompt = true,
    },
}

--- Check if a buffer should be ignored based on excluded filetypes/buftypes.
---
-- Returns true for buffers with forced-excluded filetypes or buftypes
-- (e.g. terminal, quickfix, NvimTree), as well as any user-configured
-- exclusions.
---@param bufnr integer Buffer number to check.
---@return boolean true if the buffer should be ignored.
M.should_ignore = function(bufnr)
    local excluded = config.excluded
    if not excluded then return false end

    local opts = { buf = bufnr }
    local bt = vim.api.nvim_get_option_value("buftype", opts)
    if FORCED_EXCLUDED.buftypes[bt] then
        return true
    end

    local ft = vim.api.nvim_get_option_value("filetype", opts)
    if FORCED_EXCLUDED.filetypes[ft] then
        return true
    end

    return vim.list_contains(excluded.filetypes or {}, ft)
        or vim.list_contains(excluded.buftypes or {}, bt)
end

return M
