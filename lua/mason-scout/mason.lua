local M = {}

local registry = require("mason-registry")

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

--- Find Mason packages matching the given languages.
---
--- A package matches when it declares at least one language equal to a
--- requested language. Packages that do not declare any language are never matched.
---@param languages string[] Language ids to match (e.g. buffer filetype).
---@param opts? FindPkgsOpts
---@return MasonPkg[] pkgs Flat list of matched packages.
---@return integer count Number of matched packages.
M.find_pkgs = function(languages, opts)
    if next(languages) == nil then
        return {}, 0
    end

    local category = opts and opts.category
    local include_deprecated = opts and opts.include_deprecated or false

    -- Normalize languages: lowercase set for lookup (deduplicated).
    local wanted = {}
    for i = 1, #languages do
        local lang = languages[i]
        if lang ~= "" then
            wanted[lang:lower()] = true
        end
    end

    -- Installed-package lookup set, built exactly once per call.
    local installed = {}
    local installed_names = registry.get_installed_package_names()
    for i = 1, #installed_names do
        installed[installed_names[i]] = true
    end

    -- Filter specs and collect language matches.
    local matched, count = {}, 0

    ---@type RegistryPackageSpec[]
    local specs = registry.get_all_package_specs()
    for i = 1, #specs do
        local spec = specs[i]
        local cats = spec.categories

        if cats and next(cats) and (include_deprecated or not spec.deprecation) then
            local in_category = true
            if category then
                in_category = false
                for c = 1, #cats do
                    if cats[c] == category then
                        in_category = true
                        break
                    end
                end
            end

            if in_category then
                local pkg_langs = spec.languages
                if pkg_langs and #pkg_langs > 0 then
                    for j = 1, #pkg_langs do
                        if wanted[pkg_langs[j]:lower()] then
                            count = count + 1
                            matched[count] = {
                                name = spec.name,
                                spec = spec,
                                installed = installed[spec.name] or false,
                            }
                            break
                        end
                    end
                end
            end
        end
    end

    return matched, count
end

--- Check whether a Mason package is installed.
---@param pkg_name string Package name.
---@return boolean installed
M.is_installed = function(pkg_name)
    if not pkg_name or pkg_name == "" then
        return false
    end
    return registry.is_installed(pkg_name)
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
