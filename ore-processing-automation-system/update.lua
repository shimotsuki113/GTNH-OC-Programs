-- GTNH OC 矿处自动化系统 - 互联网卡一键安装 / 无损升级脚本
-- 用法:
--   update.lua                   (直连 GitHub raw)
--   update.lua https://ghfast.top/ (使用加速代理前缀)
-- 说明: 不会覆盖已存在的 /home/ore.config 和 /home/config.lua

local fs = require("filesystem")
local args = { ... }
local prefix = args[1] or ""
local base = prefix .. "https://raw.githubusercontent.com/shimotsuki113/GTNH-OC-Programs/main/ore-processing-automation-system/"

for _, d in ipairs({"server", "client", "common"}) do
    fs.makeDirectory("/home/" .. d)
end

-- 程序文件（每次更新覆盖）
local programFiles = {
    "gui.lua",
    "ore_zh.lua",
    "update.lua",
    "cpy.lua",
    "run-client.lua",
    "run-server.lua",
    "client/client.lua",
    "client/worker.lua",
    "server/configurate.lua",
    "server/interface_type.lua",
    "server/interface_type_zh.lua",
    "server/role_chooser.lua",
    "server/rule_spawner.lua",
    "server/server.lua",
    "server/setting.lua",
    "common/debug.lua",
    "common/item_util.lua",
    "common/list_reader.lua",
    "common/logical_exectors.lua",
    "common/logical_rule.lua",
    "common/rule_define.lua",
}

-- 配置文件（仅首次安装时下载，已有配置绝不覆盖）
local configFiles = {
    "config.lua",
    "ore.config",
}

print("=== 开始从 GitHub 同步程序文件 ===")
for _, p in ipairs(programFiles) do
    print("GET " .. p)
    os.execute("wget -f " .. base .. p .. " /home/" .. p)
end

for _, p in ipairs(configFiles) do
    if not fs.exists("/home/" .. p) then
        print("INIT " .. p)
        os.execute("wget -f " .. base .. p .. " /home/" .. p)
    else
        print("KEEP /home/" .. p .. " (保留现有配置)")
    end
end

print("")
print("全部更新完成！")
print("1. 输入 reboot 重启主控以加载新代码")
print("2. 启动 gui.lua -> [远程更新] -> [一键推送高性能版] 同步所有终端")
