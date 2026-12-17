local helpers = require("spec.helpers")

describe("M.split_api_version", function()
	local M

	before_each(function()
		-- Set up all mocks
		helpers.mock_vim()
		helpers.mock_plenary()

		-- Load the module after mocking dependencies
		M = require("k8s-yaml-schemas.init")
	end)

	after_each(function()
		-- Clean up loaded modules to ensure fresh state
		package.loaded["k8s-yaml-schemas.init"] = nil
		package.loaded["plenary.curl"] = nil
		package.loaded["plenary.path"] = nil
		package.loaded["plenary.job"] = nil
		package.loaded["plenary.compat"] = nil
	end)

	it("should split core API versions correctly", function()
		local group, version = M.split_api_version("v1")
		assert.are.equal("", group)
		assert.are.equal("v1", version)
	end)

	it("should split versioned APIs correctly", function()
		local group, version = M.split_api_version("apps/v1")
		assert.are.equal("apps", group)
		assert.are.equal("v1", version)
	end)

	it("should split complex API groups correctly", function()
		local group, version = M.split_api_version("networking.k8s.io/v1")
		assert.are.equal("networking.k8s.io", group)
		assert.are.equal("v1", version)
	end)

	it("should handle beta versions", function()
		local group, version = M.split_api_version("extensions/v1beta1")
		assert.are.equal("extensions", group)
		assert.are.equal("v1beta1", version)
	end)

	it("should return nil for invalid input", function()
		local group, version = M.split_api_version(nil)
		assert.is_nil(group)
		assert.is_nil(version)
	end)

	it("should return nil for empty string", function()
		local group, version = M.split_api_version("")
		assert.is_nil(group)
		assert.is_nil(version)
	end)
end)
