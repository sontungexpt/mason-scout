-- ============================================================================
-- Package catalog (recommended packages)
-- ============================================================================
--
-- Curated packages indexed by normalized Mason language.
--
-- Each package maps to a category bitmask:
--   language -> package name -> category mask
--
-- Keywords must match the lowercased values in Mason package `languages`.
--
-- Packages not present in the registry, deprecated packages, and packages
-- with incompatible language metadata must never be recommended.
--
-- This data is intentionally static. Registry availability, installation
-- status, and category validation are handled elsewhere.

local bit = bit or require("bit")

local LSP       = 1
local FORMATTER = 2
local LINTER    = 4
local DAP       = 8
local RUNTIME   = 16
local COMPILER  = 32

local CATEGORY_BIT = {
    LSP       = LSP,
    Formatter = FORMATTER,
    Linter    = LINTER,
    DAP       = DAP,
    Runtime   = RUNTIME,
    Compiler  = COMPILER,
}

local catalog = {}

-- ============================================================================
-- Lua
-- ============================================================================

catalog.lua = {
    ["lua-language-server"] = LSP,
    stylua = FORMATTER,
    selene = LINTER,
}

-- ============================================================================
-- Python
-- ============================================================================

catalog.python = {
    -- Language intelligence / type checking
    basedpyright = LSP,
    pyrefly = LSP,

    -- Unified fast linter and formatter
    ruff = FORMATTER + LINTER,

    -- Debugging
    debugpy = DAP,
}

-- ============================================================================
-- JavaScript / TypeScript
-- ============================================================================

local javascript_typescript = {
    -- Language intelligence
    vtsls = LSP,

    -- Fast native Rust formatter and linter
    oxfmt = FORMATTER,
    oxlint = LINTER,

    -- ESLint compatibility for projects relying on ESLint plugins/configuration
    ["eslint-lsp"] = LSP + LINTER,

    -- Debugging
    ["js-debug-adapter"] = DAP,
}

catalog.javascript = javascript_typescript
catalog.typescript = javascript_typescript

-- ============================================================================
-- Vue
-- ============================================================================

catalog.vue = {
    ["vue-language-server"] = LSP,

    -- Oxfmt's Vue support currently uses its npm distribution.
    -- Keep Prettierd as the straightforward Mason recommendation.
    prettierd = FORMATTER,
}

-- ============================================================================
-- Svelte
-- ============================================================================

catalog.svelte = {
    ["svelte-language-server"] = LSP,
    prettierd = FORMATTER,
}

-- ============================================================================
-- Shell
-- ============================================================================

local bash = {
    ["bash-language-server"] = LSP,
    shellcheck = LINTER,
    shfmt = FORMATTER,
}

catalog.bash = bash

catalog.sh = {
    ["bash-language-server"] = LSP,
    shellcheck = LINTER,
    shfmt = FORMATTER,
}

catalog.shell = {
    shfmt = FORMATTER,
    shellcheck = LINTER,
}

-- ============================================================================
-- HTML
-- ============================================================================

catalog.html = {
    ["html-lsp"] = LSP,
    ["emmet-language-server"] = LSP,
    ["tailwindcss-language-server"] = LSP,
    oxfmt = FORMATTER,
}

-- ============================================================================
-- CSS
-- ============================================================================

catalog.css = {
    ["css-lsp"] = LSP,
    ["tailwindcss-language-server"] = LSP,

    oxfmt = FORMATTER,
}

-- ============================================================================
-- JSON
-- ============================================================================

catalog.json = {
    ["json-lsp"] = LSP,

    oxfmt = FORMATTER,
}

-- ============================================================================
-- YAML
-- ============================================================================

catalog.yaml = {
    ["yaml-language-server"] = LSP,

    yamllint = LINTER,
    oxfmt = FORMATTER,
}

-- ============================================================================
-- TOML
-- ============================================================================

catalog.toml = {
    -- Primary TOML language server and formatter
    tombi = LSP + FORMATTER,

    -- Fast general-purpose TOML formatter
    oxfmt = FORMATTER,
}

-- ============================================================================
-- Markdown
-- ============================================================================

catalog.markdown = {
    marksman = LSP,

    -- Fast native Markdown linting
    rumdl = LINTER,

    -- Fast formatting
    oxfmt = FORMATTER,
}

-- ============================================================================
-- Java
-- ============================================================================

catalog.java = {
    jdtls = LSP,

    ["java-debug-adapter"] = DAP,
    ["java-test"] = DAP,
    ["google-java-format"] = FORMATTER,
    checkstyle = LINTER,
}

-- ============================================================================
-- Kotlin
-- ============================================================================

catalog.kotlin = {
    -- Official Kotlin language server (currently alpha)
    ["kotlin-lsp"] = LSP,

    -- Formatting and linting
    ktfmt = FORMATTER,
    detekt = LINTER,
}

-- ============================================================================
-- Rust
-- ============================================================================

catalog.rust = {
    ["rust-analyzer"] = LSP,
    codelldb = DAP,
}

-- ============================================================================
-- C
-- ============================================================================

local c_cpp = {
    clangd = LSP,
    ["clang-format"] = FORMATTER,
    ["clang-tidy"] = LINTER,
    codelldb = DAP,
}

catalog.c = c_cpp

-- ============================================================================
-- C++
-- ============================================================================

catalog.cpp = c_cpp

-- ============================================================================
-- CMake
-- ============================================================================

catalog.cmake = {
    neocmakelsp = LSP,

    cmakelang = FORMATTER + LINTER,
}

-- ============================================================================
-- Zig
-- ============================================================================

catalog.zig = {
    zls = LSP,
    codelldb = DAP,
}

-- ============================================================================
-- Go
-- ============================================================================

catalog.go = {
    gopls = LSP,

    gofumpt = FORMATTER,
    goimports = FORMATTER,

    ["golangci-lint"] = LINTER,

    delve = DAP,
}

-- ============================================================================
-- C#
-- ============================================================================

catalog["c#"] = {
    ["roslyn-language-server"] = LSP,
    netcoredbg = DAP,
}

-- ============================================================================
-- SQL
-- ============================================================================

catalog.sql = {
    ["postgres-language-server"] = LSP,

    sqlfluff = FORMATTER + LINTER,
    ["sql-formatter"] = FORMATTER,
    pgformatter = FORMATTER,
}

catalog.postgres = catalog.sql

-- ============================================================================
-- HTTP
-- ============================================================================

catalog.http = {
    ["kulala-fmt"] = FORMATTER,
}

-- ============================================================================
-- XML
-- ============================================================================

catalog.xml = {
    lemminx = LSP,
    xmlformatter = FORMATTER,
}

-- ============================================================================
-- Module
-- ============================================================================

---@alias (private) mason-scout.catalog.Category "LSP" | "DAP" | "Formatter" | "Linter" | "Runtime" | "Compiler"

local M = {}

--- Check whether a package is recommended for a language and category.
---@param lang string Language (e.g. "lua", "python")
---@param pkg_name string Mason package name
---@param category mason-scout.catalog.Category Package category
---@return boolean
function M.has(lang, pkg_name, category)
    if type(lang) ~= "string" or lang == ""
        or type(pkg_name) ~= "string" or pkg_name == ""
    then
        return false
    end

    local category_bit = CATEGORY_BIT[category]
    if not category_bit then
        return false
    end

    local by_lang = catalog[lang:lower()]
    if not by_lang then
        return false
    end

    local mask = by_lang[pkg_name]

    return mask ~= nil and bit.band(mask, category_bit) ~= 0
end

return M
