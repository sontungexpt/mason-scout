--- Shared type declarations for mason-scout. No runtime logic.

---@alias mason-scout.Category "LSP" | "Linter" | "Formatter" | "DAP"

-- ============================================================================
-- Config
-- ============================================================================

---@class mason-scout.Config.UI.Mappings
---@field install_selected string Keymap for installing selected packages.
---@field uninstall string Keymap for uninstalling the package under cursor.
---@field toggle string Keymap for toggling selection.
---@field reset string Keymap for resetting selections.
---@field suppress string Keymap for suppressing suggestions.
---@field close string Keymap for closing the UI.
---@field up string Keymap for moving up.
---@field down string Keymap for moving down.
---@field mason string Keymap for opening Mason UI.
---@field search string Keymap for searching.
---@field next_match string Keymap for next search match.
---@field prev_match string Keymap for previous search match.
---@field clear_search string Keymap for clearing search.
---@field preview_scroll_down string Keymap for scrolling preview down.
---@field preview_scroll_up string Keymap for scrolling preview up.

--- UI window and keymap configuration.
---@class mason-scout.Config.UI
---@field border string|table Window border style.
---@field width integer Window width in columns.
---@field height integer Window height in rows.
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
