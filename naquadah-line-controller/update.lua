-- 一键更新硅岩三合一中控程序（默认只更新 naq_ctrl.lua，保留你的 naq_config.lua 配置）
-- 如需同时覆盖重置配置，请运行: update.lua --all
local args = { ... }
local all = (args[1] == "--all")
local base = "https://raw.githubusercontent.com/shimotsuki113/GTNH-OC-Programs/main/naquadah-line-controller/"

local files = { "naq_ctrl.lua" }
if all then
    table.insert(files, "naq_config.lua")
end

for _, f in ipairs(files) do
    print("Updating " .. f .. " ...")
    os.execute("wget -f " .. base .. f .. " /home/" .. f)
end
print("Done! Run naq_ctrl.lua to start.")
