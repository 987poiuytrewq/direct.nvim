std = "luajit"
globals = { "vim" }
max_line_length = 120

files["tests/**"] = {
  globals = { "vim" },
  max_line_length = false,
  ignore = { "212", "211", "431", "311", "314", "411", "2121" },
}
