local M = {}

local function marker(line, prefix)
	return line == prefix or (line:sub(1, 3) == prefix and line:sub(4, 4):match("[ \t]"))
end

-- Read the root fields of block-style manifests. Keep empty, unknown and
-- non-Kubernetes documents in the list so indices agree with yamlls.
function M.parse(lines)
	local documents = {}
	local current, root_indent
	local function start_document()
		current, root_indent = {}, nil
		documents[#documents + 1] = current
	end
	for row, line in ipairs(lines) do
		if row == 1 then
			line = line:gsub("^\239\187\191", "")
		end
		if marker(line, "...") then
			if not current then
				start_document()
			end
			current = nil
		else
			if marker(line, "---") then
				start_document()
				line = line:sub(4):gsub("^[ \t]+", "")
			end
			local indent, content = line:match("^( *)(.*)$")
			if not content:match("^[ \t]*$") and not content:match("^#") and not line:match("^%%") then
				if not current then
					start_document()
				end
				root_indent = root_indent or #indent
				if #indent == root_indent then
					local key, value = content:match("^([^:]+):[ \t]*(.*)$")
					key = key and key:gsub("[ \t]+$", ""):gsub("^(['\"])(.-)%1$", "%2")
					if key == "sops" then
						current.sops = true
					elseif key == "apiVersion" or key == "kind" then
						local _, quoted = value:match("^(['\"])([%w./%-]+)%1")
						current[key] = quoted or value:match("^([%w./%-]+)")
					end
				end
			end
		end
	end
	return documents
end

function M.write_schema(schemas)
	local sequence = {}
	for index, url in ipairs(schemas) do
		sequence[index] = url and { ["$ref"] = url } or vim.empty_dict()
	end
	-- Use a new URI so yamlls doesn't reuse a cached version of the sequence.
	local path = vim.fn.tempname() .. ".json"
	local ok, result = pcall(vim.fn.writefile, { vim.json.encode({ schemaSequence = sequence }) }, path)
	if not ok or result ~= 0 then
		vim.uv.fs_unlink(path)
		return nil, ok and ("could not write " .. path) or result
	end
	return path
end

return M
