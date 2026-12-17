# k8s-yaml-schemas.nvim

Automatically attach Kubernetes and custom resource schemas to `yaml-language-server` in Neovim using the YAML buffer’s `apiVersion` and `kind`.

## Installation

Requires Neovim 0.11 or newer and a configured `yamlls` LSP client. With [Lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "LCerebo/k8s-yaml-schemas.nvim",
  opts = {},
}
```

The default local mode requires `git` and `curl` only to populate and refresh the cache. You can also manage the cache yourself. Remote mode requires [`plenary.nvim`](https://github.com/nvim-lua/plenary.nvim) and `curl`. YAML source configuration in remote mode also requires [Mike Farah's `yq`](https://github.com/mikefarah/yq).

## Local mode (default)

Cache downloads and indexing run in the background. The previous index remains available during a refresh, and open YAML buffers are checked again when the new index is ready. Local mode uses [Datree's CRD catalog](https://github.com/datreeio/CRDs-catalog), [Yannh's strict Kubernetes schemas](https://github.com/yannh/kubernetes-json-schema), and [SchemaStore's Kustomize schema](https://github.com/SchemaStore/schemastore). Once cached, the schemas work without a network connection. Set `disable_update = true` to prevent automatic downloads entirely.

At the default `log_level = "info"`, Neovim notifies you when a cache refresh starts and when all sources finish checking for and downloading updates. No download notifications are shown when the cache is still fresh or automatic updates are disabled.

```lua
require("k8s-yaml-schemas").setup({
  schema_mode = "local",
  local_schema_cache_path = "~/.local/share/k8s-yaml-schemas",
  cache_ttl_hours = 12,
  disable_update = false,
  log_level = "info", -- trace, debug, info, warn, or error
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
})
```

Each cache entry is stored under `<cache>/<owner>/<repo>/`. The optional `subfolder` limits the checkout and index; `file` downloads and indexes just one schema. Use `:K8sSchemasReload` after changing files in a manually managed cache.

## Remote mode

```lua
{
  "LCerebo/k8s-yaml-schemas.nvim",
  dependencies = { "nvim-lua/plenary.nvim" },
  opts = { schema_mode = "remote" },
}
```

The plugin tries sources in order and attaches the first matching schema. The defaults are Flux, Datree CRDs, OpenShift, and Kubernetes. An inline `sources` list replaces the defaults. If omitted, the plugin looks for a file in this order: `config_file`, `$K8S_YAML_SCHEMAS_CONFIG`, then `stdpath("config") .. "/k8s-yaml-schemas.json"`. The file can be JSON or YAML, with a top-level `sources` list:

```yaml
sources:
  - name: Datree CRDs
    url_template: "https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"
  - name: Kubernetes
    url_template: "https://raw.githubusercontent.com/yannh/kubernetes-json-schema/master/master-standalone-strict/{{.ResourceKind}}{{.KindSuffix}}.json"
    kind_suffix_style: flux
```

Templates can use `{{.Group}}` (empty for core APIs), `{{.GroupSegment}}` (first segment before a dot), `{{.ResourceKind}}` (lowercase), `{{.ResourceAPIVersion}}` (the version without the group), and `{{.KindSuffix}}`.

| `kind_suffix_style` | Suffix |
| --- | --- |
| `flux` | `-<group segment>-<version>` or `-<version>` for core APIs |
| `k8s` (default) | `-<version>` |
| `none` | Empty |
| Custom template | For example, `-{{.GroupSegment}}-{{.ResourceAPIVersion}}` |

Add `when.group_regex` (a Vim regex in very-magic mode) or `when.kind_in` (a case-insensitive list of kinds) to restrict automatic matching for a source. Run `:K8sSchemasReload` after editing the sources file.

## Multi-document manifests

In remote mode, a file with multiple top-level `apiVersion:` keys maps to yamlls's `kubernetes` keyword. Yamlls picks a schema per document using its Kubernetes schema and CRD store, independently of the plugin's regular lookup. To change the CRD store, set `crd_store_source` to the name of a configured source whose template ends with `/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json`. Set `multi_document = false` to use the first object's schema for the whole file instead.

In local mode, the plugin generates a temporary yamlls `schemaSequence` with a reference to each document's cached schema. It reads `apiVersion` and `kind` from the root of block-style manifests. Uncached, non-Kubernetes, and SOPS-encrypted documents are skipped without affecting the other documents. This works offline and updates as you add, remove, reorder, or change resources. Set `multi_document = false` to skip automatic attachment for multi-document files in local mode. Remote mode skips files with a top-level `sops:` key.

## Picking a schema and showing it in a statusline

Run `:YamlSchema` to browse the local cache or configured remote sources, enter a custom URL or file path, or reset to automatic detection. If [`b0o/SchemaStore.nvim`](https://github.com/b0o/SchemaStore.nvim) is installed, its catalog is also offered. Remote sources on raw GitHub are browsed through the GitHub API (`GITHUB_TOKEN` is optional). Other web servers can provide a directory listing; without one, the picker asks for `apiVersion` and `kind` to fill in that source's template.

Your selection applies for the current buffer session. A `# yaml-language-server: $schema=…` modeline takes precedence. A `User K8sSchemasAttached` event with `data.bufnr` fires when the plugin hands a schema to yamlls. The active schema is available as `vim.b.yaml_schema`; for a statusline label that follows the document under the cursor, use:

```lua
require("k8s-yaml-schemas.select").status()
```

You can manually run automatic detection with `require("k8s-yaml-schemas").init(0)`. For troubleshooting, set `log_level = "debug"` or `"trace"` and check `:messages`.

## Credits

Forked from [kritag/k8s-yaml-schemas.nvim](https://github.com/kritag/k8s-yaml-schemas.nvim). The work started with [this Neovim discussion](https://www.reddit.com/r/neovim/comments/1iykmqc/improving_kubernetes_yaml_support_in_neovim_crds/).

Distributed under the [GNU General Public License v3.0](LICENSE).
