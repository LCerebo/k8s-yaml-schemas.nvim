.PHONY: test test-watch install-deps clean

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
