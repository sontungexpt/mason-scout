--- Shared type declarations for mason-scout. No runtime logic.

-- ============================================================================
-- Mason
-- ============================================================================

---@alias MasonCategory "LSP" | "Linter" | "Formatter" | "DAP"

--- A Mason package entry with its install state.
---@class MasonPkg
---@field name string Package name.
---@field spec RegistryPackageSpec Underlying Mason package spec.
---@field installed boolean Whether the package is installed.

--- Options for `find_pkgs()`.
---@class FindPkgsOpts
---@field category? MasonCategory Restrict results to one Mason category.
---@field include_deprecated? boolean Include deprecated packages. Default: false.

-- ============================================================================
-- Config
-- ============================================================================

---@class Config.UI.Mappings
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
---@class Config.UI
---@field border string|table Window border style.
---@field width integer Window width in columns.
---@field height integer Window height in rows.
---@field title string Window title text.
---@field mappings Config.UI.Mappings Keymap name -> keybinding.

--- User-excluded filetypes and buftypes.
---@class Config.Excluded
---@field filetypes string[] Filetype names to ignore.
---@field buftypes string[] Buftype names to ignore.

--- Automatic detection toggles per category.
---@class ConfigDetection
---@field LSP boolean Suggest missing LSP servers.
---@field Formatter boolean Suggest missing formatters.
---@field Linter boolean Suggest missing linters.
---@field DAP boolean Suggest missing debug adapters.

--- Full Mason Scout configuration.
---@class Config
---@field ui Config.UI
---@field excluded Config.Excluded
---@field detection ConfigDetection

-- ============================================================================
-- UI (shared contract)
-- ============================================================================

---@class TabItem
---@field name string Package name.
---@field description string Package description.
---@field installed boolean Whether the package is installed.
---@field selected boolean Whether the item is selected.
---@field recommended boolean Whether the package is recommended.

---@class Handlers
---@field on_install? fun(pkg_names: string[], on_done?: fun(pkg_name: string, success: boolean))
---@field on_uninstall? fun(pkg_names: string[], on_done?: fun(pkg_name: string, success: boolean))
