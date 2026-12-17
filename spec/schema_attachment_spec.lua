describe("schema attachment", function()
	local module
	local original_vim
	local original_blink_trigger
	local buffers
	local client
	local applied_settings
	local removed_file
	local first = "/tmp/YAML manifests/first.yaml"
	local second = "/tmp/YAML manifests/second.yaml"
	local schema = "https://example.com/schema.json"

	before_each(function()
		original_vim = _G.vim
		original_blink_trigger = package.loaded["blink.cmp.completion.trigger"]
		removed_file = nil
		buffers = { {}, {} }
		client = { id = 1, config = {}, settings = {} }
		function client:notify(method, params)
			assert.are.equal("workspace/didChangeConfiguration", method)
			applied_settings = params.settings
		end
		_G.vim = {
			api = {
				nvim_buf_get_name = function(bufnr)
					return ({ first, second })[bufnr]
				end,
				nvim_exec_autocmds = function() end,
			},
			b = buffers,
			lsp = {
				get_clients = function()
					return { client }
				end,
				get_client_by_id = function()
					return client
				end,
			},
			notify = function() end,
			uv = {
				fs_unlink = function(path)
					removed_file = path
				end,
			},
			list_extend = function(list, items)
				for _, item in ipairs(items) do
					list[#list + 1] = item
				end
				return list
			end,
			tbl_contains = function(list, item)
				for _, entry in ipairs(list) do
					if entry == item then
						return true
					end
				end
				return false
			end,
			tbl_filter = function(keep, list)
				local result = {}
				for _, item in ipairs(list) do
					if keep(item) then
						result[#result + 1] = item
					end
				end
				return result
			end,
			uri_from_fname = function(filename)
				return "file://" .. filename:gsub(" ", "%%20")
			end,
		}
		module = require("k8s-yaml-schemas")
	end)

	after_each(function()
		package.loaded["k8s-yaml-schemas"] = nil
		package.loaded["blink.cmp.completion.trigger"] = original_blink_trigger
		_G.vim = original_vim
	end)

	it("matches both encoded and decoded document paths and updates live client settings", function()
		module.attach_schema(schema, "first", 1)
		assert.are.equal(client.settings, applied_settings)
		assert.same(
			{ "/tmp/YAML manifests/first.yaml", "/tmp/YAML%20manifests/first.yaml" },
			applied_settings.yaml.schemas[schema]
		)
	end)

	it("preserves other buffers when overriding a schema shared by two manifests", function()
		local override = "https://example.com/override.json"
		module.attach_schema(schema, "first", 1)
		module.attach_schema(schema, "second", 2)
		assert.are.equal(4, #applied_settings.yaml.schemas[schema])

		module.attach_schema(override, "override", 2)
		local schemas = applied_settings.yaml.schemas
		assert.same(buffers[1].k8s_schemas_attachment.patterns, schemas[schema])
		assert.same(buffers[2].k8s_schemas_attachment.patterns, schemas[override])
	end)

	it("releases the generated sequence when a schema is selected manually", function()
		local generated = "/tmp/generated.json"
		local url = "file://" .. generated
		module.attach_schema(url, "automatic sequence", 1, {
			automatic = true,
			sequence = { schema, false },
			generated_path = generated,
		})
		assert.equals("local", buffers[1].k8s_schemas_per_document)
		module.attach_schema(schema, "manual selection", 1)
		assert.equals(generated, removed_file)
		assert.is_nil(applied_settings.yaml.schemas[url])
		assert.is_nil(buffers[1].k8s_schemas_per_document)
		assert.is_nil(buffers[1].k8s_schemas_attachment.automatic)
	end)

	it("ends a prefetched Blink completion only for the buffer receiving the schema", function()
		local blink = { context = { bufnr = 1 } }
		blink.hide = function()
			blink.context = nil
		end
		package.loaded["blink.cmp.completion.trigger"] = blink
		module.attach_schema(schema, "other buffer", 2)
		assert.same({ bufnr = 1 }, blink.context)
		module.attach_schema(schema, "active buffer", 1)
		assert.is_nil(blink.context)
	end)
end)
