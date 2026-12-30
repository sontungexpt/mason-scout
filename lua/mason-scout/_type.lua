--- Shared type declarations for mason-scout. No runtime logic.

---@alias mason-scout.Category "LSP" | "Linter" | "Formatter" | "DAP"

-- ============================================================================
-- Config
-- ============================================================================

---@class mason-scout.Config.UI.Mappings
---@field move_up string Keymap for moving cursor up.
---@field move_down string Keymap for moving cursor down.
---@field toggle_select string Keymap for toggling package selection.
---@field install string Keymap for installing selected packages.
---@field uninstall string Keymap for uninstalling the package under cursor.
---@field ignore_category string Keymap for ignoring suggestions for the current category.
---@field open_mason string Keymap for opening Mason UI.
---@field search string Keymap for searching packages.
---@field next_match string Keymap for jumping to next search match.
---@field prev_match string Keymap for jumping to previous search match.
---@field clear_search string Keymap for clearing search.
---@field scroll_description_down string Keymap for scrolling description down.
---@field scroll_description_up string Keymap for scrolling description up.
---@field clear_selection string Keymap for clearing selections.
---@field toggle_help string Keymap for toggling keymap help.
---@field close string Keymap for closing the UI.

--- UI window and keymap configuration.
---@class mason-scout.Config.UI
---@field border string|table Window border style.
---@field width number Window width as screen ratio (0-1) or percent (1-100).
---@field height number Window height as screen ratio (0-1) or percent (1-100).
---@field title string Window title text.
---@field mappings mason-scout.Config.UI.Mappings Keymap name -> keybinding.

--- User-excluded filetypes and buftypes.
---@class mason-scout.Config.Excluded
---@field filetypes string[] Filetype names to ignore.
---@field buftypes string[] Buftype names to ignore.

--- Automatic detection toggles per category.
---@class mason-scout.Config.Detection
---@field LSP boolean Suggest missing LSP servers.
---@field Formatter boolean Suggest missing formatters.
---@field Linter boolean Suggest missing linters.
---@field DAP boolean Suggest missing debug adapters.

--- Full Mason Scout configuration.
---@class mason-scout.Config
---@field ui mason-scout.Config.UI
---@field excluded mason-scout.Config.Excluded
---@field detection mason-scout.Config.Detection
