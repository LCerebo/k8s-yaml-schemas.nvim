describe("local cache indexing", function()
	local plugin, scans, config
	local original_vim, original_plugin, original_worker

	before_each(function()
		original_vim = _G.vim
		original_plugin = package.loaded["k8s-yaml-schemas.init"]
		original_worker = package.loaded["k8s-yaml-schemas.cache_index"]
		package.loaded["k8s-yaml-schemas.init"] = nil
		scans = {}
		package.loaded["k8s-yaml-schemas.cache_index"] = {
			scan = function(root, sources, done)
				scans[#scans + 1] = { root = root, done = done }
			end,
		}
		_G.vim = {
			fn = {
				fnamemodify = function(path)
					return path
				end,
				expand = function(path)
					return path
				end,
			},
			fs = {
				normalize = function(path)
					return path:gsub("/+$", "")
				end,
			},
			lsp = {
				get_clients = function()
					return {}
				end,
			},
			tbl_keys = function()
				return { "crds" }
			end,
			tbl_count = function()
				return 1
			end,
			-- These tests keep the source configuration fixed and vary the cache path.
			deep_equal = function()
				return true
			end,
		}
		plugin = require("k8s-yaml-schemas.init")
		plugin.config.disable_update = true
		config = plugin.config
		config.local_schema_cache_path = "/old-cache"
		config.schemas_table = { crds = { repo = "/example/crds", branch = "main" } }
	end)

	after_each(function()
		_G.vim = original_vim
		package.loaded["k8s-yaml-schemas.init"] = original_plugin
		package.loaded["k8s-yaml-schemas.cache_index"] = original_worker
	end)

	it("keeps the previous lookup and picker results until the rebuilt index is ready", function()
		local first = { schemas = { widget = "first" }, files = { crds = { { path = "first.json" } } } }
		local second = { schemas = { widget = "second" }, files = { crds = { { path = "second.json" } } } }
		plugin.load_schema_map()
		assert.is_nil(plugin.schemas_map)
		scans[1].done(first)
		plugin.load_schema_map()
		assert.same(first.schemas, plugin.schemas_map)
		assert.same(first.files.crds, plugin.local_source_files({ name = "crds" }))
		scans[2].done(second)
		assert.same(second.schemas, plugin.schemas_map)
		assert.same(second.files.crds, plugin.local_source_files({ name = "crds" }))
	end)

	it("coalesces queued refreshes and discards results for a superseded cache path", function()
		plugin.load_schema_map()
		config.local_schema_cache_path = "/new-cache"
		plugin.load_schema_map()
		plugin.load_schema_map()
		assert.equals(1, #scans)
		scans[1].done({ schemas = { stale = "stale" }, files = {} })
		assert.is_nil(plugin.schemas_map)
		assert.equals(2, #scans)
		assert.equals("/new-cache", scans[2].root)
		scans[2].done({ schemas = { current = "current" }, files = {} })
		assert.same({ current = "current" }, plugin.schemas_map)
	end)

	describe("download notifications", function()
		local commands, notices, ttl_writes

		before_each(function()
			commands, notices, ttl_writes = {}, {}, 0
			config.schemas_table.core = { repo = "/example/core", branch = "main" }
			vim.tbl_count = function()
				return 2
			end
			vim.fs.joinpath = function(...)
				return table.concat({ ... }, "/")
			end
			vim.uv = {
				fs_stat = function()
					return { type = "directory" }
				end,
			}
			vim.schedule_wrap = function(callback)
				return callback
			end
			vim.trim = function(value)
				return value
			end
			vim.system = function(_, _, callback)
				commands[#commands + 1] = callback
			end
			vim.notify = function(message, level)
				notices[#notices + 1] = { message = message, level = level }
			end
			plugin.update_ttl_file = function()
				ttl_writes = ttl_writes + 1
			end
		end)

		it("announces one start and waits for every source to finish", function()
			plugin.update_local_cache()
			plugin.update_local_cache()
			assert.equals(2, #commands)
			assert.equals(1, #notices)
			assert.matches("starting local cache refresh", notices[1].message, 1, true)
			assert.equals(2, notices[1].level)
			commands[1]({ code = 0 })
			assert.equals(1, #notices)
			assert.equals(0, #scans)
			commands[2]({ code = 0 })
			assert.equals(2, #notices)
			assert.matches("finished checking for and downloading updates", notices[2].message, 1, true)
			assert.equals(2, notices[2].level)
			assert.equals(1, ttl_writes)
			assert.equals(1, #scans)
		end)

		it("reports partial failure without recording a successful refresh", function()
			plugin.update_local_cache()
			commands[1]({ code = 1, stderr = "connection failed" })
			assert.equals(2, #notices)
			assert.equals(4, notices[2].level)
			commands[2]({ code = 0 })
			assert.equals(3, #notices)
			assert.matches("1 of 2 sources failed", notices[3].message, 1, true)
			assert.equals(3, notices[3].level)
			assert.equals(0, ttl_writes)
			assert.equals(1, #scans)
		end)
	end)
end)
