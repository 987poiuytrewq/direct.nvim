#!/usr/bin/env bash
# Shared by demo.sh and social-preview.sh: the demo's pinned plugins and its
# fixture project. Callers set PLUGIN_DIR before calling install_plugins.

# The plugins most Neovim setups have, so the demo looks familiar. They are
# downloaded once, at pinned versions, into PLUGIN_DIR (ignored by Git).
PLUGINS=(
  "tokyonight.nvim https://github.com/folke/tokyonight.nvim v4.14.1"
  "nvim-web-devicons https://github.com/nvim-tree/nvim-web-devicons v0.100"
  "lualine.nvim https://github.com/nvim-lualine/lualine.nvim 221ce6b2d999187044529f49da6554a92f740a96"
  "bufferline.nvim https://github.com/akinsho/bufferline.nvim v4.9.1"
)

install_plugins() {
  local entry name url ref
  mkdir -p "$PLUGIN_DIR"
  for entry in "${PLUGINS[@]}"; do
    read -r name url ref <<<"$entry"
    [[ -d "$PLUGIN_DIR/$name" ]] && continue
    echo "Downloading $name"
    if ! git clone --quiet --filter=blob:none "$url" "$PLUGIN_DIR/$name" \
      || ! git -C "$PLUGIN_DIR/$name" checkout --quiet "$ref"; then
      rm -rf -- "${PLUGIN_DIR:?}/$name"
      echo "could not download $name; the demo will use a plainer look" >&2
    fi
  done
}

# A small Neovim plugin project: committed to Git, then changed a little, so
# the very first frame shows icons, Git status and hidden ignored files.
create_fixture() {
  local root=$1
  mkdir -p "$root"/{.github/workflows,build,doc,examples/minimal,lua/my-plugin,plugin,tests}

  printf 'name: CI\non: [push]\n' > "$root/.github/workflows/ci.yml"
  printf 'build/\n*.log\n' > "$root/.gitignore"
  printf 'MIT License\n' > "$root/LICENSE"
  printf '# my-plugin\n\nA small Neovim plugin.\n' > "$root/README.md"
  printf '*my-plugin.txt*\n' > "$root/doc/my-plugin.txt"
  printf "require('my-plugin').setup()\n" > "$root/examples/minimal/init.lua"
  # A second entry keeps examples/ from collapsing into examples/minimal/, so
  # the copy scene can paste minimal/ next to itself.
  printf '# Examples\n' > "$root/examples/README.md"
  printf 'return {}\n' > "$root/lua/my-plugin/init.lua"
  printf 'return { enabled = true }\n' > "$root/lua/my-plugin/config.lua"
  printf 'return {}\n' > "$root/lua/my-plugin/utils.lua"
  printf "require('my-plugin')\n" > "$root/plugin/my-plugin.lua"
  local name
  for name in config init utils; do
    printf "describe('%s', function() end)\n" "$name" > "$root/tests/${name}_test.lua"
  done

  git -C "$root" init -q -b main
  git -C "$root" config user.name 'Demo'
  git -C "$root" config user.email 'demo@example.invalid'
  git -C "$root" add -A
  git -C "$root" commit -qm 'Initial commit'

  # Work on a feature branch, already committed, for gd to compare with main.
  git -C "$root" switch -qc add-commands
  printf "return { register = function() end }\n" > "$root/lua/my-plugin/commands.lua"
  printf "require('my-plugin')\nrequire('my-plugin.commands').register()\n" > "$root/plugin/my-plugin.lua"
  printf '*my-plugin.txt*\n\nCOMMANDS\n' > "$root/doc/my-plugin.txt"
  git -C "$root" add -A
  git -C "$root" commit -qm 'Add commands'

  # Ignored by .gitignore, so hidden from the listing.
  printf 'binary\n' > "$root/build/my-plugin.so"
  printf 'log\n' > "$root/debug.log"
  # Changes for the Git status column to show.
  printf '# my-plugin\n\nA small, fast Neovim plugin.\n' > "$root/README.md"
  printf 'return { enabled = true, verbose = false }\n' > "$root/lua/my-plugin/config.lua"
  printf 'Ideas:\n' > "$root/scratch.txt"
}

