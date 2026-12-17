local documents = require("k8s-yaml-schemas.documents")

describe("multi-document manifests", function()
	it("preserves empty, unrelated, and encrypted documents in the sequence", function()
		local parsed = documents.parse({
			"%YAML 1.2",
			"--- # initial marker does not create an empty document",
			"apiVersion: v1",
			"kind: 'Pod'",
			"---",
			"---",
			"data: |",
			"  ---",
			"  apiVersion: v1",
			"  kind: Pod",
			"...",
			"# comment between documents",
			"---",
			"apiVersion: example.org/v1",
			"kind: Secret",
			"sops: {}",
			"---",
			'"apiVersion": "example.org/v1" # quoted values',
			"kind: Widget",
		})
		assert.same({
			{ apiVersion = "v1", kind = "Pod" },
			{},
			{},
			{ apiVersion = "example.org/v1", kind = "Secret", sops = true },
			{ apiVersion = "example.org/v1", kind = "Widget" },
		}, parsed)
	end)

	it("recognizes document endings and leaves comments outside the stream", function()
		local parsed = documents.parse({
			"# preamble",
			"apiVersion: v1",
			"kind: Pod",
			"...",
			"# comment",
			"apiVersion: v1",
			"kind: Service",
			"...",
			"# trailing comment",
		})
		assert.same({
			{ apiVersion = "v1", kind = "Pod" },
			{ apiVersion = "v1", kind = "Service" },
		}, parsed)
	end)
end)
