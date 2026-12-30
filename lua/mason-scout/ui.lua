local M = {}

local config = require("mason-scout.config").current

local api = vim.api
local fn = vim.fn
local strwidth = api.nvim_strwidth
local str_utfindex = vim.str_utfindex
local str_byteindex = vim.str_byteindex

--- Append list items from `src` into `dst` (prefers `table.move`).
---@param dst any[] Destination list (mutated).
---@param src any[] Source list.
---@return any[] dst The destination list.
local list_extend = (table.move and function(dst, src)
	if #src > 0 then table.move(src, 1, #src, #dst + 1, dst) end
	return dst
end) or vim.list_extend

local NS = api.nvim_create_namespace("mason-scout-ui")
local AUGROUP = "MasonScoutUI"
local HEADER_LINES = 3 -- context + category bar + spacer
local MIN_PREVIEW_ROWS = 2

-- Forward declarations (assigned later; Lua closures capture locals by reference).
local render, build_help_lines

-- ---------------------------------------------------------------------------
-- Types
-- ---------------------------------------------------------------------------

---@class mason-scout.ui.Item
---@field name string Package name.
---@field description string Package description.
---@field installed boolean Whether the package is installed.
---@field selected boolean Whether the package is selected for batch install.
---@field recommended boolean Whether the package is recommended for the language.

---@class mason-scout.ui.Handlers
---@field on_install? fun(pkg_names: string[], on_done?: fun(pkg_name: string, success: boolean)) Install selected packages.
---@field on_uninstall? fun(pkg_names: string[], on_done?: fun(pkg_name: string, success: boolean)) Uninstall packages.
---@field on_ignore_category? fun(category: string) Ignore suggestions for a category.

---@class (private) mason-scout.ui.CategoryState
---@field items mason-scout.ui.Item[] Package rows in this category.
---@field cursor integer 1-based selected row.
---@field scroll integer 1-based top visible row.

---@class (private) mason-scout.ui.State
---@field categories table<string, mason-scout.ui.CategoryState> Category states keyed by category name.
---@field category_order string[] Category display order.
---@field active_category string|nil Active category name.
---@field search_pattern string Active lowercase search pattern.
---@field search_matches integer[] Matched item indexes in active category.
---@field search_idx integer Current index in `search_matches`.
---@field bufnr integer UI buffer handle (0 when closed).
---@field winid integer UI window handle (0 when closed).
---@field width integer Window width in columns.
---@field height integer Window height in rows.
---@field title string Window title text.
---@field subtitle string Window subtitle/context text.
---@field handlers mason-scout.ui.Handlers Action callbacks.
---@field list_rows integer Visible package list rows.
---@field preview_rows integer Visible preview rows.
---@field preview_item? mason-scout.ui.Item Item owning current preview scroll.
---@field preview_scroll integer 1-based preview scroll offset.
---@field help_open boolean Whether help-only view is active.

--- Create a fresh UI state.
---@return mason-scout.ui.State state Fresh UI state.
local function new_state()
	return {
		categories = {},
		category_order = {},
		active_category = nil,
		search_pattern = "",
		search_matches = {},
		search_idx = 0,
		bufnr = 0,
		winid = 0,
		width = 100,
		height = 30,
		title = "",
		subtitle = "",
		handlers = {},
		list_rows = 1,
		preview_rows = MIN_PREVIEW_ROWS,
		preview_item = nil,
		preview_scroll = 1,
		help_open = false,
	}
end

local state = new_state()

-- ---------------------------------------------------------------------------
-- Small utilities
-- ---------------------------------------------------------------------------

--- Clamp a number to an inclusive range.
---@param value number Input value.
---@param lo number Lower bound (inclusive).
---@param hi number Upper bound (inclusive).
---@return number clamped Value clamped to `[lo, hi]`.
local function clamp(value, lo, hi)
	return math.max(lo, math.min(value, hi))
end

--- Wrap a 1-based index cyclically.
---@param idx integer Candidate 1-based index.
---@param n integer Total item count (upper bound).
---@return integer wrapped Index in `[1, n]`.
local function wrap_index(idx, n)
	return ((idx - 1) % n) + 1
end

--- Convert a value to single-line display text.
---@param value any Value to stringify.
---@return string text Single-line display-safe text.
local function to_text(value)
	local text = (tostring(value or "")):gsub("[\r\n\t]", " ")
	return text
end

--- Format a key for compact UI hints.
---@param key any Raw keymap value.
---@return string label Display label.
local function display_key(key)
	local labels = { ["<CR>"] = "Enter", ["<Space>"] = "Space", ["<Esc>"] = "Esc", ["<Tab>"] = "Tab" }
	return labels[key] or tostring(key or "")
end

--- Take first `n` UTF-32 codepoints.
---@param s string Input string.
---@param n integer Number of codepoints to keep.
---@return string prefix Prefix containing at most `n` codepoints.
local function take_chars(s, n)
	if n <= 0 then return "" end
	local count = str_utfindex(s, "utf-32")
	if n >= count then return s end
	return s:sub(1, str_byteindex(s, "utf-32", n))
end

--- Drop first `n` UTF-32 codepoints.
---@param s string Input string.
---@param n integer Number of codepoints to drop.
---@return string suffix Remaining string after `n` codepoints.
local function drop_chars(s, n)
	if n <= 0 then return s end
	local count = str_utfindex(s, "utf-32")
	if n >= count then return "" end
	return s:sub(str_byteindex(s, "utf-32", n) + 1)
end

--- Truncate text to display width, appending `…` when clipped.
---@param value string Raw text.
---@param width integer Maximum display width in cells.
---@return string fitted Text that fits within `width` cells.
local function fit_text(value, width)
	if width <= 0 then return "" end
	if not value:find("[\128-\255]") then
		if #value <= width then return value end
		return value:sub(1, math.max(0, width - 1)) .. "…"
	end
	if strwidth(value) <= width then return value end
	return take_chars(value, math.max(0, width - 1)) .. "…"
end

--- Check whether the UI window/buffer are valid.
---@return boolean valid `true` when window and buffer are valid.
local function is_window_valid()
	return state.winid > 0 and api.nvim_win_is_valid(state.winid)
		and state.bufnr > 0 and api.nvim_buf_is_valid(state.bufnr)
end

--- Get configured UI mappings.
---@return table mappings Keymap config table (may be empty).
local function mappings()
	local ui = config.ui
	local maps = type(ui) == "table" and ui.mappings or nil
	return type(maps) == "table" and maps or {}
end

--- Get the active category state.
---@return mason-scout.ui.CategoryState|nil category Active category state, or `nil`.
local function current_category()
	local name = state.active_category
	return name and state.categories[name] or nil
end

--- Count selected (not installed) items in a category.
---@param cat mason-scout.ui.CategoryState Category state to count.
---@return integer count Number of selected (not installed) items.
local function count_selected(cat)
	local n = 0
	for i = 1, #cat.items do
		local item = cat.items[i]
		if item.selected and not item.installed then n = n + 1 end
	end
	return n
end

--- Count selected items across all categories.
---@return integer count Selected (not installed) items across all categories.
local function total_selected()
	local n = 0
	for i = 1, #state.category_order do
		local cat = state.categories[state.category_order[i]]
		if cat then n = n + count_selected(cat) end
	end
	return n
end

--- Get the largest category item count.
---@return integer max_count Largest item count across categories.
local function max_item_count()
	local max_n = 0
	for i = 1, #state.category_order do
		local cat = state.categories[state.category_order[i]]
		local n = (cat and cat.items) and #cat.items or 0
		if n > max_n then max_n = n end
	end
	return max_n
end

-- ---------------------------------------------------------------------------
-- Preview
-- ---------------------------------------------------------------------------

--- Wrap text to a display width.
--- Wrap plain text to display width (word-wrap; hard-break long tokens).
---@param text string Input text.
---@param width integer Maximum display width in cells.
---@return string[] lines Wrapped display lines.
local function wrap_text(text, width)
	width = math.max(1, width)
	local out = {}
	local normalized = (tostring(text or "")):gsub("\r\n?", "\n"):gsub("\t", " ")
	for raw in (normalized .. "\n"):gmatch("([^\n]*)\n") do
		if raw:match("^%s*$") then
			out[#out + 1] = ""
		else
			local line = ""
			for word in raw:gmatch("%S+") do
				if line == "" then
					line = word
				elseif strwidth(line .. " " .. word) <= width then
					line = line .. " " .. word
				else
					out[#out + 1] = line
					line = word
				end
				while strwidth(line) > width do
					local cut = math.max(1, width - 1)
					local head = take_chars(line, cut)
					while strwidth(head) > width and cut > 1 do
						cut = cut - 1
						head = take_chars(line, cut)
					end
					out[#out + 1] = head
					line = drop_chars(line, cut)
				end
			end
			if line ~= "" then out[#out + 1] = line end
		end
	end
	while #out > 1 and out[#out] == "" do out[#out] = nil end
	if #out == 0 then out[1] = "No description available." end
	return out
end

--- Build preview lines for the selected item.
--- Build wrapped preview lines for `item` and clamp preview scroll.
---@param item mason-scout.ui.Item Selected package item.
---@return string[] lines Wrapped preview lines for the current viewport.
local function build_preview(item)
	if state.preview_item ~= item then
		state.preview_item = item
		state.preview_scroll = 1
	end
	local text = item.description
	if text == nil or text == "" then text = "No description available." end
	local lines = wrap_text(text, math.max(1, state.width - 4))
	local max_scroll = math.max(1, #lines - state.preview_rows + 1)
	state.preview_scroll = clamp(state.preview_scroll, 1, max_scroll)
	return lines
end

--- Scroll the description preview.
---@param delta integer Line delta (positive=down, negative=up).
---@return nil # Rerenders only when the preview scroll changes.
local function scroll_preview(delta)
	local cat = current_category()
	local item = cat and cat.items[cat.cursor]
	if not item then return end
	local lines = build_preview(item)
	local max_scroll = math.max(1, #lines - state.preview_rows + 1)
	local next_scroll = clamp(state.preview_scroll + delta, 1, max_scroll)
	if next_scroll == state.preview_scroll then return end
	state.preview_scroll = next_scroll
	render()
end

-- ---------------------------------------------------------------------------
-- Window / layout
-- ---------------------------------------------------------------------------

--- Set default highlight links.
local function setup_highlights()
	local links = {
		MasonScoutBorder = "MasonMuted",
		MasonScoutMuted = "MasonMuted",
		MasonScoutOk = "MasonHighlight",
		MasonScoutWarn = "MasonWarning",
		MasonScoutTitle = "MasonHeader",
		MasonScoutAccent = "MasonHighlight",
		MasonScoutSelect = "MasonHighlightBlockBold",
	}
	for name, target in pairs(links) do
		api.nvim_set_hl(0, name, { default = true, link = target })
	end
end

--- Split subtitle into primary/secondary parts for display.
---@return string|nil primary Primary context text.
---@return string|nil secondary Secondary context text.
local function context_parts()
	local text = to_text(state.subtitle)
	if text == "" then return nil, nil end
	local a, b = text:match("^(.-)%s*·%s*(.*)$")
	if a and b and a ~= "" and b ~= "" then return a, b end
	return text, nil
end

--- Build window title chunks.
---@return table chunks Title chunks for `nvim_open_win()`.
local function window_title()
	return { { " mason-scout ", "MasonScoutTitle" } }
end

--- Build window footer chunks.
---@param selected integer Selected items in active category.
---@param count integer Total items in active category.
---@param total integer Selected items across all categories.
---@return table chunks Footer chunks for `nvim_open_win()`.
local function window_footer(selected, count, total)
	local parts = {
		{ " Selected: ", "MasonScoutMuted" },
		{ tostring(selected) .. "/" .. tostring(count), "MasonScoutAccent" },
	}
	if #state.category_order > 1 then
		parts[#parts + 1] = { "  Total: ", "MasonScoutMuted" }
		parts[#parts + 1] = { tostring(total), "MasonScoutAccent" }
	end
	parts[#parts + 1] = { " ", "MasonScoutMuted" }
	return parts
end

--- Build floating-window config.
---@return vim.api.keyset.win_config config Floating window configuration.
local function window_config()
	return {
		relative = "editor",
		width = state.width,
		height = state.height,
		col = math.floor((vim.o.columns - state.width) / 2),
		row = math.floor((vim.o.lines - state.height) / 2),
		style = "minimal",
		border = config.ui.border or "rounded",
		title = window_title(),
		title_pos = "center",
		footer = window_footer(0, 0, 0),
		footer_pos = "right",
	}
end

--- Compute window/list/preview layout.
--- Compute window/list/preview sizes for the current terminal.
---@param max_items integer Largest item count across categories.
---@return nil # Updates state width/height/row counts in place.
local function compute_layout(max_items)
	local ui = type(config.ui) == "table" and config.ui or {}
	local function ratio(value, fallback)
		local n = tonumber(value)
		if not n or n <= 0 then return fallback end
		if n > 1 then n = n / 100 end
		return (n > 1) and 1 or n
	end

	local max_width = math.max(20, vim.o.columns - 6)
	state.width = clamp(math.floor(vim.o.columns * ratio(ui.width, 0.72)), 20, max_width)

	local available_height = math.max(1, vim.o.lines - 4)
	local target_height = clamp(math.floor(vim.o.lines * ratio(ui.height, 0.75)), 10, available_height)
	if state.help_open then
		state.preview_rows = MIN_PREVIEW_ROWS
		state.list_rows = 1
		state.height = math.min(#build_help_lines(), available_height)
		return
	end

	-- Layout: header + list + preview divider + preview + spacer + hint (last line).
	local fixed_rows = HEADER_LINES + 3
	local content_rows = math.max(3, target_height - fixed_rows)
	state.preview_rows = clamp(math.floor(content_rows * 0.3), MIN_PREVIEW_ROWS, math.max(MIN_PREVIEW_ROWS, content_rows - 3))
	state.list_rows = math.max(3, content_rows - state.preview_rows)
	state.height = math.min(fixed_rows + state.list_rows + state.preview_rows, available_height)
end

--- Highlight a full line.
---@param line integer 0-based buffer line.
---@param group string Highlight group name.
---@return nil # Applies extmark highlight.
local function hl_line(line, group)
	api.nvim_buf_set_extmark(state.bufnr, NS, line, 0, { end_line = line + 1, hl_group = group, hl_eol = true })
end

--- Highlight a column range.
---@param line integer 0-based buffer line.
---@param col_start integer Start column (0-based, inclusive).
---@param col_end integer End column (0-based, exclusive).
---@param group string Highlight group name.
---@return nil # Applies extmark highlight.
local function hl_range(line, col_start, col_end, group)
	api.nvim_buf_set_extmark(state.bufnr, NS, line, col_start, { end_col = col_end, hl_group = group })
end

-- ---------------------------------------------------------------------------
-- Render
-- ---------------------------------------------------------------------------

--- Render one package row.
---@param active boolean Whether this row is under the cursor.
---@param item mason-scout.ui.Item Package item to render.
---@return string line Rendered row text.
local function render_row(active, item)
	local icon = item.installed and "✓" or (item.selected and "●" or "○")
	local rec = item.recommended and "  [recommended]" or ""
	return fit_text(("  %s %s  %s%s"):format(active and "▸" or " ", icon, to_text(item.name), rec), state.width)
end

--- Render the category bar.
---@return string line Rendered category bar text.
local function category_bar()
	local text
	if #state.category_order == 1 then
		text = " " .. (state.active_category or "") .. " "
	else
		local parts = {}
		for i = 1, #state.category_order do
			parts[#parts + 1] = i .. " " .. state.category_order[i]
		end
		text = " " .. table.concat(parts, "   ") .. " "
	end
	local pad = math.floor((state.width - strwidth(text)) / 2)
	if pad > 0 then text = string.rep(" ", pad) .. text end
	return fit_text(text, state.width)
end

render = function()
	if not is_window_valid() then return end
	local cat = current_category()
	if not cat then return end

	local bufnr = state.bufnr

	-- Help-only view.
	if state.help_open then
		local lines = {}
		for _, l in ipairs(build_help_lines()) do lines[#lines + 1] = fit_text(l, state.width) end
		vim.bo[bufnr].modifiable = true
		api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
		vim.bo[bufnr].modifiable = false
		api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)
		for i = 0, #lines - 1 do
			local l = lines[i + 1] or ""
			if l:match("^%s+Keymaps%s*$") then
				hl_line(i, "MasonScoutTitle")
			elseif l:match("^%s+Press%s") then
				hl_line(i, "MasonScoutMuted")
				local hk = mappings().toggle_help or "?"
				local s, e = l:find(hk, 1, true)
				if s then
					---@cast e integer
					hl_range(i, s - 1, e, "MasonScoutAccent")
				end
			else
				hl_line(i, "MasonScoutMuted")
				local ks, ke = l:find("%S+", 3)
				if ks then
					---@cast ke integer
					hl_range(i, ks - 1, ke, "MasonScoutAccent")
				end
			end
		end
		api.nvim_win_set_config(state.winid, { footer = { { " Help ", "MasonScoutMuted" } }, footer_pos = "right" })
		api.nvim_win_set_cursor(state.winid, { 1, 0 })
		return
	end

	local items = cat.items
	local rows = state.list_rows
	local item_count = #items
	cat.cursor = clamp(cat.cursor, 1, math.max(1, item_count))
	if cat.cursor < cat.scroll then
		cat.scroll = cat.cursor
	elseif cat.cursor > cat.scroll + rows - 1 then
		cat.scroll = cat.cursor - rows + 1
	end
	cat.scroll = clamp(cat.scroll, 1, math.max(1, item_count - rows + 1))

	api.nvim_win_set_config(state.winid, {
		footer = window_footer(count_selected(cat), item_count, total_selected()),
		footer_pos = "right",
	})

	local primary, secondary = context_parts()
	local ctx_text = primary and (primary .. (secondary and ("  " .. secondary) or "")) or "Packages"
	local pad = math.max(0, math.floor((state.width - strwidth(ctx_text)) / 2))
	local ctx = fit_text(string.rep(" ", pad) .. ctx_text, state.width)
	local lines = { ctx, category_bar(), "" }
	local last = math.min(cat.scroll + rows - 1, item_count)
	for i = cat.scroll, last do
		lines[#lines + 1] = render_row(i == cat.cursor, items[i])
	end
	for _ = 1, rows - (last - cat.scroll + 1) do
		lines[#lines + 1] = ""
	end

	local preview_start = #lines
	local selected = items[cat.cursor]
	local preview = selected and build_preview(selected) or nil
	local desc_label = " Description "
	if preview and #preview > state.preview_rows then
		desc_label = (" Description %d/%d "):format(state.preview_scroll, #preview - state.preview_rows + 1)
	end
	lines[#lines + 1] = "──" .. desc_label .. string.rep("─", math.max(0, state.width - 2 - strwidth(desc_label)))
	if preview then
		local first = state.preview_scroll
		for i = first, first + state.preview_rows - 1 do
			local content = preview[i]
			lines[#lines + 1] = content and fit_text("  " .. content, state.width) or ""
		end
	else
		lines[#lines + 1] = "  No package selected."
		for _ = 1, state.preview_rows - 1 do lines[#lines + 1] = "" end
	end

	lines[#lines + 1] = ""
	local hint_line = #lines
	local maps = mappings()
	local hint_keys = {
		display_key(maps.toggle_select or "<Space>"),
		display_key(maps.install or "<CR>"),
		display_key(maps.ignore_category or "I"),
		display_key(maps.toggle_help or "?"),
	}
	lines[#lines + 1] = fit_text(("  %s select  ·  %s install  ·  %s ignore  ·  %s help"):format(
		hint_keys[1], hint_keys[2], hint_keys[3], hint_keys[4]
	), state.width)

	vim.bo[bufnr].modifiable = true
	api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
	vim.bo[bufnr].modifiable = false
	api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)

	-- Context header (line 0)
	local ctx_line = lines[1] or ""
	hl_line(0, "MasonScoutMuted")
	if primary then
		local ps, pe = ctx_line:find(primary, 1, true)
		if ps then
			---@cast pe integer
			hl_range(0, ps - 1, pe, "MasonScoutAccent")
		end
		if secondary then
			local ss, se = ctx_line:find(secondary, (pe or 0) + 1, true)
			if ss then
				---@cast se integer
				hl_range(0, ss - 1, se, "MasonScoutMuted")
			end
		end
	end

	-- Category bar (line 1)
	local bar = lines[2] or ""
	if #state.category_order == 1 then
		local label = " " .. (state.active_category or "") .. " "
		local s, e = bar:find(label, 1, true)
		if s then
			---@cast e integer
			hl_range(1, s - 1, e, "MasonScoutSelect")
		else
			hl_line(1, "MasonScoutSelect")
		end
	else
		hl_line(1, "MasonScoutMuted")
		for i = 1, #state.category_order do
			local name = state.category_order[i]
			if name == state.active_category then
				local label = " " .. i .. " " .. name .. " "
				local s, e = bar:find(label, 1, true)
				if not s then
					label = i .. " " .. name
					s, e = bar:find(label, 1, true)
				end
				if s then
					---@cast e integer
					hl_range(1, s - 1, e, "MasonScoutSelect")
				end
				break
			end
		end
	end

	-- Package rows
	for i = cat.scroll, last do
		local line_idx = HEADER_LINES + (i - cat.scroll)
		local line = lines[line_idx + 1] or ""
		local item = items[i]
		if i == cat.cursor then
			hl_line(line_idx, "CursorLine")
			local caret = line:find("▸", 1, true)
			if caret then hl_range(line_idx, caret - 1, caret - 1 + #"▸", "MasonScoutAccent") end
		end
		local icon = item.installed and "✓" or (item.selected and "●" or "○")
		local icon_at = line:find(icon, 1, true)
		if icon_at then
			local group = item.installed and "MasonScoutOk" or (item.selected and "MasonScoutWarn" or "MasonScoutMuted")
			hl_range(line_idx, icon_at - 1, icon_at - 1 + #icon, group)
		end
		if item.recommended then
			local rec = "[recommended]"
			local s = line:find(rec, 1, true)
			if s then hl_range(line_idx, s - 1, s - 1 + #rec, "MasonScoutAccent") end
		end
	end

	-- Preview divider
	hl_line(preview_start, "MasonScoutMuted")
	local top_line = lines[preview_start + 1] or ""
	local ds = top_line:find(" Description", 1, true)
	if ds then
		local de = top_line:find("─", ds + 1, true)
		if de then hl_range(preview_start, ds - 1, de - 1, "MasonScoutAccent") end
	end

	-- Hint (compact key guide)
	hl_line(hint_line, "MasonScoutMuted")
	local hint = lines[hint_line + 1] or ""
	local from = 1
	for i = 1, #hint_keys do
		local s, e = hint:find(hint_keys[i], from, true)
		if s then
			---@cast e integer
			hl_range(hint_line, s - 1, e, "MasonScoutAccent")
			from = e + 1
		end
	end

	api.nvim_win_set_cursor(state.winid, { HEADER_LINES + (cat.cursor - cat.scroll + 1), 0 })
end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

--- Close the picker and reset state.
local function close_ui()
	pcall(api.nvim_del_augroup_by_name, AUGROUP) -- group may not exist
	local win, buf = state.winid, state.bufnr
	state = new_state()
	if win > 0 and api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
	if buf > 0 and api.nvim_buf_is_valid(buf) then api.nvim_buf_delete(buf, { force = true }) end
end

--- Recompute layout and rerender.
local function refresh_layout()
	compute_layout(max_item_count())
	if not is_window_valid() then return end
	api.nvim_win_set_config(state.winid, window_config())
	render()
end

--- Refresh layout after terminal resize.
local function on_resize()
	vim.schedule(function()
		if is_window_valid() then refresh_layout() end
	end)
end

--- Move cursor within the active list.
---@param delta integer Row delta (negative=up, positive=down).
---@return nil # Moves cursor and rerenders.
local function move_cursor(delta)
	local cat = current_category()
	local n = cat and #cat.items or 0
	if n == 0 then return end
	cat.cursor = wrap_index(cat.cursor + delta, n)
	render()
end

--- Set selection state for an item.
---@param item mason-scout.ui.Item Item to update.
---@param value boolean Desired selection state.
---@return boolean changed `true` when selection state changed.
local function set_item_selected(item, value)
	if item.installed or item.selected == value then return false end
	item.selected = value
	return true
end

--- Toggle selection for the current item.
local function toggle_selected_item()
	local cat = current_category()
	local item = cat and cat.items[cat.cursor]
	if item and set_item_selected(item, not item.selected) then render() end
end

--- Set selection state for all visible items.
---@param value boolean Desired selection state for all selectable items.
---@return nil # Rerenders when any item changed.
local function set_all_selected(value)
	local cat = current_category()
	if not cat then return end
	local changed = false
	for i = 1, #cat.items do
		if set_item_selected(cat.items[i], value) then changed = true end
	end
	if changed then render() end
end

--- Ignore the active category and close the picker.
local function ignore_current_category()
	local category = state.active_category
	local handler = state.handlers.on_ignore_category
	close_ui()
	if type(handler) == "function" then handler(category) end
end

--- Install selected packages.
local function install_selected()
	local pkgs = {}
	for i = 1, #state.category_order do
		local cat = state.categories[state.category_order[i]]
		local items = cat and cat.items
		if items then
			for j = 1, #items do
				local item = items[j]
				if item.selected and not item.installed then pkgs[#pkgs + 1] = item.name end
			end
		end
	end
	local handler = state.handlers.on_install
	close_ui()
	if #pkgs > 0 and type(handler) == "function" then handler(pkgs) end
end

--- Uninstall the current package.
local function uninstall_current_item()
	local cat = current_category()
	local item = cat and cat.items[cat.cursor]
	if not (item and item.installed) then return end
	local handler = state.handlers.on_uninstall
	if type(handler) ~= "function" then return end

	local pkg_name = item.name
	handler({ pkg_name }, function(_name, success)
		if not success then return end
		for i = 1, #state.category_order do
			local c = state.categories[state.category_order[i]]
			local items = c and c.items
			if items then
				for j = 1, #items do
					local it = items[j]
					if it.name == pkg_name then
						it.installed = false
						it.selected = false
					end
				end
			end
		end
		render()
	end)
end

--- Find fuzzy-matched item indexes.
--- Compute fuzzy matches for a category (returns item indexes).
---@param cat mason-scout.ui.CategoryState Category state to search.
---@param pattern string Search pattern (already normalized by caller).
---@return integer[] matches Matched 1-based item indexes in fuzzy order.
local function find_matches(cat, pattern)
	local items = cat.items
	if pattern == "" or #items == 0 then return {} end
	local names, index_by_name = {}, {}
	for i = 1, #items do
		local name = items[i].name
		names[i] = name
		index_by_name[name] = i
	end
	local hits = fn.matchfuzzy(names, pattern)
	local matches = {}
	for i = 1, #hits do matches[i] = index_by_name[hits[i]] end
	return matches
end

--- Reset search state.
local function reset_search()
	state.search_pattern = ""
	state.search_matches = {}
	state.search_idx = 0
end

--- Apply search pattern to a category.
---@param cat mason-scout.ui.CategoryState Category state to search.
---@param pattern string Search pattern.
---@return nil # Updates search state and cursor.
local function apply_search(cat, pattern)
	state.search_pattern = pattern
	state.search_matches = find_matches(cat, pattern)
	state.search_idx = 0
	if #state.search_matches > 0 then
		state.search_idx = 1
		cat.cursor = state.search_matches[1]
	end
end

--- Start a search and rerender.
---@param pattern string Search pattern.
---@return nil # Applies search and rerenders.
local function start_search(pattern)
	local cat = current_category()
	if not cat then return end
	apply_search(cat, pattern)
	render()
end

--- Jump to next/previous search match.
---@param step integer Match step (1=next, -1=previous).
---@return nil # Moves to match and rerenders.
local function jump_match(step)
	local cat = current_category()
	local count = #state.search_matches
	if not cat or count == 0 then return end
	state.search_idx = wrap_index(state.search_idx + step, count)
	cat.cursor = state.search_matches[state.search_idx]
	render()
end

--- Clear search and rerender.
local function clear_search()
	reset_search()
	render()
end

--- Prompt for a search pattern.
local function open_search_prompt()
	vim.ui.input({ prompt = "Search: ", default = "" }, function(input)
		if input == nil or not is_window_valid() then return end
		local pattern = input:lower()
		if pattern == "" then
			clear_search()
			return
		end
		fn.setreg("/", input)
		start_search(pattern)
	end)
end

--- Switch active category.
---@param index integer 1-based category index.
---@return nil # Switches category and rerenders.
local function switch_category(index)
	local name = state.category_order[index]
	if not name or name == state.active_category then return end
	state.active_category = name
	local cat = state.categories[name]
	if not cat then return end
	if state.search_pattern ~= "" then apply_search(cat, state.search_pattern) else reset_search() end
	cat.cursor = clamp(cat.cursor, 1, math.max(1, #cat.items))
	cat.scroll = 1
	state.preview_item, state.preview_scroll = nil, 1
	render()
end

--- Open Mason UI.
local function open_mason_ui()
	close_ui()
	require("mason.ui").open()
end

--- Toggle help view.
local function toggle_help()
	state.help_open = not state.help_open
	refresh_layout()
end

-- ---------------------------------------------------------------------------
-- Keymaps / help
-- ---------------------------------------------------------------------------

--- Shared key/action specs (single source of truth for bindings and help view).
---@return {help?:{[1]:string,[2]:string}, binds:{[1]:string,[2]:string|function,[3]:string}[]}[]
local function keymap_specs()
	local maps = mappings()
	local help_key = maps.toggle_help or "?"
	local up = function() move_cursor(-1) end
	local down = function() move_cursor(1) end
	local preview_down = function() scroll_preview(state.preview_rows) end
	local preview_up = function() scroll_preview(-state.preview_rows) end

	return {
		{ help = { maps.move_up .. "/" .. maps.move_down, "Move cursor" }, binds = {
			{ maps.move_up, up, "Move cursor up" }, { maps.move_down, down, "Move cursor down" },
			{ "<Up>", up, "Move cursor up" }, { "<Down>", down, "Move cursor down" },
			{ "<ScrollWheelUp>", up, "Move cursor up" }, { "<ScrollWheelDown>", down, "Move cursor down" },
		} },
		{ help = { maps.toggle_select, "Toggle package selection" }, binds = { { maps.toggle_select, toggle_selected_item, "Toggle selection" } } },
		{ help = { maps.install, "Install selected packages" }, binds = { { maps.install, install_selected, "Install selected packages" } } },
		{ help = { maps.uninstall, "Uninstall package under cursor" }, binds = { { maps.uninstall, uninstall_current_item, "Uninstall package" } } },
		{ help = { maps.search, "Search packages" }, binds = { { maps.search, open_search_prompt, "Search packages" } } },
		{ help = { maps.next_match .. "/" .. maps.prev_match, "Jump to next/previous match" }, binds = {
			{ maps.next_match, function() jump_match(1) end, "Next search match" },
			{ maps.prev_match, function() jump_match(-1) end, "Previous search match" },
		} },
		{ help = { maps.clear_search, "Clear search" }, binds = { { maps.clear_search, clear_search, "Clear search" } } },
		{ help = { maps.ignore_category, "Ignore suggestions for this category" }, binds = { { maps.ignore_category, ignore_current_category, "Ignore category" } } },
		{ help = { maps.open_mason, "Open Mason UI" }, binds = { { maps.open_mason, open_mason_ui, "Open Mason UI" } } },
		{ help = { maps.scroll_description_down .. "/" .. maps.scroll_description_up, "Scroll package description" }, binds = {
			{ maps.scroll_description_down, preview_down, "Scroll description down" },
			{ maps.scroll_description_up, preview_up, "Scroll description up" },
			{ "<S-ScrollWheelDown>", preview_down, "Scroll description down" },
			{ "<S-ScrollWheelUp>", preview_up, "Scroll description up" },
		} },
		{ help = { maps.clear_selection, "Clear selections" }, binds = { { maps.clear_selection, function() set_all_selected(false) end, "Clear selections" } } },
		{ help = { help_key, "Toggle keymap help" }, binds = { { help_key, toggle_help, "Toggle help" } } },
		{ help = { maps.close, "Close window" }, binds = { { maps.close, close_ui, "Close window" } } },
		{ binds = {
			{ "<ScrollWheelLeft>", "<Nop>", "Block horizontal scroll" },
			{ "<ScrollWheelRight>", "<Nop>", "Block horizontal scroll" },
		} },
	}
end

build_help_lines = function()
	local lines = { "  Keymaps", "" }
	for _, spec in ipairs(keymap_specs()) do
		local h = spec.help
		if h then lines[#lines + 1] = ("  %-18s %s"):format(tostring(h[1] or ""), h[2]) end
	end
	if #state.category_order > 1 then
		lines[#lines + 1] = ("  %-18s %s"):format("1-" .. #state.category_order, "Switch category")
	end
	lines[#lines + 1] = ""
	lines[#lines + 1] = ("  Press %s to close help"):format(mappings().help or "?")
	return lines
end

--- Set buffer-local keymaps.
local function setup_mappings()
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
		bind(key, "<Nop>", "Block input/scroll")
	end

	for _, spec in ipairs(keymap_specs()) do
		for _, b in ipairs(spec.binds) do bind(b[1], b[2], b[3]) end
	end

	if #state.category_order > 1 then
		for i = 1, #state.category_order do
			bind(tostring(i), function() switch_category(i) end, "Switch to category " .. i)
		end
	end
end

--- Set UI autocmds.
local function setup_autocmds()
	local group = api.nvim_create_augroup(AUGROUP, { clear = true })
	local winid = state.winid
	api.nvim_create_autocmd("VimResized", { group = group, callback = on_resize })
	api.nvim_create_autocmd("WinClosed", {
		group = group,
		pattern = tostring(winid),
		once = true,
		callback = vim.schedule_wrap(function()
			if state.winid == winid then close_ui() end
		end),
	})
end

-- ---------------------------------------------------------------------------
-- Open
-- ---------------------------------------------------------------------------

--- Open/reopen the floating picker window.
---@param categories table<string, mason-scout.ui.CategoryState> Prepared category states.
---@param order string[] Category display order.
---@param opts mason-scout.ui.OpenOpts
---@return nil # Opens/replaces the floating UI window.
local function open_window(categories, order, opts)
	close_ui()

	state.title = to_text(opts.title or "mason-scout")
	state.subtitle = to_text(opts.subtitle)
	state.handlers = type(opts.handlers) == "table" and opts.handlers or {}
	state.categories = categories
	state.category_order = order
	state.active_category = (opts.initial_category and categories[opts.initial_category]) and opts.initial_category or order[1]

	compute_layout(max_item_count())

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
	wo.winhighlight = "FloatBorder:MasonScoutBorder,FloatTitle:MasonScoutTitle,NormalFloat:NormalFloat"

	setup_mappings()
	setup_autocmds()
	render()
end

--- Normalize raw items into category state.
---@param items mason-scout.ui.Item[] Raw package items.
---@return mason-scout.ui.CategoryState state Normalized category state.
local function build_category_state(items)
	local result, recommended, regular, seen = {}, {}, {}, {}
	for i = 1, #items do
		local pkg = items[i]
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
		end
	end
	list_extend(result, recommended)
	list_extend(result, regular)
	return { items = result, cursor = 1, scroll = 1 }
end

--- Open the package picker.
---@class mason-scout.ui.OpenOpts
---@field title? string Window title.
---@field subtitle? string Window subtitle/context text.
---@field initial_category? string Initial active category.
---@field handlers? mason-scout.ui.Handlers UI action callbacks.

--- Open the package picker UI grouped by categories.
---@param items_by_category table<string, mason-scout.ui.Item[]> Items keyed by category.
---@param category_order string[] Category display order.
---@param opts? mason-scout.ui.OpenOpts Optional UI options.
function M.open(items_by_category, category_order, opts)
	if type(items_by_category) ~= "table" or type(category_order) ~= "table" then
		error("items_by_category and category_order must be tables")
	end
	opts = type(opts) == "table" and opts or {}

	local categories, order = {}, {}
	for i = 1, #category_order do
		local name = category_order[i]
		local items = items_by_category[name]
		if type(items) == "table" and #items > 0 then
			categories[name] = build_category_state(items)
			order[#order + 1] = name
		end
	end
	if #order == 0 then return end

	open_window(categories, order, opts)
end

return M
