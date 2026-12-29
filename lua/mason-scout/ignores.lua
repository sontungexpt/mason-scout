---@class mason-scout.ignores
local M = {}

local uv = vim.uv

local DATA_DIR = vim.fn.stdpath("data") .. "/mason-scout"
local FILE_PATH = DATA_DIR .. "/suppressed.mpack"


--- Suppressed languages grouped by category, e.g. { LSP = { lua = true } }.
---
--- Absence of a category (or a language within one) means suggestions are not
--- suppressed.
---@alias (private) mason-scout.ignores.State table<string, table<string, true>>

--- In-memory state, lazily loaded from disk on first use.
---@type mason-scout.ignores.State?
local state

--- Whether the in-memory state differs from what is persisted to disk.
local dirty = false

--- Whether the VimLeave autocmd is registered (done on the first change only).
local autosave = false

-- ============================================================================
-- Disk
-- ============================================================================

--- Load suppression data from disk.
---
--- A missing or empty file gives an empty map. The content is trusted, so it
--- is decoded as is. A corrupt file raises an error; use ``reset`` to recover.
---@return mason-scout.ignores.State
local function load()
    local fd = uv.fs_open(FILE_PATH, "r", 438)
    if not fd then
        return {}
    end

    local stat = uv.fs_fstat(fd)
    local content = stat and stat.size > 0 and uv.fs_read(fd, stat.size, 0)
    uv.fs_close(fd)
    if not content then
        return {}
    end

    return vim.mpack.decode(content)
end

--- Persist the current suppression state to disk.
---
--- Writes to a temp file then renames for atomicity. Creates the data
--- directory if needed. No-op when there is nothing dirty to save. An empty
--- state removes the file instead of writing an empty document.
local function save()
    if not dirty or not state then
        return
    end

    if next(state) == nil then
        uv.fs_unlink(FILE_PATH)
        dirty = false
        return
    end

    local tmp = FILE_PATH .. ".tmp"
    local fd = uv.fs_open(tmp, "w", 438)
    if not fd then
        -- Usually the data directory is missing (first save): create it, retry once
        uv.fs_mkdir(DATA_DIR, 493)
        fd = uv.fs_open(tmp, "w", 438)
        if not fd then
            return
        end
    end
    uv.fs_write(fd, vim.mpack.encode(state), 0)
    uv.fs_close(fd)
    uv.fs_rename(tmp, FILE_PATH)

    dirty = false
end

--- Persist in-memory state to disk. Exposed so tests can force a save.
M.save = save

-- ============================================================================
-- State
-- ============================================================================

--- Ensure in-memory state is loaded, then return it.
---@return mason-scout.ignores.State
local function ensure_state()
    local s = state
    if not s then
        s = load()
        state = s
    end
    return s
end

--- Mark the state as changed and make sure it is saved on exit.
--- The VimLeave autocmd is registered on the first change only, so sessions
--- that never change anything pay nothing.
local function mark_dirty()
    dirty = true
    if not autosave then
        autosave = true
        vim.api.nvim_create_autocmd("VimLeave", {
            group = vim.api.nvim_create_augroup("mason-scout-ignore", { clear = true }),
            callback = save,
        })
    end
end

--- Validate a category and language.
---@param category string
---@param lang string
local function validate(category, lang)
	if type(category) ~= "string" or category == "" then
		error(("invalid category: %q"):format(category), 2)
	end
	if type(lang) ~= "string" or lang == "" then
		error(("invalid lang: %q"):format(lang), 2)
	end
end

-- ============================================================================
-- Public API
-- ============================================================================

--- Return a human-readable snapshot of the current suppression state.
---@return string
M.inspect = function()
	return vim.inspect(ensure_state())
end

--- Check whether a category/language pair is suppressed.
---
--- Invalid input (nil, non-string, empty) returns ``false`` without raising an
--- error: such pairs can never be stored, so the lookup simply finds nothing.
---@param category string category name
---@param lang string language (e.g. "lua", "python")
---@return boolean true if suppressed
M.is_ignored = function(category, lang)
    local set = ensure_state()[category]
    return set ~= nil and set[lang] == true
end

--- Suppress automatic suggestions for a category/language pair.
---
--- Calling this on an already-suppressed pair is a no-op (aside from
--- re-validating the inputs).
---@param category string category name (e.g. "LSP", "Formatter", "DAP")
---@param lang string language (e.g. "lua", "python")
M.add = function(category, lang)
    validate(category, lang)

    local s = ensure_state()
    local set = s[category]
    if not set then
        s[category] = { [lang] = true }
        mark_dirty()
    elseif not set[lang] then
        set[lang] = true
        mark_dirty()
    end
end

--- Unsuppress a category/language pair, restoring automatic suggestions.
---
--- Calling this on a pair that is not suppressed is a no-op. Removing the last
--- language from a category also removes the now-empty category entry.
---@param category string category name
---@param lang string language (e.g. "lua", "python")
M.remove = function(category, lang)
    validate(category, lang)

    local s = ensure_state()
    local set = s[category]
    if set and set[lang] then
        set[lang] = nil
        if next(set) == nil then
            s[category] = nil
        end
        mark_dirty()
    end
end

--- Remove the suppression data file from disk and clear in-memory state.
---
--- After calling this, no category/language pairs are suppressed. Returns
--- ``false`` plus the error message on unexpected unlink failures.
---@return boolean ok true on success
---@return string? err error message on failure, nil on success
M.clear = function()
    local ok, err = uv.fs_unlink(FILE_PATH)
    if not ok and err and not err:find("ENOENT", 1, true) then
        return false, err
    end
    state = {} -- already known to be empty, no need to read the disk again
    dirty = false
    return true
end

return M
