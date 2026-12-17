-- Test helpers and mocks
local helpers = {}

function helpers.mock_vim()
	_G.vim = {
		notify = function() end,
		log = { levels = { DEBUG = 1, INFO = 2, WARN = 3, ERROR = 4 } },
		fn = {
			-- expand = function(path)
			-- 	return path
			-- end,
			-- has = function(feature)
			-- 	-- Mock common feature checks
			-- 	if feature == "nvim-0.5" then
			-- 		return 1
			-- 	end
			-- 	if feature == "nvim-0.7" then
			-- 		return 1
			-- 	end
			-- 	return 0
			-- end,
			-- executable = function()
			-- 	return 1
			-- end,
			system = function()
				return ""
			end,
			-- shellescape = function(str)
			-- 	return "'" .. str .. "'"
			-- end,
		},
		-- tbl_deep_extend = function(mode, t1, t2)
		-- 	local result = {}
		-- 	for k, v in pairs(t1) do
		-- 		result[k] = v
		-- 	end
		-- 	for k, v in pairs(t2) do
		-- 		result[k] = v
		-- 	end
		-- 	return result
		-- end,
		-- tbl_count = function(t)
		-- 	local count = 0
		-- 	for _ in pairs(t) do
		-- 		count = count + 1
		-- 	end
		-- 	return count
		-- end,
		-- tbl_isempty = function(t)
		-- 	return next(t) == nil
		-- end,
		-- tbl_contains = function(t, value)
		-- 	for _, v in pairs(t) do
		-- 		if v == value then
		-- 			return true
		-- 		end
		-- 	end
		-- 	return false
		-- end,
		-- loop = {
		-- 	os_uname = function()
		-- 		return { sysname = "Linux", machine = "x86_64" }
		-- 	end,
		-- },
		-- api = {
		-- 	nvim_get_var = function()
		-- 		return {}
		-- 	end,
		-- 	nvim_set_var = function() end,
		-- },
	}
end

function helpers.mock_plenary()
	-- Mock plenary modules completely
	package.loaded["plenary.curl"] = {}
	-- package.loaded["plenary.path"] = {}
	-- package.loaded["plenary.job"] = {}
	-- package.loaded["plenary.compat"] = {}
end

return helpers
