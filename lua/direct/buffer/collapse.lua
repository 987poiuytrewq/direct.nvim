-- Project filtered directory chains as a single editable path row.

local M = {}

local fs = require('direct.fs')
local listing = require('direct.buffer.listing')
local paths = require('direct.paths')
local rows = require('direct.buffer.rows')
local buffer_state = require('direct.buffer.state')

local is_dir_line = rows.is_dir_line

local function buffer_module()
  local module = buffer_state.list_parent
  assert(type(module) == 'table', 'buffer.collapse parent is not attached')
  return module
end

local function entry_path(root, line) return buffer_module().entry_path(root, line) end

local function path_identity(path) return fs.path_identity(path, fs.stat(path)) end

local function get_directory_snapshot(state, directory) return listing.get_directory_snapshot(state, directory) end

function M.collapse_single_entry_paths(root, lines, options)
  local rendered, components_by_line, snapshots = {}, {}, {}

  local function probe_single_child(directory)
    if options.capture then
      local collapsible, child, snapshot, err = listing.single_visible_child_with_snapshot(
        directory,
        options.show_hidden,
        options.respect_gitignore,
        options.sort_options and options.sort_options.context
      )
      return collapsible, child, snapshot, err
    end
    local snapshot = get_directory_snapshot(options.state, directory)
    if snapshot then
      return listing.single_visible_child_from_snapshot(
        directory,
        snapshot,
        options.status_only and options.git_status or nil,
        options.git_diff_only and options.git_diff or nil
      )
    end
    -- A new directory has no captured context. Capture its filters once, then
    -- use the bounded probe rather than constructing a complete sorted listing.
    return listing.single_visible_child_with_snapshot(
      directory,
      options.show_hidden,
      options.respect_gitignore,
      options.sort_options and options.sort_options.context
    )
  end

  local function render_chain(path, entry_name, components, deleted, seen_directories)
    local name = paths.strip_directory_marker(entry_name)
    local is_directory = is_dir_line(entry_name)
    local next_components = vim.deepcopy(components)
    next_components[#next_components + 1] = {
      name = name,
      directory = is_directory,
    }
    local function append_current()
      local line =
        table.concat(vim.tbl_map(function(item) return item.name end, next_components), paths.directory_separator())
      if is_directory then line = paths.mark_directory(line) end
      rendered[#rendered + 1] = line
      components_by_line[line] = next_components
      return true
    end
    if not is_directory or deleted then return append_current() end

    local identity = path_identity(path)
    local identity_key = identity and (identity.inode or identity.path)
    if identity_key and seen_directories[identity_key] then return append_current() end
    if identity_key then seen_directories[identity_key] = true end

    local directory = paths.strip_trailing_separator(path)
    local has_one_child, child, snapshot, err = probe_single_child(directory)
    if has_one_child == nil then
      if options.capture then return append_current() end
      return nil, err
    end
    if options.capture and snapshot then snapshots[#snapshots + 1] = snapshot end
    if has_one_child and is_dir_line(child) then
      return render_chain(entry_path(directory, child), child, next_components, false, seen_directories)
    end
    return append_current()
  end

  for _, line in ipairs(lines or {}) do
    local path = entry_path(root, line)
    local deleted = options.deleted_paths and options.deleted_paths[vim.fs.normalize(path)] ~= nil
    local ok, err = render_chain(path, line, {}, deleted, {})
    if not ok then return nil, nil, nil, err end
  end

  local ordered = rows.sort_lines(rendered, options.sort_options)
  local components = {}
  for index, line in ipairs(ordered) do
    components[index] = components_by_line[line]
  end
  return ordered, components, snapshots
end

return M
