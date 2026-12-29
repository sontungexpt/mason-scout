-- lua/mason-scout/ui.lua
--
-- Floating tabbed UI for browsing/selecting missing Mason packages.
--
-- Design:
--   * UI only renders state and collects input; business logic stays in callers
--     via handlers (install/uninstall/suppress).
--   * Recommended packages are marked with ★ and shown first.
--   * Description preview has its own scroll state (independent from list).
--   * Wrapped preview lines are cached per item/width.

local M = {}

local config = require("mason-scout.config")

local api = vim.api
local fn = vim.fn
local list_extend = table.move and function(dst, src)
    if #src > 0 then
        table.move(src, 1, #src, #dst + 1, dst)
    end
    return dst
end or vim.list_extend

local HEADER_LINES = 2
local MAX_PREVIEW_ROWS = 3
local MIN_PREVIEW_ROWS = 1
local MAX_LIST_ROWS = 8

local AUGROUP_NAME = "MasonScoutUI"
local NS = api.nvim_create_namespace("mason-scout-ui")

local HL_GROUPS = {
    MasonScoutTabActive = { link = "PmenuSel" },
    MasonScoutCursor = { link = "CursorLine" },
    MasonScoutRecommended = { link = "Special" },
}

local function setup_highlights()
    for name, opts in pairs(HL_GROUPS) do
        opts.default = true
        api.nvim_set_hl(0, name, opts)
    end
end

-- ============================================================================
-- UI (public contract)
-- ============================================================================
---@class mason-scout.ui.Item
---@field name string Package name.
---@field description string Package description.
---@field installed boolean Whether the package is installed.
---@field selected boolean Whether the item is selected.
---@field recommended boolean Whether the package is recommended.

---@class mason-scout.ui.Handlers
---@field on_install? fun(pkg_names: string[], on_done?: fun(pkg_name: string, success: boolean))
---@field on_uninstall? fun(pkg_names: string[], on_done?: fun(pkg_name: string, success: boolean))
---@field on_suppress? fun(category: string)

-- ============================================================================
-- UI (private contract)
-- ============================================================================
---@class (private) mason-scout.ui.Tab
---@field items mason-scout.ui.Item[] Rendered package rows for this category tab.
---@field total_selected integer Count of selected (and not installed) items in this tab.
---@field cursor integer Selected row index (1-based, within `items`).
---@field scroll integer Top visible row index (1-based) for the package list viewport.
---@field haystack? table[] Cached search rows ({item, text}) for case-insensitive matching.

---@class (private) mason-scout.ui.State
---@field tabs table<string, mason-scout.ui.Tab> Tabs keyed by category name.
---@field tab_order string[] Stable tab display/switch order.
---@field current_tab string Active tab name.
---@field total_selected integer Total selected packages across all tabs.
---@field search_pattern string Active lowercase search pattern (empty = no search).
---@field search_matches integer[] Matched row indexes for the active tab.
---@field search_idx integer Current index inside `search_matches`.
---@field bufnr integer Scratch buffer shown in the floating window (0 when closed).
---@field winid integer Floating window handle (0 when closed).
---@field width integer Current window width (columns).
---@field height integer Current window height (rows).
---@field label string Window title/label prefix.
---@field handlers mason-scout.ui.Handlers Caller-provided callbacks for UI actions.
---@field rows integer Visible package-list row count.
---@field preview_rows integer Visible description-preview row count.
---@field preview_item? mason-scout.ui.Item Item currently owning the preview scroll position.
---@field preview_scroll integer Top visible line index (1-based) inside preview content.
---@field preview_cache table Weak-key cache: item -> { [width] = wrapped_lines }.

---@return mason-scout.ui.State
local function new_state()
    return {
        tabs = {},
        tab_order = {},
        current_tab = nil,

        total_selected = 0,

        width = 100,
        height = 20,
        label = "",
        handlers = {},

        rows = 1,
        preview_rows = MIN_PREVIEW_ROWS,

        search_pattern = "",
        search_matches = {},
        search_idx = 0,

        bufnr = 0,
        winid = 0,

        preview_item = nil,
        preview_scroll = 1,

        -- Weak keys allow cached descriptions to be collected when their
        -- corresponding package items are no longer referenced.
        preview_cache = setmetatable({}, { __mode = "k" }),
    }
end

local state = new_state()

-- Forward declaration.
local render

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

--- Check that the UI window and buffer both exist and are valid.
---@return boolean
local function is_window_valid()
    return state.winid > 0
        and api.nvim_win_is_valid(state.winid)
        and state.bufnr > 0
        and api.nvim_buf_is_valid(state.bufnr)
end

--- Keymap table from the config.
---@return table
local function mappings()
    local ui = config.current.ui
    local maps = type(ui) == "table" and ui.mappings or nil
    return type(maps) == "table" and maps or {}
end

--- Clamp a value into [lo, hi].
---@param value number
---@param lo number
---@param hi number
---@return number
local function clamp(value, lo, hi)
    return math.max(lo, math.min(value, hi))
end

--- Convert a value to a safe display string.
---@param value any
---@return string
local function to_text(value)
    return (tostring(value or ""):gsub("[\r\n\t]", " "))
end

--- Truncate text to a display width, appending `…` when clipped.
---@param value string Raw text.
---@param width integer Max display width in cells.
---@return string
local function fit_text(value, width)
    if width <= 0 then
        return ""
    end

    -- Fast path for ASCII strings.
    if not value:find("[\128-\255]") then
        if #value <= width then
            return value
        end

        return value:sub(1, math.max(0, width - 1)) .. "…"
    end

    if fn.strdisplaywidth(value) <= width then
        return value
    end

    return fn.strcharpart(value, 0, math.max(0, width - 1)) .. "…"
end

--- Wrap a 1-based index into `[1, n]` (used for cyclic navigation).
---@param idx integer Candidate index.
---@param n integer Upper bound (count).
---@return integer
local function wrap_index(idx, n)
    return ((idx - 1) % n) + 1
end

--- Return the active tab state, if any.
---@return mason-scout.ui.Tab|nil
local function current_tab()
    return state.tabs[state.current_tab]
end

--- Invoke a callback only when it is a function (no-op otherwise).
---@param handler any
---@param ... any
local function call_handler(handler, ...)
    if type(handler) == "function" then
        handler(...)
    end
end

-- ---------------------------------------------------------------------------
-- Description preview
-- ---------------------------------------------------------------------------

--- Split text at a display-width boundary (Unicode-safe).
--- Always consumes at least one character for non-empty input.
---@param value string Input text.
---@param max_width integer Max display width for the head chunk.
---@return string head
---@return string tail
local function take_width(value, max_width)
    local count = fn.strchars(value)
    local used = 0
    local width = 0

    for i = 0, count - 1 do
        local char = fn.strcharpart(value, i, 1)
        local char_width = fn.strdisplaywidth(char)

        if used > 0 and width + char_width > max_width then
            break
        end

        used = used + 1
        width = width + char_width

        if width >= max_width then
            break
        end
    end

    if used == 0 and count > 0 then
        used = 1
    end

    return fn.strcharpart(value, 0, used),
        fn.strcharpart(value, used)
end

--- Break a long token into width-safe chunks and append them to `output`.
---@param word string Token with no whitespace.
---@param width integer Max display width per chunk.
---@param output string[] Destination line list.
local function append_long_word(word, width, output)
    while word ~= "" do
        local head, tail = take_width(word, width)

        if head == "" then
            break
        end

        output[#output + 1] = head
        word = tail
    end
end

--- Wrap description text to display width (Unicode-safe, preserves paragraphs).
---@param description string Raw description text.
---@param width integer Max display width.
---@return string[]
local function wrap_description(description, width)
    width = math.max(1, width)

    local output = {}
    local current = ""

    description = tostring(description or "")
        :gsub("\r\n", "\n")
        :gsub("\r", "\n")
        :gsub("\t", "    ")

    for paragraph in (description .. "\n"):gmatch("(.-)\n") do
        local has_word = false

        for word in paragraph:gmatch("%S+") do
            has_word = true

            if fn.strdisplaywidth(word) > width then
                if current ~= "" then
                    output[#output + 1] = current
                    current = ""
                end

                append_long_word(word, width, output)
            elseif current == "" then
                current = word
            elseif fn.strdisplaywidth(current .. " " .. word) <= width then
                current = current .. " " .. word
            else
                output[#output + 1] = current
                current = word
            end
        end

        if current ~= "" then
            output[#output + 1] = current
            current = ""
        elseif not has_word then
            output[#output + 1] = ""
        end
    end

    -- Remove unnecessary trailing blank lines.
    while #output > 1 and output[#output] == "" do
        output[#output] = nil
    end

    if #output == 0 then
        output[1] = "No description available."
    end

    return output
end

--- Return wrapped preview lines for an item (cached by item+width).
---@param item mason-scout.ui.Item Package item.
---@return string[] lines Wrapped description lines.
local function get_preview_lines(item)
    local width = math.max(1, state.width - 8)
    local cached = state.preview_cache[item]

    if cached and cached.width == width then
        return cached.lines
    end

    local description = item.description

    if description == nil or description == "" then
        description = "No description available."
    end

    local lines = wrap_description(description, width)

    state.preview_cache[item] = {
        width = width,
        lines = lines,
    }

    return lines
end

--- Build preview lines for the currently selected package.
--- Resets scrolling only when the selected item changes.
---@param item mason-scout.ui.Item
---@return string[]
local function build_preview(item)
    if state.preview_item ~= item then
        state.preview_item = item
        state.preview_scroll = 1
    end

    local lines = get_preview_lines(item)
    local max_scroll = math.max(
        1,
        #lines - state.preview_rows + 1
    )

    state.preview_scroll = clamp(
        state.preview_scroll,
        1,
        max_scroll
    )

    return lines
end

--- Scroll preview content by `delta` lines (list cursor/scroll unchanged).
---@param delta integer Positive scrolls down, negative scrolls up.
local function scroll_preview(delta)
    local tab = current_tab()

    if not tab then
        return
    end

    local item = tab.items[tab.cursor]

    if not item then
        return
    end

    local lines = build_preview(item)
    local max_scroll = math.max(
        1,
        #lines - state.preview_rows + 1
    )

    local next_scroll = clamp(
        state.preview_scroll + delta,
        1,
        max_scroll
    )

    if next_scroll == state.preview_scroll then
        return
    end

    state.preview_scroll = next_scroll
    render()
end

-- ---------------------------------------------------------------------------
-- Layout
-- ---------------------------------------------------------------------------

--- Build wrapped footer help text from configured key mappings.
---@param width integer Available window width.
---@param tab_name string|nil Active tab/category name for suppress hint.
---@return string[] lines
local function build_help(width, tab_name)
    local maps = mappings()

    local chunks = {
        maps.up .. "/" .. maps.down .. ": Move",
        maps.toggle .. ": Toggle",
        maps.reset .. ": Reset",
        maps.install_selected .. ": Install selected",
        maps.uninstall .. ": Uninstall",
        maps.close .. ": Close",
        maps.search .. ": Search",
        maps.suppress .. ": Never suggest " .. to_text(tab_name or "category"),
        maps.mason .. ": Mason UI",
        maps.preview_scroll_down .. "/" .. maps.preview_scroll_up .. ": Scroll preview",
    }

    local lines = {}
    local current = ""

    for i = 1, #chunks do
        local chunk = chunks[i]
        local candidate = current == ""
            and ("  " .. chunk)
            or (current .. "   " .. chunk)

        if current ~= ""
            and fn.strdisplaywidth(candidate) > width - 2
        then
            lines[#lines + 1] = fit_text(current, width)
            current = "  " .. chunk
        else
            current = candidate
        end
    end

    if current ~= "" then
        lines[#lines + 1] = fit_text(current, width)
    end

    return lines
end

--- Recompute window size and list/preview row counts for current terminal.
---@param max_items integer Largest item count across tabs.
local function compute_layout(max_items)
    local max_width = math.max(20, vim.o.columns - 6)
    local configured_width = tonumber(config.current.ui.width) or 100

    state.width = clamp(configured_width, 20, max_width)

    local help = build_help(state.width, state.current_tab)
    local available_height = math.max(1, vim.o.lines - 4)

    -- Header + preview dividers + help.
    local fixed_rows = HEADER_LINES + 2 + #help

    local available_content = math.max(2, available_height - fixed_rows)

    state.preview_rows = math.min(
        MAX_PREVIEW_ROWS,
        math.max(MIN_PREVIEW_ROWS, math.floor(available_content * 0.4))
    )

    state.preview_rows = math.min(
        state.preview_rows,
        math.max(MIN_PREVIEW_ROWS, available_content - 1)
    )

    local list_capacity = math.max(
        1,
        available_content - state.preview_rows
    )

    local desired_list_rows = math.min(
        math.max(max_items, 3),
        MAX_LIST_ROWS
    )

    state.rows = math.min(
        desired_list_rows,
        list_capacity
    )

    state.height = math.min(
        fixed_rows + state.preview_rows + state.rows,
        available_height
    )
end

local function window_footer(selected, count, total_all)
    local text = (" Selected: %d/%d "):format(selected or 0, count or 0)
    if #state.tab_order > 1 then
        text = (" Selected: %d/%d  Total: %d "):format(selected or 0, count or 0, total_all or 0)
    end
    return { { text, "Comment" } }
end

--- Build centered floating-window config for `nvim_open_win()`.
---@return vim.api.keyset.win_config
local function window_config()
    return {
        relative = "editor",
        width = state.width,
        height = state.height,
        col = math.floor((vim.o.columns - state.width) / 2),
        row = math.floor((vim.o.lines - state.height) / 2),
        style = "minimal",
        border = config.current.ui.border or "rounded",
        title = { { " " .. to_text(state.label) .. " ", "FloatTitle" } },
        title_pos = "center",
        footer = window_footer(0, 0, 0),
        footer_pos = "right",
    }
end

local function hl_line(line, group)
    api.nvim_buf_set_extmark(state.bufnr, NS, line, 0, {
        end_line = line + 1,
        hl_group = group,
        hl_eol = true,
    })
end

local function hl_range(line, col_start, col_end, group)
    api.nvim_buf_set_extmark(state.bufnr, NS, line, col_start, {
        end_col = col_end,
        hl_group = group,
    })
end

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

--- Render one package row (cursor, marker, recommendation, name).
---@param active boolean True when row is under the cursor.
---@param item mason-scout.ui.Item Package row data.
---@return string
local function render_row(active, item)
    local marker = item.installed and "[✓]" or (item.selected and "[x]" or "[ ]")
    local star = item.recommended and " ★" or ""
    return fit_text(
        ("  %s %s %s%s"):format(active and "›" or " ", marker, to_text(item.name), star),
        state.width
    )
end

--- Render tab bar (or single-tab label), centered.
---@return string
local function tab_bar()
    local text
    if #state.tab_order == 1 then
        text = state.current_tab
    else
        local parts = {}
        for i = 1, #state.tab_order do
            local name = state.tab_order[i]
            local label = i .. " " .. name
            parts[#parts + 1] = (name == state.current_tab) and ("[" .. label .. "]") or label
        end
        text = table.concat(parts, "     ")
    end

    local pad = math.floor((state.width - fn.strdisplaywidth(text)) / 2)
    if pad > 0 then
        text = string.rep(" ", pad) .. text
    end
    return fit_text(text, state.width)
end

--- Render full UI (header, tabs, list, preview, summary, help) into the buffer.
--- List scrolling and preview scrolling are intentionally independent.
render = function()
    if not is_window_valid() then
        return
    end

    local tab = current_tab()
    if not tab then
        return
    end

    local items = tab.items
    local rows = state.rows
    local bufnr = state.bufnr
    local item_count = #items

    tab.cursor = clamp(tab.cursor, 1, math.max(1, item_count))

    if tab.cursor < tab.scroll then
        tab.scroll = tab.cursor
    elseif tab.cursor > tab.scroll + rows - 1 then
        tab.scroll = tab.cursor - rows + 1
    end
    tab.scroll = clamp(tab.scroll, 1, math.max(1, item_count - rows + 1))

    local divider = string.rep("─", state.width)
    local help = build_help(state.width, state.current_tab)
    pcall(api.nvim_win_set_config, state.winid, {
        footer = window_footer(tab.total_selected, item_count, state.total_selected),
        footer_pos = "right",
    })

    local lines = { tab_bar(), "" }

    local last = math.min(tab.scroll + rows - 1, item_count)
    for i = tab.scroll, last do
        lines[#lines + 1] = render_row(i == tab.cursor, items[i])
    end
    for _ = 1, rows - (last - tab.scroll + 1) do
        lines[#lines + 1] = ""
    end

    local preview_start = #lines
    local selected_item = items[tab.cursor]
    lines[#lines + 1] = divider
    if selected_item then
        local preview = build_preview(selected_item)
        local first = state.preview_scroll
        for i = first, first + state.preview_rows - 1 do
            local content = preview[i]
            lines[#lines + 1] = content and fit_text("  " .. content, state.width) or ""
        end
    else
        lines[#lines + 1] = "  No package selected."
        for _ = 1, state.preview_rows - 1 do
            lines[#lines + 1] = ""
        end
    end
    lines[#lines + 1] = divider

    local help_start = #lines -- 0-based index for first help line
    list_extend(lines, help)

    vim.bo[bufnr].modifiable = true
    api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.bo[bufnr].modifiable = false

    api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)

    -- Tab bar: highlight active tab.
    if #state.tab_order == 1 then
        hl_line(0, "MasonScoutTabActive")
    else
        hl_line(0, "Comment")
        local tab_line = lines[1] or ""
        for i = 1, #state.tab_order do
            local name = state.tab_order[i]
            if name == state.current_tab then
                local label = "[" .. i .. " " .. name .. "]"
                local col = tab_line:find(label, 1, true)
                if col then
                    hl_range(0, col - 1, col - 1 + #label, "MasonScoutTabActive")
                end
                break
            end
        end
    end

    -- Package rows.
    for i = tab.scroll, last do
        local line_idx = HEADER_LINES + (i - tab.scroll) -- 0-based
        local line = lines[line_idx + 1] or ""

        if i == tab.cursor then
            hl_line(line_idx, "MasonScoutCursor")
        end

        local installed_at = line:find("[✓]", 1, true)
        if installed_at then
            hl_range(line_idx, installed_at - 1, installed_at - 1 + #"[✓]", "String")
        end

        local selected_at = line:find("[x]", 1, true)
        if selected_at then
            hl_range(line_idx, selected_at - 1, selected_at - 1 + #"[x]", "WarningMsg")
        end

        local star_at = line:find("★", 1, true)
        if star_at then
            hl_range(line_idx, star_at - 1, star_at - 1 + #"★", "MasonScoutRecommended")
        end
    end

    -- Preview dividers.
    hl_line(preview_start, "WinSeparator")
    hl_line(preview_start + state.preview_rows + 1, "WinSeparator")

    -- Footer/help.
    for i = help_start, #lines - 1 do
        hl_line(i, "Comment")
    end

    api.nvim_win_set_cursor(state.winid, { HEADER_LINES + (tab.cursor - tab.scroll + 1), 0 })
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

--- Close UI window/buffer, clear autocmds, and reset module state.
local function close_ui()
    pcall(api.nvim_del_augroup_by_name, AUGROUP_NAME)
    local win, buf = state.winid, state.bufnr
    state = new_state()
    if win > 0 and api.nvim_win_is_valid(win) then pcall(api.nvim_win_close, win, true) end
    if buf > 0 and api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
end

--- Handle terminal resize: recompute layout and rerender.
local function on_resize()
    vim.schedule(function()
        if not is_window_valid() then return end
        local max_items = 0
        for i = 1, #state.tab_order do
            local tab = state.tabs[state.tab_order[i]]
            if tab and #tab.items > max_items then max_items = #tab.items end
        end
        compute_layout(max_items)
        api.nvim_win_set_config(state.winid, window_config())
        render()
    end)
end

-- ---------------------------------------------------------------------------
-- Search
-- ---------------------------------------------------------------------------

--- Compute fuzzy matches for a tab.
---@param tab mason-scout.ui.Tab
---@param pattern string
---@return integer[]
local function find_matches(tab, pattern)
    local items = tab.items

    if pattern == "" or #items == 0 then
        return {}
    end

    -- Item names are immutable, so build the haystack once per tab.
    if not tab.haystack then
        local haystack = {}

        for i = 1, #items do
            haystack[i] = {
                name = items[i].name,
                idx = i,
            }
        end

        tab.haystack = haystack
    end

    local hits = fn.matchfuzzy(
        tab.haystack,
        pattern,
        { key = "name" }
    )

    local matches = {}

    for i = 1, #hits do
        matches[i] = hits[i].idx
    end

    return matches
end

--- Reset all search state.
local function reset_search_state()
    state.search_pattern = ""
    state.search_matches = {}
    state.search_idx = 0
end

--- Apply a search pattern to a tab.
---@param tab mason-scout.ui.Tab
---@param pattern string
local function apply_search(tab, pattern)
    state.search_pattern = pattern
    state.search_matches = find_matches(tab, pattern)
    state.search_idx = 0

    if #state.search_matches > 0 then
        state.search_idx = 1
        tab.cursor = state.search_matches[1]
    end
end

--- Start a fuzzy search.
---@param pattern string
local function start_search(pattern)
    local tab = current_tab()

    if not tab then
        return
    end

    apply_search(tab, pattern)
    render()
end

--- Move cursor to next/previous search match.
---@param step integer 1 for next, -1 for previous.
local function jump_match(step)
    local tab = current_tab()
    local count = #state.search_matches

    if not tab or count == 0 then
        return
    end

    state.search_idx = wrap_index(
        state.search_idx + step,
        count
    )

    tab.cursor = state.search_matches[state.search_idx]

    render()
end

--- Clear the current search.
local function clear_search()
    reset_search_state()
    render()
end

--- Prompt user for a search pattern (vim.ui.input / Telescope picker).
local function open_search_prompt()
    vim.ui.input({
        prompt = "Search: ",
        default = "",
    }, function(input)
        if input == nil or not is_window_valid() then
            return
        end

        local pattern = input:lower()

        if pattern == "" then
            clear_search()
            return
        end

        fn.setreg("/", input)
        start_search(pattern)
    end)
end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

--- Never suggest the current category again.
local function suppress_current_category()
    local handler = state.handlers.on_suppress

    close_ui()
    call_handler(handler, state.current_tab)
end

--- Move the package cursor up or down.
---@param delta integer
local function move_cursor(delta)
    local tab = current_tab()

    if not tab then
        return
    end

    local count = #tab.items

    if count == 0 then
        return
    end

    tab.cursor = wrap_index(tab.cursor + delta, count)
    render()
end

--- Set an item's selection state.
---@param tab mason-scout.ui.Tab
---@param item mason-scout.ui.Item
---@param value boolean
---@return boolean changed
local function set_item_selected(tab, item, value)
    if item.installed or item.selected == value then
        return false
    end

    local diff = value and 1 or -1

    item.selected = value
    tab.total_selected = tab.total_selected + diff
    state.total_selected = state.total_selected + diff

    return true
end

--- Toggle selection of the current item.
local function toggle_selected_item()
    local tab = current_tab()
    local item = tab and tab.items[tab.cursor]
    if item and set_item_selected(tab, item, not item.selected) then render() end
end

--- Select/deselect all selectable items in the current tab.
---@param value boolean
local function set_all_selected(value)
    local tab = current_tab()
    if not tab then return end
    local changed = false
    for i = 1, #tab.items do
        if set_item_selected(tab, tab.items[i], value) then changed = true end
    end
    if changed then render() end
end

--- Uninstall the current item (if installed) via handler, then sync UI state.
local function uninstall_current_item()
    local tab = current_tab()

    if not tab then
        return
    end

    local item = tab.items[tab.cursor]

    if not item or not item.installed then
        return
    end

    local handler = state.handlers.on_uninstall

    if type(handler) ~= "function" then
        return
    end

    local pkg_name = item.name

    handler({ pkg_name }, function(_name, success)
        if not success then
            return
        end

        local total_selected = 0
        for i = 1, #state.tab_order do
            local tab_state = state.tabs[state.tab_order[i]]
            if tab_state then
                local selected_count = 0
                local items = tab_state.items
                for j = 1, #items do
                    local current_item = items[j]
                    if current_item.name == pkg_name then
                        current_item.installed = false
                        current_item.selected = false
                    end
                    if current_item.selected and not current_item.installed then
                        selected_count = selected_count + 1
                    end
                end
                tab_state.total_selected = selected_count
                total_selected = total_selected + selected_count
            end
        end
        state.total_selected = total_selected

        render()
    end)
end

--- Collect selected packages across tabs, close UI, and call install handler.
local function install_selected()
    if state.total_selected == 0 then
        close_ui()
        return
    end
    local pkgs = {}
    for i = 1, #state.tab_order do
        local tab = state.tabs[state.tab_order[i]]
        local items = tab and tab.items
        if items then
            for j = 1, #items do
                if items[j].selected then pkgs[#pkgs + 1] = items[j].name end
            end
        end
    end
    local handler = state.handlers.on_install
    close_ui()
    call_handler(handler, pkgs)
end

--- Switch the active tab by index.
---@param index integer
local function switch_tab(index)
    local name = state.tab_order[index]

    if not name or name == state.current_tab then
        return
    end

    state.current_tab = name

    local tab = current_tab()

    if not tab then
        return
    end

    if state.search_pattern ~= "" then
        apply_search(tab, state.search_pattern)
    else
        reset_search_state()
    end

    tab.cursor = clamp(tab.cursor, 1, #tab.items)
    tab.scroll = 1

    -- The new tab has a different selected package.
    state.preview_item = nil
    state.preview_scroll = 1

    render()
end

--- Close MasonScout UI and open Mason's UI.
local function open_mason_ui()
    close_ui()
    require("mason.ui").open()
end

-- ---------------------------------------------------------------------------
-- Mappings / autocmds
-- ---------------------------------------------------------------------------

--- Register buffer-local keymaps for navigation/actions/search/tab switching.
local function setup_mappings()
    local maps = mappings()
    local buf = state.bufnr

    local function bind(key, rhs, desc)
        if not key or key == "" or rhs == nil then return end
        vim.keymap.set("n", key, rhs, { buffer = buf, silent = true, nowait = true, desc = "MasonScout: " .. desc })
    end

    for _, key in ipairs({
        "i", "a", "A", "I", "o", "O", "s", "S", "c", "C", "gi",
        "v", "V", "<C-v>",
        "<C-e>", "<C-y>", "<C-d>", "<C-u>", "<C-f>", "<C-b>",
        "zz", "zt", "zb", "<PageUp>", "<PageDown>",
    }) do
        bind(key, "<Nop>", "block buffer scroll/input")
    end

    local function map_up() move_cursor(-1) end
    local function map_down() move_cursor(1) end
    local function map_reset() set_all_selected(false) end
    local function map_preview_down() scroll_preview(state.preview_rows) end
    local function map_preview_up() scroll_preview(-state.preview_rows) end
    local function map_next_match() jump_match(1) end
    local function map_prev_match() jump_match(-1) end

    local binds = {
        { "<Up>", map_up, "move cursor up" },
        { "<Down>", map_down, "move cursor down" },
        { "<ScrollWheelUp>", map_up, "move cursor up" },
        { "<ScrollWheelDown>", map_down, "move cursor down" },
        { "<S-ScrollWheelUp>", map_preview_up, "scroll description up" },
        { "<S-ScrollWheelDown>", map_preview_down, "scroll description down" },
        { "<ScrollWheelLeft>", "<Nop>", "block horizontal scroll" },
        { "<ScrollWheelRight>", "<Nop>", "block horizontal scroll" },
        { maps.up, map_up, "move cursor up" },
        { maps.down, map_down, "move cursor down" },
        { maps.toggle, toggle_selected_item, "toggle selection" },
        { maps.reset, map_reset, "reset selection" },
        { maps.install_selected, install_selected, "install selected" },
        { maps.uninstall, uninstall_current_item, "uninstall package" },
        { maps.close, close_ui, "close" },
        { maps.suppress, suppress_current_category, "never suggest this category" },
        { maps.mason, open_mason_ui, "open Mason UI" },
        { maps.preview_scroll_down, map_preview_down, "scroll description down" },
        { maps.preview_scroll_up, map_preview_up, "scroll description up" },
        { maps.search, open_search_prompt, "search items" },
        { maps.next_match, map_next_match, "next search match" },
        { maps.prev_match, map_prev_match, "previous search match" },
        { maps.clear_search, clear_search, "clear search" },
    }
    for i = 1, #binds do
        local b = binds[i]
        bind(b[1], b[2], b[3])
    end

    if #state.tab_order ~= 1 then
        for i = 1, #state.tab_order do
            bind(tostring(i), function() switch_tab(i) end, "switch to tab " .. i)
        end
    end
end

--- Register window-local autocmds (resize/close cleanup).
local function setup_autocmds()
    local group = api.nvim_create_augroup(AUGROUP_NAME, { clear = true })
    local winid = state.winid

    api.nvim_create_autocmd("VimResized", {
        group = group,
        callback = on_resize,
    })

    api.nvim_create_autocmd("WinClosed", {
        group = group,
        pattern = tostring(winid),
        once = true,
        callback = vim.schedule_wrap(function()
            if state.winid == winid then
                close_ui()
            end
        end),
    })
end

-- ---------------------------------------------------------------------------
-- Window creation
-- ---------------------------------------------------------------------------

--- Create/reset UI state and open the floating window for prepared tabs.
---@param label string Window label.
---@param tabs table<string, mason-scout.ui.Tab> Prepared tabs keyed by name.
---@param tab_order string[] Tab display order.
---@param initial_tab? string Preferred initial tab name.
---@param handlers? mason-scout.ui.Handlers Caller callbacks.
local function open_window(label, tabs, tab_order, initial_tab, handlers)
    close_ui()

    state.label = to_text(label)
    state.handlers = type(handlers) == "table" and handlers or {}
    state.tabs = tabs
    state.tab_order = tab_order
    state.current_tab = (initial_tab and tabs[initial_tab]) and initial_tab or tab_order[1]

    local max_items = 0
    for i = 1, #tab_order do
        local tab = tabs[tab_order[i]]
        if tab then
            if #tab.items > max_items then
                max_items = #tab.items
            end
            state.total_selected = state.total_selected + tab.total_selected
        end
    end

    compute_layout(max_items)

    state.bufnr = api.nvim_create_buf(false, true)

    local bo = vim.bo[state.bufnr]
    bo.buftype = "nofile"
    bo.bufhidden = "wipe"
    bo.swapfile = false
    bo.modifiable = false
    bo.filetype = "mason-scout"

    setup_highlights()

    state.winid = api.nvim_open_win(state.bufnr, true, window_config())

    local wo = vim.wo[state.winid]
    wo.wrap = false
    wo.number = false
    wo.relativenumber = false
    wo.cursorline = false
    wo.signcolumn = "no"
    wo.foldcolumn = "0"
    wo.scrolloff = 0

    setup_mappings()
    setup_autocmds()
    render()
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

--- Build a Tab from raw package items (dedupe by name, recommended first).
---@param pkgs mason-scout.ui.Item[]
---@return mason-scout.ui.Tab
local function build_tab(pkgs)
    local items, recommended, regular = {}, {}, {}
    local seen = {}
    local total_selected = 0

    for i = 1, #pkgs do
        local pkg = pkgs[i]
        local name = type(pkg) == "table" and pkg.name or nil
        if type(name) == "string" and not seen[name] then
            seen[name] = true
            local item = {
                name = name,
                description = to_text(pkg.description or name),
                installed = pkg.installed == true,
                recommended = pkg.recommended == true,
                selected = pkg.selected == true,
            }
            local target = item.recommended and recommended or regular
            target[#target + 1] = item
            if item.selected and not item.installed then
                total_selected = total_selected + 1
            end
        end
    end

    list_extend(items, recommended)
    list_extend(items, regular)
    return { items = items, total_selected = total_selected, cursor = 1, scroll = 1 }
end

--- Open the package picker UI grouped by category tabs.
---@param label string Window label/title.
---@param tab_pkgs table<string, mason-scout.ui.Item[]> Category -> package items.
---@param tab_order string[] Category display order.
---@param initial_tab? string Initial active category.
---@param handlers? mason-scout.ui.Handlers UI action callbacks.
function M.open_tabs(label, tab_pkgs, tab_order, initial_tab, handlers)
    if type(tab_pkgs) ~= "table" or type(tab_order) ~= "table" then
        error("tab_pkgs and tab_order must be tables")
    end

    -- Keep only non-empty categories, preserving tab_order.
    local grouped = {}
    local order = {}

    for i = 1, #tab_order do
        local name = tab_order[i]
        local pkgs = tab_pkgs[name]

        if type(pkgs) == "table" and #pkgs > 0 then
            grouped[name] = build_tab(pkgs)
            order[#order + 1] = name
        end
    end

    if #order == 0 then
        return
    end

    open_window(label, grouped, order, initial_tab, handlers)
end

return M
