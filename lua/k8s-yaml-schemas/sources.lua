local M = {}

local function render_template(template, vars)
	return (template:gsub("{{%s*%.([%w_]+)%s*}}", function(key)
		return vars[key] or ""
	end))
end

function M.split_api_version(api_version)
	if not api_version or api_version == "" then
		return nil, nil
	end
	local group, version = api_version:match("^([^/]+)/([^/]+)$")
	if group then
		return group, version
	end
	if api_version:match("^v%d[^/]*$") then
		return "", api_version
	end
	return nil, nil
end

function M.first_group_segment(group)
	return group:match("^[^.]+") or ""
end

local function kind_suffix(source, vars)
	local style = source.kind_suffix_style
	local version = "-" .. vars.ResourceAPIVersion
	if style == "none" then
		return ""
	elseif style == "flux" then
		local segment = vars.GroupSegment
		return segment == "" and version or "-" .. segment .. version
	elseif style == "k8s" then
		return version
	elseif style and style ~= "" then
		return render_template(style, vars)
	elseif source.kind_suffix_template then
		return render_template(source.kind_suffix_template, vars)
	end
	return version
end

function M.github_raw(repo)
	return "https://raw.githubusercontent.com/"
		.. repo.repo:gsub("^/", "")
		.. "/"
		.. repo.branch
		.. (repo.subfolder and "/" .. repo.subfolder or "")
end

local function default_sources(repos)
	return {
		{
			name = "Flux",
			url_template = "https://raw.githubusercontent.com/fluxcd-community/flux2-schemas/refs/heads/main/{{.ResourceKind}}{{.KindSuffix}}.json",
			kind_suffix_style = "flux",
			when = { group_regex = "(toolkit\\.fluxcd\\.io|fluxcd\\.io)" },
		},
		{
			name = "Datree CRDs",
			url_template = M.github_raw(repos.crds) .. "/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json",
			when = { group_regex = ".+" },
		},
		{
			name = "OpenShift (melmorabity)",
			url_template = "https://raw.githubusercontent.com/melmorabity/openshift-json-schemas/refs/heads/main/v4.17-standalone-strict/{{.ResourceKind}}.json",
			kind_suffix_style = "none",
			when = { group_regex = "(^|\\.)openshift(\\.|$)" },
		},
		{
			name = "Kubernetes (yannh)",
			url_template = M.github_raw(repos.k8s_core) .. "/{{.ResourceKind}}{{.KindSuffix}}.json",
			kind_suffix_style = "flux",
		},
	}
end

local function load_config_file(path)
	if vim.fn.filereadable(path) == 0 then
		return nil
	end
	local ok, lines = pcall(vim.fn.readfile, path)
	local content = ok and table.concat(lines, "\n") or ""
	if path:match("%.ya?ml$") and vim.fn.executable("yq") == 1 then
		local converted = vim.fn.system({ "yq", "-o=json", ".", "-" }, content)
		if vim.v.shell_error == 0 then
			content = converted
		end
	end
	local decoded_ok, decoded = pcall(vim.json.decode, content)
	if decoded_ok and type(decoded) == "table" and type(decoded.sources) == "table" and vim.islist(decoded.sources) then
		return decoded.sources
	end
	vim.notify(
		"k8s-yaml-schemas: could not read sources from " .. path .. " (YAML config requires yq)",
		vim.log.levels.WARN
	)
end

function M.load(config)
	local path = config.config_file
		or vim.env.K8S_YAML_SCHEMAS_CONFIG
		or (vim.fn.stdpath("config") .. "/k8s-yaml-schemas.json")
	local sources = config.sources or load_config_file(vim.fn.expand(path)) or default_sources(config.schemas_table)
	sources = vim.deepcopy(sources)
	for _, source in ipairs(sources) do
		source.name = source.name or "unnamed"
		assert(
			type(source.url_template) == "string" and source.url_template ~= "",
			("source '%s' missing url_template"):format(source.name)
		)
	end
	return sources
end

local function source_matches(source, group, kind)
	local when = source.when
	if not when then
		return true
	end
	if when.group_regex and when.group_regex ~= "" then
		local ok, matched = pcall(function()
			return vim.regex("\\v" .. when.group_regex):match_str(group) ~= nil
		end)
		if not ok or not matched then
			return false
		end
	end
	if when.kind_in then
		return vim.iter(when.kind_in):any(function(candidate)
			return candidate:lower() == kind:lower()
		end)
	end
	return true
end

-- The picker can try a specific source regardless of its automatic matching filters.
function M.source_url(source, api_version, kind, headers)
	local group, version = M.split_api_version(api_version)
	if not version or not kind then
		return nil
	end
	local vars = {
		Group = group,
		GroupSegment = M.first_group_segment(group),
		ResourceKind = kind:lower(),
		ResourceAPIVersion = version,
	}
	vars.KindSuffix = kind_suffix(source, vars)
	local url = render_template(source.url_template, vars)
	local curl = require("plenary.curl")
	local ok, response = pcall(curl.get, url, { headers = headers, timeout = 8000, on_error = function() end })
	if ok and response and response.status == 200 then
		return url
	end
end

function M.resolve(sources, api_version, kind, headers)
	local group = M.split_api_version(api_version)
	if not group then
		return nil
	end
	for _, source in ipairs(sources) do
		if source_matches(source, group, kind) then
			local url = M.source_url(source, api_version, kind, headers)
			if url then
				return url, source.name
			end
		end
	end
end

function M.crd_store_url(sources, name)
	for _, source in ipairs(sources) do
		if source.name == name then
			local base = source.url_template:match(
				"^(.-)/{{%s*%.Group%s*}}/{{%s*%.ResourceKind%s*}}_{{%s*%.ResourceAPIVersion%s*}}%.json$"
			)
			return base,
				"source '" .. name .. "' must use the /{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json layout"
		end
	end
	return nil, "source '" .. name .. "' is not configured"
end

return M
