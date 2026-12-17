.PHONY: test test-integration test-watch install-deps clean

# Install test dependencies
install-deps:
	luarocks install --local busted
	luarocks install --local luassert
	git clone --depth 1 https://github.com/nvim-lua/plenary.nvim.git /tmp/plenary || true
	mkdir -p lua/plenary
	cp -r /tmp/plenary/lua/plenary/* lua/plenary/ || true

# Run tests once
test:
	eval $$(luarocks path --bin) && busted

# Run the integration checks against a real yaml-language-server.
test-integration:
	nvim --headless -u NONE -i NONE -l spec/integration/local_multi_document.lua
	nvim --headless -u NONE -i NONE -l spec/integration/local_cache_completion.lua updated
	nvim --headless -u NONE -i NONE -l spec/integration/local_cache_completion.lua new
	nvim --headless -u NONE -i NONE -l spec/integration/local_cache_completion.lua cold

# Run tests in watch mode (reruns on file changes)
test-watch:
	eval $$(luarocks path --bin) && busted --watch

# Clean test artifacts
clean:
	rm -rf luacov.*
	rm -rf lua/plenary

# Run specific test file
test-file:
	eval $$(luarocks path --bin) && busted spec/split_api_version_spec.lua

# Show luarocks path (for debugging)
show-path:
	luarocks path --bin
	luarocks path --bin
