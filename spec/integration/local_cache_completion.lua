local server = vim.env.YAMLLS or "yaml-language-server"
assert(vim.fn.executable(server) == 1, "Install yaml-language-server or set YAMLLS to its executable path")
local scenario = arg[1]
assert(scenario == "updated" or scenario == "new" or scenario == "cold", "Expected scenario: updated, new, or cold")
local cold = scenario == "cold"

vim.opt.runtimepath:prepend(vim.uv.cwd())

local root = vim.fn.tempname() .. " schema refresh"
local cache = root .. "/cache"
local upstream = root .. "/upstream"
local repo = cache .. "/fixture/crds"
local group = "example.org"
vim.fn.mkdir(upstream .. "/" .. group, "p")

local function git(directory, ...)
	local args = { "git", "-C", directory }
	vim.list_extend(args, { ... })
	local result = vim.system(args, { text = true }):wait()
	assert(result.code == 0, result.stderr)
end

local function write_schema(kind, property)
	local schema = {
		type = "object",
		properties = {
			spec = { type = "object", properties = { [property] = { type = "string" } } },
		},
	}
	local path = upstream .. "/" .. group .. "/" .. kind:lower() .. "_v1.json"
	assert(vim.fn.writefile({ vim.json.encode(schema) }, path) == 0)
end

git(upstream, "init", "-q", "-b", "main")
git(upstream, "config", "user.name", "Cache Test")
git(upstream, "config", "user.email", "cache-test@example.org")
write_schema("Widget", "oldField")
git(upstream, "add", ".")
git(upstream, "commit", "-qm", "Initial schema")
if not cold then
	vim.fn.mkdir(cache .. "/fixture", "p")
	git(cache, "clone", "-q", upstream, repo)
end

local plugin = require("k8s-yaml-schemas")
plugin.config.schemas_table = { crds = { repo = "/fixture/crds", branch = "main" } }
local refresh_finished = false
vim.notify = function(message)
	if message:find("finished checking for and downloading updates", 1, true) then
		refresh_finished = true
	end
end
if not cold then
	plugin.setup({ local_schema_cache_path = cache, disable_update = true, log_level = "info" })
	local indexed = vim.wait(5000, function()
		return plugin.schemas_map ~= nil
	end)
	assert(indexed, "Initial cache index did not load")
end

local function open_manifest(kind)
	local path = root .. "/" .. kind .. ".yaml"
	assert(vim.fn.writefile({ "apiVersion: " .. group .. "/v1", "kind: " .. kind, "spec:", "  " }, path) == 0)
	vim.cmd.edit(vim.fn.fnameescape(path))
	local bufnr = vim.api.nvim_get_current_buf()
	vim.bo[bufnr].filetype = "yaml"
	local client_id = assert(vim.lsp.start({
		name = "yamlls",
		cmd = { server, "--stdio" },
		root_dir = root,
		settings = { yaml = { schemaStore = { enable = false }, kubernetesCRDStore = { enable = false } } },
	}))
	return bufnr, client_id
end

local bufnr, client_id = open_manifest(scenario == "updated" and "Widget" or "NewResource")

local blink_trigger, blink_context, blink_completion
if vim.env.BLINK_CMP then
	vim.opt.runtimepath:append(vim.env.BLINK_CMP)
	require("blink.cmp").setup({ fuzzy = { implementation = "lua" } })
	blink_trigger = require("blink.cmp.completion.trigger")
	blink_completion = require("blink.cmp.sources.lsp.completion")
	vim.opt.virtualedit = "onemore"
	vim.api.nvim_win_set_cursor(0, { 4, 2 })
	blink_context = { id = -10, bufnr = bufnr, cursor = { 4, 2 }, trigger = { kind = "manual" } }
end

local function completion_labels(bufnr)
	local client = vim.lsp.get_client_by_id(client_id)
	local response = client:request_sync("textDocument/completion", {
		textDocument = { uri = vim.uri_from_bufnr(bufnr) },
		position = { line = 3, character = 2 },
	}, 1000, bufnr)
	local labels = {}
	for _, item in ipairs(response and response.result and response.result.items or {}) do
		labels[item.label] = true
	end
	return labels
end

local function expect_completion(bufnr, property, absent)
	local labels
	local found = vim.wait(8000, function()
		labels = completion_labels(bufnr)
		return labels[property] and (not absent or not labels[absent])
	end, 50)
	assert(found, "Expected completion for " .. property .. ", got " .. vim.inspect(labels))
end

local function blink_labels(context)
	local labels
	local client = vim.lsp.get_client_by_id(client_id)
	blink_completion.get_completion_for_client(context, client, {}):map(function(response)
		labels = {}
		for _, item in ipairs(response.items) do
			labels[item.label] = true
		end
	end)
	local completed = vim.wait(5000, function()
		return labels ~= nil
	end)
	assert(completed, "Blink completion did not return")
	return labels
end

assert(vim.wait(5000, function()
	return vim.lsp.buf_is_attached(bufnr, client_id)
end))

local refreshed_field
if scenario == "updated" then
	expect_completion(bufnr, "oldField")
	refreshed_field = "updatedField"
	write_schema("Widget", refreshed_field)
else
	refreshed_field = "newResourceField"
	assert(not completion_labels(bufnr)[refreshed_field])
	write_schema("NewResource", refreshed_field)
end
if blink_context then
	blink_trigger.context = blink_context
	assert(not blink_labels(blink_context)[refreshed_field], "Blink did not start with an empty or stale result")
end
git(upstream, "add", ".")
git(upstream, "commit", "-qm", "Refresh schemas")

if cold then
	assert(not vim.uv.fs_stat(cache), "First refresh must start without a cache directory")
	-- Keep the clone offline while exercising the plugin's real first-download path.
	local system = vim.system
	vim.system = function(args, opts, on_exit)
		if args[1] == "git" and args[2] == "clone" then
			args[#args - 1] = upstream
		end
		return system(args, opts, on_exit)
	end
	plugin.setup({ local_schema_cache_path = cache, log_level = "info" })
	vim.system = system
else
	plugin.update_local_cache()
end
local downloaded = vim.wait(8000, function()
	return refresh_finished
end)
assert(downloaded, "No cache completion notification")
expect_completion(bufnr, refreshed_field, scenario == "updated" and "oldField" or nil)
if blink_context then
	assert(blink_trigger.context ~= blink_context, "Blink kept the completion context from before the refresh")
	local fresh_context = vim.tbl_extend("force", blink_context, { id = blink_context.id + 1 })
	assert(blink_labels(fresh_context)[refreshed_field], "Blink did not return the refreshed completion")
	print("Blink returned the refreshed schema completions")
end

vim.lsp.get_client_by_id(client_id):stop()
print("Completion for " .. scenario .. " CRD schema passed without reopening the buffer")
