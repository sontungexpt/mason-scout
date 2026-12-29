---@class mason-scout.mason
local M = {}

--- A Mason package entry with its install state.
---@class mason-scout.mason.Package
---@field name string Package name.
---@field spec RegistryPackageSpec Underlying Mason package spec.
---@field installed boolean Whether the package is installed.

--- Options for `find_pkgs()`.
---@class mason-scout.mason.FindOpts
---@field category? mason-scout.Category Restrict results to one Mason category.
---@field include_deprecated? boolean Include deprecated packages. Default: false.

--- Find Mason packages matching the given languages.
---
--- A package matches when it declares at least one language equal to a
--- requested language. Packages that do not declare any language are never matched.
---@param languages string|string[] Language id(s) to match (e.g. buffer filetype).
---@param opts? mason-scout.mason.FindOpts
---@return mason-scout.mason.Package[] pkgs
---@return integer total
M.find_pkgs = function(languages, opts)
    local wanted = {}

    if type(languages) == "string" then
        if languages == "" then
            return {}, 0
        end
        wanted[languages:lower()] = true
    else
        for i = 1, #(languages or {}) do
            local lang = languages[i]
            if lang and lang ~= "" then
                wanted[lang:lower()] = true
            end
        end
        if next(wanted) == nil then
            return {}, 0
        end
    end

    local category = opts and opts.category
    local include_deprecated = opts and opts.include_deprecated or false
    local registry = require("mason-registry")

    local installed = {}
    for _, name in ipairs(registry.get_installed_package_names()) do
        installed[name] = true
    end

    local matched = {}
    local total = 0

    ---@type RegistryPackageSpec[]
    local specs = registry.get_all_package_specs()
    for i = 1, #specs do
        local spec = specs[i]
        local cats = spec.categories
        if not cats or not next(cats) then
            goto continue
        end
        if not include_deprecated and spec.deprecation then
            goto continue
        end

        if category then
            local ok = false
            for c = 1, #cats do
                if cats[c] == category then
                    ok = true
                    break
                end
            end
            if not ok then
                goto continue
            end
        end

        local pkg_langs = spec.languages
        if not pkg_langs or #pkg_langs == 0 then
            goto continue
        end

        for j = 1, #pkg_langs do
            local pkg_lang = pkg_langs[j]:lower()
            if wanted[pkg_lang] then
                total = total + 1
                matched[total] = {
                    name = spec.name,
                    spec = spec,
                    installed = installed[spec.name] or false,
                }
                break
            end
        end

        ::continue::
    end

    return matched, total
end

--- Check whether a Mason package is installed.
---@param pkg_name string Package name.
---@return boolean installed
M.is_installed = function(pkg_name)
    if not pkg_name or pkg_name == "" then
        return false
    end
    return require("mason-registry").is_installed(pkg_name)
end

--- Install Mason packages by name.
---
--- Refreshes the Mason registry first so newly available packages are visible.
--- Already-installed, unknown, or in-progress packages are skipped.
--- One failing package does not abort the rest of the batch.
---@param pkg_names string|string[] Package name(s) to install.
---@param on_done? fun(pkg_name: string, success: boolean) Called for each package when its operation completes.
M.install = function(pkg_names, on_done)
    if type(pkg_names) == "string" then
        pkg_names = { pkg_names }
    end

    local registry = require("mason-registry")
    local logger = require("mason-scout.logger")

    registry.refresh(vim.schedule_wrap(function()
        local seen = {}

        for i = 1, #pkg_names do
            local pkg_name = pkg_names[i]
            if not seen[pkg_name] then
                seen[pkg_name] = true

                if not registry.has_package(pkg_name) then
                    logger.warn(("Package %s not found in Mason registry."):format(pkg_name))
                    if on_done then on_done(pkg_name, false) end
                elseif registry.is_installed(pkg_name) then
                    logger.info(("%s is already installed."):format(pkg_name))
                    if on_done then on_done(pkg_name, false) end
                else
                    local pkg = registry.get_package(pkg_name)
                    if pkg:is_installing() then
                        logger.info(("%s is already being installed."):format(pkg_name))
                        if on_done then on_done(pkg_name, false) end
                    else
                        logger.info(("Installing %s..."):format(pkg_name))
                        pkg:install({}, vim.schedule_wrap(function(success, err)
                            if success then
                                logger.info(("%s installed successfully."):format(pkg_name))
                            else
                                logger.error(("Failed to install %s: %s"):format(pkg_name, tostring(err)))
                            end
                            if on_done then
                                on_done(pkg_name, success == true)
                            end
                        end))
                    end
                end
            end
        end
    end))
end

--- Uninstall Mason packages by name.
---@param pkg_names string|string[] Package name(s) to uninstall.
---@param on_done? fun(pkg_name: string, success: boolean) Called for each package when its operation completes.
M.uninstall = function(pkg_names, on_done)
    if type(pkg_names) == "string" then
        pkg_names = { pkg_names }
    end

    local registry = require("mason-registry")
    local logger = require("mason-scout.logger")

    for i = 1, #pkg_names do
        local pkg_name = pkg_names[i]

        if not registry.has_package(pkg_name) then
            logger.warn(("Package %s not found in Mason registry."):format(pkg_name))
            if on_done then on_done(pkg_name, false) end
        elseif not registry.is_installed(pkg_name) then
            if on_done then on_done(pkg_name, false) end
        else
            local pkg = registry.get_package(pkg_name)
            if pkg:is_uninstalling() or pkg:is_installing() then
                if on_done then on_done(pkg_name, false) end
            else
                logger.info(("Uninstalling %s..."):format(pkg_name))
                pkg:uninstall({}, vim.schedule_wrap(function(success, err)
                    if success then
                        logger.info(("%s uninstalled successfully."):format(pkg_name))
                    else
                        logger.error(("Failed to uninstall %s: %s"):format(pkg_name, tostring(err)))
                    end
                    if on_done then
                        on_done(pkg_name, success == true)
                    end
                end))
            end
        end
    end
end

return M
