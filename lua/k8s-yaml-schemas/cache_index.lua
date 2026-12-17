local M = {}

-- The worker runs in a separate Lua state. Only pass paths and serialized data,
-- and leave all buffer and LSP operations to the main thread.
local function scan(root, encoded_sources)
	return pcall(function()
		local index = { schemas = {}, files = {} }
		for _, source in ipairs(vim.mpack.decode(encoded_sources)) do
			local repo = source.local_repo
			local directory = vim.fs.joinpath(root, repo.repo, repo.subfolder or "")
			local paths = {}
			if repo.file then
				local path = vim.fs.joinpath(directory, repo.file)
				local stat = vim.uv.fs_stat(path)
				if stat and stat.type == "file" then
					paths[1] = repo.file
				end
			else
				local entries = vim.fs.dir(directory, {
					depth = math.huge,
					skip = function(dir)
						return dir ~= ".git"
					end,
				})
				for path, kind in entries do
					if (kind == "file" or kind == "link") and path:match("%.json$") then
						paths[#paths + 1] = path
					end
				end
				table.sort(paths)
			end
			local files = {}
			index.files[source.name] = files
			for _, path in ipairs(paths) do
				local url = vim.uri_from_fname(vim.fs.joinpath(directory, path))
				files[#files + 1] = { path = path, url = url }
				local key = path:gsub("%.json$", ""):gsub("_", "-")
				if source.name == "kustomize" or repo.repo == "/schemastore/schemastore" then
					key = "kustomize.config.k8s.io/" .. key .. "-v1beta1"
				end
				index.schemas[key] = index.schemas[key] or url
			end
		end
		return vim.mpack.encode(index)
	end)
end

function M.scan(root, sources, on_done)
	local after_scan = vim.schedule_wrap(function(ok, result)
		if not ok then
			on_done(nil, result)
			return
		end
		on_done(vim.mpack.decode(result))
	end)
	local work = vim.uv.new_work(scan, after_scan)
	local queued, err = work:queue(root, vim.mpack.encode(sources))
	if not queued then
		on_done(nil, err)
	end
end

return M
