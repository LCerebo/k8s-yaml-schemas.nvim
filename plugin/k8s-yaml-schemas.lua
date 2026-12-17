if vim.g.loaded_k8s_yaml_schemas then
	return
end
vim.g.loaded_k8s_yaml_schemas = true

require("k8s-yaml-schemas").setup_autocmd()
