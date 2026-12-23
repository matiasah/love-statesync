std = "lua51"
max_line_length = 140
globals = { "love", "jit" }
files["spec/**/*.lua"] = {
    std = "lua51+busted",
    globals = { "love", "jit" },
}
files["spec/busted-love/main.lua"] = { globals = { "arg" } }
