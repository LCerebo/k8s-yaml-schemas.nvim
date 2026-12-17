local source_config = require("k8s-yaml-schemas.sources")
local cache_index = require("k8s-yaml-schemas.cache_index")
local documents = require("k8s-yaml-schemas.documents")

local M = {
	config = {
		schema_mode = "local",
		local_schema_cache_path = "~/.local/share/k8s-yaml-schemas",
		cache_ttl_hours = 12,
		disable_update = false,
		log_level = "info",
		schemas_table = {
			crds = { repo = "/datreeio/CRDs-catalog", branch = "main" },
			k8s_core = {
				repo = "/yannh/kubernetes-json-schema",
				subfolder = "master-standalone-strict",
				branch = "master",
			},
			kustomize = {
				repo = "/schemastore/schemastore",
				subfolder = "src/schemas/json",
				file = "kustomization.json",
				branch = "master",
			},
		},
		github_headers = {
			Accept = "application/vnd.github+json",
			["X-GitHub-Api-Version"] = "2022-11-28",
		},
		multi_document = true,
	},
}

local log_levels = { trace = 0, debug = 1, info = 2, warn = 3, error = 4 }
local configured_sources
local cache_updates = {}
local indexed_files, indexed_root, indexed_sources
local pending_index, indexing
local edit_timers = {}

local function reset_blink_completion(bufnr)
	-- Blink can reuse a complete (even empty) result until the active context ends.
	-- Its public hide() ignores prefetched results if the completion menu is closed.
	local trigger = package.loaded["blink.cmp.completion.trigger"]
	local context = type(trigger) == "table" and trigger.context
	if context and context.bufnr == bufnr and type(trigger.hide) == "function" then
		trigger.hide()
	end
end

function M.log(message, level)
	if log_levels[level] >= log_levels[M.config.log_level] then
		vim.notify(message, log_levels[level])
	end
end

local function cache_path()
	-- :p adds a trailing slash once the directory exists, even during the first clone.
	local absolute = vim.fn.fnamemodify(vim.fn.expand(M.config.local_schema_cache_path), ":p")
	return vim.fs.normalize(absolute, { expand_env = false })
end

function M.is_cache_expired(ttl_file_path, cache_ttl_hours)
	local file = io.open(ttl_file_path, "r")
	if not file then
		return true
	end
	local last_update = tonumber(file:read("*a"))
	file:close()
	return cache_ttl_hours <= 0 or not last_update or os.time() - last_update > cache_ttl_hours * 3600
end

function M.update_ttl_file(ttl_file_path)
	local file = io.open(ttl_file_path, "w")
	if file then
		file:write(tostring(os.time()))
		file:close()
	end
end

local function run(command, done)
	M.log("Executing: " .. table.concat(command, " "), "trace")
	local on_exit = vim.schedule_wrap(function(result)
		if result.code ~= 0 then
			M.log(("%s failed: %s"):format(command[1], vim.trim(result.stderr or "")), "error")
		end
		done(result.code == 0)
	end)
	local ok, err = pcall(vim.system, command, { text = true }, on_exit)
	if not ok then
		M.log(tostring(err), "error")
		done(false)
	end
end

local function update_repository(root, source, done)
	local repo_dir = vim.fs.joinpath(root, source.repo)
	if source.file then
		local destination = vim.fs.joinpath(repo_dir, source.subfolder or "", source.file)
		vim.fn.mkdir(vim.fs.dirname(destination), "p")
		local fd, temporary = vim.uv.fs_mkstemp(destination .. ".XXXXXX")
		if not fd then
			M.log("Could not prepare schema download: " .. tostring(temporary), "error")
			done(false)
			return
		end
		vim.uv.fs_close(fd)
		local url = source_config.github_raw(source) .. "/" .. source.file
		run({ "curl", "-fsSL", "--max-time", "60", "--output", temporary, "--", url }, function(ok)
			if ok then
				local renamed, err = vim.uv.fs_rename(temporary, destination)
				ok = renamed ~= nil
				if not renamed then
					M.log("Could not install downloaded schema: " .. tostring(err), "error")
				end
			end
			if not ok then
				vim.uv.fs_unlink(temporary)
			end
			done(ok)
		end)
		return
	end

	local command
	if vim.uv.fs_stat(vim.fs.joinpath(repo_dir, ".git")) then
		command = { "git", "-C", repo_dir, "pull", "--ff-only" }
	else
		vim.fn.mkdir(vim.fs.dirname(repo_dir), "p")
		command = { "git", "clone", "--depth", "1", "-b", source.branch }
		if source.subfolder then
			vim.list_extend(command, { "--filter=blob:none", "--sparse" })
		end
		vim.list_extend(command, { "https://github.com/" .. source.repo:gsub("^/", "") .. ".git", repo_dir })
	end
	run(command, function(ok)
		if ok and source.subfolder then
			run({ "git", "-C", repo_dir, "sparse-checkout", "set", "--", source.subfolder }, done)
		else
			done(ok)
		end
	end)
end

local function local_sources()
	local sources = {}
	local names = vim.tbl_keys(M.config.schemas_table)
	table.sort(names)
	for _, name in ipairs(names) do
		sources[#sources + 1] = { name = name, local_repo = M.config.schemas_table[name] }
	end
	return sources
end

function M.local_source_files(source)
	if not indexed_root then
		M.load_schema_map()
	end
	if not indexed_files and indexing then
		return nil
	end
	return indexed_files and indexed_files[source.name] or {}
end

local function build_pending_index()
	local request = pending_index
	pending_index = nil
	indexing = true
	cache_index.scan(request.root, request.sources, function(index, err)
		indexing = false
		if pending_index then
			-- A newer refresh or configuration superseded these results.
			build_pending_index()
			return
		end
		if M.config.schema_mode ~= "local" or cache_path() ~= request.root then
			return
		end
		if not index then
			M.log("Could not index the local schema cache: " .. tostring(err), "error")
			return
		end
		M.schemas_map = index.schemas
		indexed_files = index.files
		M.log("Loaded " .. vim.tbl_count(index.schemas) .. " schemas from the local cache.", "debug")
		for _, client in ipairs(vim.lsp.get_clients({ name = "yamlls" })) do
			local buffers_to_reload = {}
			for bufnr in pairs(client.attached_buffers) do
				if vim.api.nvim_buf_is_loaded(bufnr) and vim.bo[bufnr].filetype == "yaml" then
					local previous = vim.b[bufnr].k8s_schemas_attachment
					M.init(bufnr, true)
					if previous and previous.client_id == client.id and vim.startswith(previous.url, "file://") then
						local current = vim.b[bufnr].k8s_schemas_attachment
						if current and current.url == previous.url then
							buffers_to_reload[#buffers_to_reload + 1] = bufnr
						end
					end
				end
			end
			if #buffers_to_reload > 0 then
				-- A pull can change a schema or one of its references without changing its URI.
				local settings = client.settings or client.config.settings
				client:notify("workspace/didChangeConfiguration", { settings = settings })
				for _, bufnr in ipairs(buffers_to_reload) do
					reset_blink_completion(bufnr)
				end
			end
		end
	end)
end

function M.load_schema_map()
	local root, sources = cache_path(), local_sources()
	if indexed_root ~= root or not vim.deep_equal(indexed_sources, sources) then
		M.schemas_map, indexed_files = nil, nil
		indexed_root, indexed_sources = root, sources
	end
	pending_index = { root = root, sources = sources }
	if not indexing then
		build_pending_index()
	end
end

function M.update_local_cache()
	local root = cache_path()
	local sources = M.config.schemas_table
	local total = vim.tbl_count(sources)
	if cache_updates[root] or total == 0 then
		return
	end
	cache_updates[root] = true
	M.log("Kubernetes schemas: starting local cache refresh (checking for downloads).", "info")
	local pending, failures = total, 0
	local function done(ok)
		if not ok then
			failures = failures + 1
		end
		pending = pending - 1
		if pending > 0 then
			return
		end
		cache_updates[root] = nil
		if failures == 0 then
			M.update_ttl_file(vim.fs.joinpath(root, ".k8s_yaml_schemas_ttl"))
			M.log("Kubernetes schemas: finished checking for and downloading updates.", "info")
		else
			local message = "Kubernetes schemas: local cache refresh finished with errors (%d of %d sources failed)."
			M.log(message:format(failures, total), "warn")
		end
		if M.config.schema_mode == "local" and cache_path() == root then
			M.load_schema_map()
		end
	end
	for _, source in pairs(sources) do
		local ok, err = pcall(update_repository, root, source, done)
		if not ok then
			M.log(tostring(err), "error")
			done(false)
		end
	end
end

function M.reload()
	configured_sources = nil
	if M.config.schema_mode == "local" then
		M.load_schema_map()
		local ttl_path = vim.fs.joinpath(cache_path(), ".k8s_yaml_schemas_ttl")
		if not M.config.disable_update and M.is_cache_expired(ttl_path, M.config.cache_ttl_hours) then
			M.update_local_cache()
		end
	else
		pending_index = nil
	end
end

function M.setup(opts)
	M.config = vim.tbl_deep_extend("force", M.config, opts or {})
	if not log_levels[M.config.log_level] then
		vim.notify("Invalid log level; using 'info'.", vim.log.levels.WARN)
		M.config.log_level = "info"
	end
	if M.config.schema_mode ~= "local" and M.config.schema_mode ~= "remote" then
		M.log("Invalid schema_mode; using 'local'.", "warn")
		M.config.schema_mode = "local"
	end
	M.setup_autocmd()
	M.reload()
end

function M.sources()
	if M.config.schema_mode == "local" then
		return local_sources()
	end
	if not configured_sources then
		configured_sources = source_config.load(M.config)
	end
	return configured_sources
end

function M.github_headers()
	return M.config.github_headers
end

function M.source_url(source, api_version, kind)
	return source_config.source_url(source, api_version, kind, M.github_headers())
end

M.split_api_version = source_config.split_api_version

function M.get_resource_key(api_version, kind, style)
	local group, version = M.split_api_version(api_version)
	if not version or not kind then
		return nil
	end
	kind = kind:lower()
	if group == "" then
		return kind .. "-" .. version
	elseif not group:find(".", 1, true) or (style == "k8s" and group:match("%.k8s%.io$")) then
		return kind .. "-" .. source_config.first_group_segment(group) .. "-" .. version
	end
	return group .. "/" .. kind .. "-" .. version
end

function M.extract_api_version_and_kind(content)
	content = "\n" .. content
	local api_version = content:match("\napiVersion:[ \t]*([%w%./%-]+)")
	local kind = content:match("\nkind:[ \t]*([%w%.%-]+)")
	return api_version, kind
end

local function file_patterns(filename)
	local paths = { (filename:gsub("[\\*?%[%]{}()!+@|]", "\\%0")) }
	local encoded = vim.uri_from_fname(filename):gsub("^file://", "")
	if encoded ~= filename then
		-- yamlls can match either URI paths or decoded paths, depending on the request and version.
		paths[2] = encoded:gsub("[\\*?%[%]{}()!+@|]", "\\%0")
	end
	return paths
end

local function drop_file(schemas, url, patterns, filename)
	local files = schemas[url]
	if type(files) == "table" then
		files = vim.tbl_filter(function(file)
			return file ~= filename and not vim.tbl_contains(patterns, file)
		end, files)
		schemas[url] = #files > 0 and files or nil
	elseif files and (files == filename or vim.tbl_contains(patterns, files)) then
		schemas[url] = nil
	end
end

local function remove_association(attachment, notify)
	local client = vim.lsp.get_client_by_id(attachment.client_id)
	local yaml = client and client.config.settings and client.config.settings.yaml
	if yaml and yaml.schemas then
		drop_file(yaml.schemas, attachment.url, attachment.patterns)
		if notify then
			client:notify("workspace/didChangeConfiguration", { settings = client.config.settings })
		end
	end
	if attachment.generated_path then
		vim.uv.fs_unlink(attachment.generated_path)
	end
end

local function clear_attachment(bufnr)
	local attachment = vim.b[bufnr].k8s_schemas_attachment
	if attachment then
		remove_association(attachment, true)
	end
	vim.b[bufnr].k8s_schemas_attachment = nil
	vim.b[bufnr].schema_attached = nil
	vim.b[bufnr].k8s_schemas_per_document = nil
	vim.b[bufnr].yaml_schema = nil
end

function M.attach_schema(schema_url, description, bufnr, opts)
	bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
	local client = vim.lsp.get_clients({ name = "yamlls", bufnr = bufnr })[1]
	local filename = vim.api.nvim_buf_get_name(bufnr)
	if not client or filename == "" then
		M.log("A named YAML buffer with an active yaml-language-server is required to attach a schema.", "warn")
		return
	end

	opts = opts or {}
	local previous = vim.b[bufnr].k8s_schemas_attachment
	if previous then
		remove_association(previous, previous.client_id ~= client.id)
	end
	local settings = client.settings or client.config.settings or {}
	client.settings = settings
	client.config.settings = settings
	settings.yaml = settings.yaml or {}
	settings.yaml.schemas = settings.yaml.schemas or {}
	local schemas = settings.yaml.schemas
	local patterns = file_patterns(filename)
	for url in pairs(schemas) do
		drop_file(schemas, url, patterns, filename)
	end
	local files = schemas[schema_url]
	if type(files) ~= "table" then
		files = files and { files } or {}
	end
	vim.list_extend(files, patterns)
	schemas[schema_url] = files
	vim.b[bufnr].k8s_schemas_attachment = {
		client_id = client.id,
		url = schema_url,
		patterns = patterns,
		filename = filename,
		automatic = opts.automatic,
		sequence = opts.sequence,
		generated_path = opts.generated_path,
	}
	vim.b[bufnr].k8s_schemas_per_document = opts.sequence and "local"
		or (schema_url == "kubernetes" and "remote" or nil)
	vim.b[bufnr].schema_attached = true
	if schema_url == "kubernetes" and M.config.schema_mode == "remote" and M.config.crd_store_source then
		local base, reason = source_config.crd_store_url(M.sources(), M.config.crd_store_source)
		if base then
			settings.yaml.kubernetesCRDStore = { enable = true, url = base }
		else
			M.log(reason, "warn")
		end
	end
	client:notify("workspace/didChangeConfiguration", { settings = settings })
	reset_blink_completion(bufnr)
	M.log("Attached schema: " .. description, "info")
	vim.api.nvim_exec_autocmds("User", { pattern = "K8sSchemasAttached", data = { bufnr = bufnr } })
	return true
end

function M.reset_schema(bufnr)
	bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
	clear_attachment(bufnr)
	M.init(bufnr)
	if not vim.b[bufnr].schema_attached then
		vim.defer_fn(function()
			require("k8s-yaml-schemas.select").refresh(bufnr)
		end, 500)
	end
end

local function cached_schema(api_version, kind)
	local schemas = M.schemas_map
	return schemas[M.get_resource_key(api_version, kind)] or schemas[M.get_resource_key(api_version, kind, "k8s")]
end

local function apply_local_schema(bufnr, parsed, attachment)
	local automatic = { automatic = true }
	if #parsed > 1 then
		if not M.config.multi_document then
			if attachment then
				clear_attachment(bufnr)
			end
			return
		end
		local sequence = {}
		local matched = false
		for index, doc in ipairs(parsed) do
			local schema = not doc.sops and cached_schema(doc.apiVersion, doc.kind)
			sequence[index] = schema or false
			matched = matched or schema
		end
		if matched then
			if
				attachment
				and attachment.filename == vim.api.nvim_buf_get_name(bufnr)
				and vim.deep_equal(attachment.sequence, sequence)
			then
				return
			end
			local path, err = documents.write_schema(sequence)
			if not path then
				M.log("Could not write the local multi-document schema: " .. tostring(err), "error")
				return
			end
			automatic.sequence, automatic.generated_path = sequence, path
			local attached =
				M.attach_schema(vim.uri_from_fname(path), "local Kubernetes schemas (per document)", bufnr, automatic)
			if not attached then
				vim.uv.fs_unlink(path)
			end
			return
		end
	else
		local doc = parsed[1] or {}
		local schema = not doc.sops and cached_schema(doc.apiVersion, doc.kind)
		if schema then
			local unchanged = attachment
				and attachment.url == schema
				and attachment.filename == vim.api.nvim_buf_get_name(bufnr)
			if not unchanged then
				M.attach_schema(schema, "local schema for " .. doc.kind, bufnr, automatic)
			end
			return
		end
		local cache_ready = not indexing and not cache_updates[indexed_root]
		if doc.apiVersion and doc.kind and not doc.sops and not attachment and cache_ready then
			M.log("No local schema found for " .. doc.kind .. " (" .. doc.apiVersion .. ")", "warn")
		end
	end
	if attachment then
		clear_attachment(bufnr)
	end
end

function M.init(bufnr, refresh)
	bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
	local local_mode = M.config.schema_mode == "local"
	local attachment = vim.b[bufnr].k8s_schemas_attachment
	if vim.b[bufnr].schema_attached and not (refresh and local_mode and attachment and attachment.automatic) then
		return
	end
	local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	if local_mode then
		if not indexed_root then
			M.reload()
		end
		if M.schemas_map then
			apply_local_schema(bufnr, documents.parse(lines), attachment)
		end
		return
	end
	local content = "\n" .. table.concat(lines, "\n")
	if content:find("\nsops:", 1, true) then
		return
	end
	local _, objects = content:gsub("\napiVersion:", "")
	if objects > 1 and M.config.multi_document then
		M.attach_schema("kubernetes", "Kubernetes (one schema per document)", bufnr)
		return
	end
	local api_version, kind = M.extract_api_version_and_kind(content)
	if not api_version or not kind then
		M.log("No apiVersion/kind detected in buffer.", "debug")
		return
	end
	local url, source = source_config.resolve(M.sources(), api_version, kind, M.github_headers())
	if url then
		M.attach_schema(url, source .. " for " .. kind, bufnr)
	else
		M.log("No schema source yielded a match for " .. kind .. " (" .. api_version .. ")", "warn")
	end
end

local function cancel_edit_timer(bufnr)
	local timer = edit_timers[bufnr]
	if timer then
		edit_timers[bufnr] = nil
		if not timer:is_closing() then
			timer:close()
		end
	end
end

function M.setup_autocmd()
	local group = vim.api.nvim_create_augroup("k8s_yaml_schemas", { clear = true })
	vim.api.nvim_create_autocmd("FileType", {
		group = group,
		pattern = "yaml",
		callback = function(args)
			if #vim.lsp.get_clients({ name = "yamlls", bufnr = args.buf }) > 0 then
				M.init(args.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd("LspAttach", {
		group = group,
		callback = function(args)
			local client = vim.lsp.get_client_by_id(args.data.client_id)
			if client and client.name == "yamlls" and vim.bo[args.buf].filetype == "yaml" then
				M.init(args.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "BufUnload", "LspDetach" }, {
		group = group,
		callback = function(args)
			local attachment = vim.b[args.buf].k8s_schemas_attachment
			local unloaded = args.event == "BufUnload"
			local detached = attachment and not unloaded and args.data.client_id == attachment.client_id
			if unloaded or detached then
				cancel_edit_timer(args.buf)
			end
			if attachment and (unloaded or detached) then
				clear_attachment(args.buf)
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "TextChangedP", "BufWritePost", "BufFilePost" }, {
		group = group,
		callback = function(args)
			local bufnr = args.buf
			if M.config.schema_mode ~= "local" or not M.config.multi_document or vim.bo[bufnr].filetype ~= "yaml" then
				return
			end
			local attachment = vim.b[bufnr].k8s_schemas_attachment
			if attachment and not attachment.automatic then
				return
			end
			cancel_edit_timer(bufnr)
			local timer
			timer = vim.defer_fn(function()
				if edit_timers[bufnr] ~= timer then
					return
				end
				edit_timers[bufnr] = nil
				if
					M.config.schema_mode == "local"
					and vim.api.nvim_buf_is_loaded(bufnr)
					and #vim.lsp.get_clients({ name = "yamlls", bufnr = bufnr }) > 0
				then
					M.init(bufnr, true)
				end
			end, 200)
			edit_timers[bufnr] = timer
		end,
	})
	vim.api.nvim_create_user_command("K8sSchemasReload", function()
		M.reload()
		M.log("k8s-yaml-schemas: configuration reloaded", "info")
	end, { desc = "Reload Kubernetes schema sources and the local index" })
	local picker = require("k8s-yaml-schemas.select")
	picker.setup_status()
	vim.api.nvim_create_user_command("YamlSchema", picker.pick, { desc = "Pick a YAML schema for this buffer" })
end

return M
