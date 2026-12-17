local server = vim.env.YAMLLS or "yaml-language-server"
assert(vim.fn.executable(server) == 1, "Install yaml-language-server or set YAMLLS to its executable path")

vim.opt.runtimepath:prepend(vim.uv.cwd())

local root = vim.fn.tempname() .. " local manifests"
local cache = root .. "/cache"
local core = cache .. "/yannh/kubernetes-json-schema/master-standalone-strict"
local crds = cache .. "/datreeio/CRDs-catalog/example.org"
vim.fn.mkdir(core, "p")
vim.fn.mkdir(crds, "p")

local function write_schema(path, required_property)
	local content = vim.json.encode({ type = "object", required = { required_property } })
	assert(vim.fn.writefile({ content }, path) == 0)
	return vim.uri_from_fname(path)
end

local pod = write_schema(core .. "/pod-v1.json", "podField")
local service = write_schema(core .. "/service-v1.json", "serviceField")
local widget = write_schema(crds .. "/widget_v1.json", "widgetField")
local plugin = require("k8s-yaml-schemas")
plugin.setup({ local_schema_cache_path = cache, disable_update = true, log_level = "warn" })

local original = {
	"---",
	"apiVersion: v1",
	"kind: Pod",
	"---",
	"--- # unrelated",
	"other: true",
	"---",
	"apiVersion: example.org/v1",
	"kind: Unknown",
	"---",
	"apiVersion: example.org/v1",
	"kind: Widget",
}
local reordered = {
	"apiVersion: example.org/v1",
	"kind: Widget",
	"---",
	"apiVersion: v1",
	"kind: Service",
	"---",
	"apiVersion: v1",
	"kind: Pod",
	"sops: {}",
}
local path = root .. "/multi.yaml"
assert(vim.fn.writefile(original, path) == 0)
vim.cmd.edit(vim.fn.fnameescape(path))
local bufnr = vim.api.nvim_get_current_buf()
vim.bo[bufnr].filetype = "yaml"
local client_id = assert(vim.lsp.start({
	name = "yamlls",
	cmd = { server, "--stdio" },
	root_dir = root,
	settings = { yaml = { schemaStore = { enable = false }, kubernetesCRDStore = { enable = false } } },
}))

local function attachment()
	return vim.b[bufnr].k8s_schemas_attachment
end

local function expect(expected, sequence)
	local arrived = vim.wait(10000, function()
		local active = attachment()
		if not active or not vim.deep_equal(active.sequence, sequence) then
			return false
		end
		local actual = {}
		for _, diagnostic in ipairs(vim.diagnostic.get(bufnr)) do
			local property = diagnostic.message:match('^Missing property "([^"]+)"%.$')
			if not property or actual[diagnostic.lnum + 1] then
				return false
			end
			actual[diagnostic.lnum + 1] = property
		end
		return vim.deep_equal(expected, actual)
	end, 20)
	assert(arrived, "Unexpected schema or diagnostics: " .. vim.inspect(vim.diagnostic.get(bufnr)))
end

local function edit(lines)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
	vim.api.nvim_exec_autocmds("TextChanged", { buffer = bufnr })
end

expect({ [2] = "podField", [11] = "widgetField" }, { pod, false, false, false, widget })
local first_bundle = attachment().generated_path
assert(vim.fn.filereadable(first_bundle) == 1)

edit(reordered)
expect({ [1] = "widgetField", [4] = "serviceField" }, { widget, service, false })
assert(vim.fn.filereadable(first_bundle) == 0, "Replaced schema bundle was not removed")

local second_bundle = attachment().generated_path
local override = root .. "/override.json"
local override_uri = vim.uri_from_fname(override)
assert(vim.fn.writefile({ "{}" }, override) == 0)
require("k8s-yaml-schemas.select").set_schema(bufnr, override_uri, "test override")
edit(original)
expect({}, nil)
assert(attachment().url == override_uri, "Editing replaced the manual schema choice")
assert(vim.fn.filereadable(second_bundle) == 0, "Manually overridden schema bundle was not removed")

plugin.reset_schema(bufnr)
expect({ [2] = "podField", [11] = "widgetField" }, { pod, false, false, false, widget })

local new_resource = write_schema(crds .. "/unknown_v1.json", "unknownField")
vim.cmd.K8sSchemasReload()
expect({ [2] = "podField", [8] = "unknownField", [11] = "widgetField" }, { pod, false, false, new_resource, widget })

local final_bundle = attachment().generated_path
vim.api.nvim_buf_delete(bufnr, { force = true })
assert(vim.fn.filereadable(final_bundle) == 0, "Unloaded buffer's schema bundle was not removed")
vim.lsp.get_client_by_id(client_id):stop()
print("Local multi-document yamlls integration passed")
