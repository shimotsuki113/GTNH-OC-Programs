-- GTNH OC Ore Processing Automation System - Touch GUI v2 (T2/T3 Screen)
-- 放到 Server 硬盘的 /home/gui.lua，运行 gui.lua 启动触屏中控界面
-- 支持：鼠标点击 + 鼠标滚轮 + 全GUI工艺编排 + 自动读取AE已有矿物（本地ME接口或无线向Client获取）

local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local serialization = require("serialization")
local term = require("term")
local unicode = require("unicode")

local config = require("config")
local setting = require("server.setting")
local ruleSpawner = require("server.rule_spawner")
local machineTypes = require("server." .. config.server.interfaceType)
local okZh, oreZh = pcall(require, "ore_zh")
if not okZh or type(oreZh) ~= "table" then oreZh = {} end

local function displayOre(name, withEn)
    local s = tostring(name or "")
    local zh = oreZh[s]
    if zh then
        return withEn and (zh .. "(" .. s .. ")") or zh
    end
    return s
end

local gpu = component.gpu
local modem = component.modem
local WAIT_RESPONSE = 0.05

modem.open(config.network.port)
setting.init()

-- 保存原始屏幕分辨率，退出时恢复
local origW, origH = gpu.getResolution()
local maxW, maxH = gpu.maxResolution()
local W = math.min(maxW, 100)
local H = math.min(maxH, 30)
if W < 50 then W = maxW end
if H < 16 then H = maxH end

-- 配色方案
local C = {
    bg = 0x10141C,
    panel = 0x1A202C,
    header = 0x0B192C,
    border = 0x2D3748,
    text = 0xE2E8F0,
    muted = 0x94A3B8,
    dim = 0x475569,
    accent = 0x3B82F6,
    green = 0x16A34A,
    red = 0xDC2626,
    yellow = 0xD97706,
    purple = 0x7C3AED,
    cyan = 0x0891B2,
    btnBg = 0x252F3F,
    btnActive = 0x2563EB,
    btnDim = 0x1E2530,
    white = 0xFFFFFF,
}

-- 从 AE 物品标签提取矿名（与 client.lua 一致，用于 Server 本地直连 ME 接口时）
local ZH_PATTERNS = {
    "^粗(.+)矿石$",
    "^粉碎的(.+)矿石$",
    "^洗净的(.+)矿石$",
    "^离心(.+)矿石$",
    "^(.+)矿石$",
    "^粉碎的(.+)蕴魔石$",
    "^洗净的(.+)蕴魔石$",
    "^离心(.+)蕴魔石$",
    "^(.+)蕴魔石$",
    "^精研(.+)矿砂$",
    "^洗净的(.+)矿砂$",
    "^离心(.+)矿砂$",
    "^含杂(.+)矿砂$",
    "^洁净(.+)矿砂$",
    "^(.+)矿沙砾$",
    "^含杂(.+)魔晶粉$",
    "^洁净(.+)魔晶粉$",
    "^含杂(.+)粉$",
    "^洁净(.+)粉$",
}

local EN_PATTERNS = {
    "^Raw (.+) Sand Ore$",
    "^Raw (.+) Ore$",
    "^Purified Crushed (.+) Ore$",
    "^Centrifuged Crushed (.+) Ore$",
    "^Crushed (.+) Ore$",
    "^Ground (.+) Ore$",
    "^Purified (.+) Ore$",
    "^Centrifuged (.+) Ore$",
    "^(.+) Gravel Ore$",
    "^(.+) Infused Stone$",
    "^(.+) Ore$",
    "^Impure Pile of (.+) Dust$",
    "^Purified Pile of (.+) Dust$",
    "^Impure Pile of (.+)$",
    "^Purified Pile of (.+)$",
    "^Impure (.+) Dust$",
    "^Purified (.+) Dust$",
}

local function extractOreName(item)
    local label = item and item.label
    if type(label) ~= "string" then return nil end
    for _, pat in ipairs(ZH_PATTERNS) do
        local m = string.match(label, pat)
        if m and m ~= "" then return m end
    end
    for _, pat in ipairs(EN_PATTERNS) do
        local m = string.match(label, pat)
        if m and m ~= "" then return m end
    end
    local nm = tostring(item.name or "")
    local isDustMod = (nm == "gregtech:gt.metaitem.01" and (item.damage or 0) >= 2000 and (item.damage or 0) < 3000)
        or (string.find(nm, "bwMetaGenerateddust", 1, true) ~= nil)
        or (string.find(nm, "miscutils:itemDust", 1, true) ~= nil)
    if isDustMod then
        local m = string.match(label, "^(.+)粉$") or string.match(label, "^(.+) Dust$")
        if m and m ~= "" then return m end
    end
    return nil
end

local function formatCount(n)
    n = tonumber(n) or 0
    if n >= 1000000 then return string.format("%.1fM", n / 1000000) end
    if n >= 1000 then return string.format("%.1fK", n / 1000) end
    return tostring(math.floor(n))
end

-- 全局状态
local redraw
local state = {
    running = true,
    filtering = false,
    tab = "overview", -- overview | nodes | ores | ores_edit | disk | update
    interfaceHost = {},
    logs = {},
    buttons = {},
    -- 节点管理
    selectedInterface = nil,
    nodeScroll = 0,
    -- 矿处工艺列表
    oreScroll = 0,
    -- GUI 工艺编辑器
    editChain = {},        -- 当前正在编排的职责链 {"粉碎", "水洗", ...}
    aeOres = {},           -- { {n="铜", c=512}, ... }
    aeLoaded = false,
    aeError = nil,
    selectedOres = {},     -- { ["铜"] = true, ... }
    aeScroll = 0,
    onlyUnconfigured = false,
    -- 刷盘
    selectedDisk = nil,
    confirmDisk = false,
    -- 自定义物品白名单 (支持任意非矿石物品)
    wlRole = nil,
    wlMode = "list",      -- list | ae
    wlScroll = 0,
    wlAeItems = {},       -- { {id="...", label="...", c=123}, ... }
    wlAeLoaded = false,
    wlFilter = "",
}

local function addLog(msg)
    table.insert(state.logs, 1, tostring(msg))
    if #state.logs > 30 then
        table.remove(state.logs)
    end
end

local function fitText(str, maxCols)
    str = tostring(str or "")
    if maxCols <= 0 then return "" end
    if unicode.wlen(str) <= maxCols then return str end
    local out = ""
    local cols = 0
    for i = 1, unicode.len(str) do
        local ch = unicode.sub(str, i, i)
        local cw = unicode.charWidth(ch)
        if cols + cw > maxCols - 2 then break end
        out = out .. ch
        cols = cols + cw
    end
    return out .. ".."
end

local function fillRect(x, y, w, h, bg, fg, ch)
    if w <= 0 or h <= 0 then return end
    gpu.setBackground(bg)
    if fg then gpu.setForeground(fg) end
    gpu.fill(x, y, w, h, ch or " ")
end

local function drawText(x, y, text, fg, bg, maxCols)
    if bg then gpu.setBackground(bg) end
    if fg then gpu.setForeground(fg) end
    if maxCols then text = fitText(text, maxCols) end
    gpu.set(x, y, text)
end

local function addButton(x, y, w, h, label, bg, fg, onClick, alignLeft)
    fillRect(x, y, w, h, bg, fg, " ")
    local shown = fitText(label, math.max(1, w - 2))
    local tw = unicode.wlen(shown)
    local tx = alignLeft and (x + 1) or (x + math.floor((w - tw) / 2))
    local ty = y + math.floor((h - 1) / 2)
    drawText(tx, ty, shown, fg, bg)
    table.insert(state.buttons, {
        x1 = x, y1 = y, x2 = x + w - 1, y2 = y + h - 1,
        onClick = onClick
    })
end

-- =====================
-- 网络与 AE 扫描
-- =====================

local function getModemMessage(timeout)
    local t, _, from, port, _, message = computer.pullSignal(timeout)
    if t ~= "modem_message" or from == modem.address then return nil end
    return from, port, serialization.unserialize(message)
end

local function sendMessage(addr, tbl)
    modem.send(addr, config.network.port, serialization.serialize(tbl))
end

local seqCounter = 0
local function nextSeq()
    seqCounter = seqCounter + 1
    return seqCounter
end

local function waitResponse(expectedHost, expectedSeq, timeoutSec)
    local deadline = computer.uptime() + (timeoutSec or 3.5)
    while computer.uptime() < deadline do
        local rem = math.min(0.1, deadline - computer.uptime())
        if rem <= 0 then break end
        local from, _, message = getModemMessage(rem)
        if message ~= nil and message.name == "showMessage" then
            local hostOk = (not expectedHost) or (from == expectedHost)
            local seqOk = (not expectedSeq) or (message.seq == nil) or (message.seq == expectedSeq)
            if hostOk and seqOk then
                return from, message.data
            end
        end
    end
    return nil, nil
end

local function searchInterfaces()
    addLog("正在广播搜索全网 ME 接口...")
    if redraw then redraw() end
    local result = {}
    -- 连续广播两次，使用真实时钟等待，避免被其他事件提前打断
    for round = 1, 2 do
        modem.broadcast(config.network.port, serialization.serialize({name = "getInterfaces", seq = nextSeq()}))
        local deadline = computer.uptime() + 1.5
        while computer.uptime() < deadline do
            local rem = math.min(0.1, deadline - computer.uptime())
            if rem <= 0 then break end
            local from, _, message = getModemMessage(rem)
            if message ~= nil and message.name == "registerInterfaces" and type(message.data) == "table" then
                for _, address in pairs(message.data) do
                    result[address] = from
                end
            end
        end
    end
    state.interfaceHost = result
    local total, uncfg = 0, 0
    for addr, _ in pairs(result) do
        total = total + 1
        if not setting.isConfigurated(addr) then uncfg = uncfg + 1 end
    end
    addLog(string.format("搜索完成: 共 %d 个接口 (%d 个未配置)", total, uncfg))
    if uncfg > 0 then
        state.tab = "nodes"
    end
end

-- 扫描 AE 已有矿物（优先主机本地 ME 接口 + allItems 流式扫描，其次向在线 Client 请求）
local function fetchAeOres()
    state.aeError = nil
    addLog("正在读取 AE 已有矿物列表...")
    if redraw then redraw() end

    -- 方式 1：主机本身连了 ME 接口，直接本地读取（严禁调用 me.allItems 避免 AE2 重入崩服）
    for address in pairs(component.list("me_interface")) do
        local me = component.proxy(address)
        local counts = {}
        local ok, items = pcall(me.getItemsInNetwork)
        if ok and type(items) == "table" then
            for _, item in ipairs(items) do
                if item and (item.size or 0) > 0 then
                    local ore = extractOreName(item)
                    if ore then
                        counts[ore] = (counts[ore] or 0) + (item.size or 0)
                    end
                end
            end
            items = nil
            local list = {}
            for ore, cnt in pairs(counts) do
                table.insert(list, { n = ore, c = cnt })
            end
            table.sort(list, function(a, b) return a.c > b.c end)
            state.aeOres = list
            state.aeLoaded = true
            state.aeScroll = 0
            addLog(string.format("本地 ME 接口扫描完成: 发现 %d 种矿物", #list))
            return
        end
    end

    -- 方式 2：无线向任意在线 Client 请求扫描
    local targetHost = nil
    for _, hostAddr in pairs(state.interfaceHost) do
        targetHost = hostAddr
        break
    end
    if not targetHost then
        state.aeError = "无在线节点！请先点 [搜寻节点] 或在主机旁贴一个 ME 接口。"
        addLog("读取 AE 失败: 没有在线终端")
        return
    end

    sendMessage(targetHost, { name = "getAeOres", seq = nextSeq() })
    local aeDeadline = computer.uptime() + 6.0
    while computer.uptime() < aeDeadline do
        local rem = math.min(0.1, aeDeadline - computer.uptime())
        if rem <= 0 then break end
        local _, _, message = getModemMessage(rem)
        if message ~= nil and message.name == "aeOresResult" and type(message.data) == "table" then
            state.aeOres = message.data
            state.aeLoaded = true
            state.aeScroll = 0
            addLog(string.format("已从终端获取 AE 矿物: 共 %d 种", #state.aeOres))
            return
        end
    end

    state.aeError = "终端未响应！请先在左侧 [远程更新] 推送新版 client.lua"
    addLog("读取 AE 超时: 请更新终端 client.lua")
end

local function pushRulesAndStart()
    setting.init()
    local nodeCount = 0
    local rolesMap = {}
    for iaddr, hostAddr in pairs(state.interfaceHost) do
        nodeCount = nodeCount + 1
        local role = setting.getAddressName(iaddr)
        if role ~= nil then
            rolesMap[role] = rolesMap[role] or {}
            table.insert(rolesMap[role], {iaddr = iaddr, hostAddr = hostAddr})
        end
    end
    if nodeCount == 0 then
        searchInterfaces()
        for iaddr, hostAddr in pairs(state.interfaceHost) do
            nodeCount = nodeCount + 1
            local role = setting.getAddressName(iaddr)
            if role ~= nil then
                rolesMap[role] = rolesMap[role] or {}
                table.insert(rolesMap[role], {iaddr = iaddr, hostAddr = hostAddr})
            end
        end
    end
    if nodeCount == 0 then
        addLog("启动失败: 未搜到任何在线节点")
        return
    end

    addLog("正在打包规则并批量下发...")
    if redraw then redraw() end

    -- 连续两次静默暂停全网终端，给忙碌中的终端留足停机时间，并清空旧网卡消息队列
    for _ = 1, 2 do
        modem.broadcast(config.network.port, serialization.serialize({
            name = "setFilterStatus", data = {status = false}, silent = true
        }))
        os.sleep(0.4)
    end
    while getModemMessage(0) ~= nil do end

    -- 智能剪枝：剔除该矿在 GTNH 里根本不存在的冗余模板，减少 65%+ 规则量与终端内存占用
    local INFUSED_ORES = {
        Air=true, Fire=true, Water=true, Earth=true, Order=true, Entropy=true, Vis=true, Dull=true
    }
    local GROUND_ORES = {
        Pitchblende=true, Bentonite=true, Kaolinite=true, Talc=true, FullersEarth=true, ["Fullers Earth"]=true,
        Vermiculite=true, ["Basaltic Mineral Sand"]=true, ["Granitic Mineral Sand"]=true,
        ["Glauconite Sand"]=true, ["Cassiterite Sand"]=true, ["Garnet Sand"]=true, ["Quartz Sand"]=true,
        Salt=true, ["Rock Salt"]=true, Ash=true, ["Dark Ash"]=true, ["Rare Earth"]=true
    }
    local function isLabelUseful(ore, lbl)
        local isInf = INFUSED_ORES[ore] or string.find(ore, "Infused", 1, true) ~= nil
        if (not isInf) and (string.find(lbl, "Infused Stone", 1, true) or string.find(lbl, "Crystals", 1, true) or string.find(lbl, "Crystal Powder", 1, true)) then
            return false
        end
        local hasSand = string.find(ore, "Sand", 1, true) ~= nil or ore == "Quartz" or ore == "Oil"
        if (not hasSand) and string.find(lbl, " Sand", 1, true) then
            return false
        end
        if string.find(lbl, "Gravel Ore", 1, true) and ore ~= "Iron" and ore ~= "Gold" and ore ~= "Copper" and ore ~= "Tin" and ore ~= "Nickel" then
            return false
        end
        local isGnd = GROUND_ORES[ore] or string.find(ore, "Sand", 1, true) ~= nil
        if (not isGnd) and string.find(lbl, "^Ground ") then
            return false
        end
        return true
    end

    -- 1. 在主控本地按职责聚合、去重、剪枝所有规则
    local roleAgg = {}
    local function getAgg(role)
        if not roleAgg[role] then
            roleAgg[role] = {
                labels = {}, labelSeen = {},
                ids = {}, blIds = {}, blLabels = {}, logicals = {}
            }
        end
        return roleAgg[role]
    end

    for ore, list in pairs(setting.getAllProcess() or {}) do
        if type(ore) == "string" and type(list) == "table" then
            for role, rule in pairs(ruleSpawner.spawnSingleOreRule(ore, list) or {}) do
                local agg = getAgg(role)
                for _, lbl in ipairs((rule.whitelist and rule.whitelist.labels) or {}) do
                    if isLabelUseful(ore, lbl) and not agg.labelSeen[lbl] then
                        agg.labelSeen[lbl] = true
                        table.insert(agg.labels, lbl)
                    end
                end
            end
        end
    end

    local normalRules = ruleSpawner.spawnNormalRules()
    for role, rule in pairs(normalRules) do
        local agg = getAgg(role)
        for _, id in ipairs((rule.whitelist and rule.whitelist.ids) or {}) do table.insert(agg.ids, id) end
        for _, lbl in ipairs((rule.whitelist and rule.whitelist.labels) or {}) do
            if not agg.labelSeen[lbl] then
                agg.labelSeen[lbl] = true
                table.insert(agg.labels, lbl)
            end
        end
        for k, v in pairs((rule.blacklist and rule.blacklist.ids) or {}) do agg.blIds[k] = v end
        for k, v in pairs((rule.blacklist and rule.blacklist.labels) or {}) do agg.blLabels[k] = v end
        for _, lg in ipairs(rule.logicals or {}) do table.insert(agg.logicals, lg) end
    end

    -- 2. 按接口批量分片发送（每片 25 条标签，T1 CPU 秒解包），带真实时钟超时 + 重试 3 次
    local deadHosts = {}
    local function sendReliable(hostAddr, payload)
        if deadHosts[hostAddr] then return false end
        for attempt = 1, 3 do
            local seq = nextSeq()
            payload.seq = seq
            sendMessage(hostAddr, payload)
            local respFrom = waitResponse(hostAddr, seq, 3.5)
            if respFrom then return true end
        end
        deadHosts[hostAddr] = true
        addLog("警告: 终端 " .. hostAddr:sub(1, 8) .. " 无响应，已跳过")
        if redraw then redraw() end
        return false
    end

    local pushedCount = 0
    local CHUNK = 25
    for iaddr, hostAddr in pairs(state.interfaceHost) do
        local role = setting.getAddressName(iaddr)
        local agg = role and roleAgg[role]
        if not agg then
            -- 无规则接口直接清空
            if sendReliable(hostAddr, {
                name = "updateRules",
                data = { method = "addBatch", address = iaddr, reset = true, done = true }
            }) then
                pushedCount = pushedCount + 1
            end
        else
            local labels = agg.labels
            local totalChunks = math.max(1, math.ceil(#labels / CHUNK))
            for idx = 1, totalChunks do
                local slice = {}
                local s = (idx - 1) * CHUNK + 1
                local e = math.min(#labels, idx * CHUNK)
                for j = s, e do table.insert(slice, labels[j]) end

                local isFirst = (idx == 1)
                local isLast = (idx == totalChunks)
                local batch = {
                    method = "addBatch",
                    address = iaddr,
                    reset = isFirst,
                    done = isLast,
                    labels = slice,
                }
                if isLast then
                    if #agg.ids > 0 then batch.ids = agg.ids end
                    if next(agg.blIds) ~= nil then batch.blIds = agg.blIds end
                    if next(agg.blLabels) ~= nil then batch.blLabels = agg.blLabels end
                    if #agg.logicals > 0 then batch.logicals = agg.logicals end
                end
                if not sendReliable(hostAddr, { name = "updateRules", data = batch }) then
                    break
                end
            end
            if not deadHosts[hostAddr] then pushedCount = pushedCount + 1 end
        end
    end

    modem.broadcast(config.network.port, serialization.serialize({
        name = "setFilterStatus", data = {status = true}, silent = true
    }))
    state.filtering = true
    addLog(string.format("批量下发完成！已同步 %d/%d 个接口并启动", pushedCount, nodeCount))
end

local function stopFiltering()
    modem.broadcast(config.network.port, serialization.serialize({
        name = "setFilterStatus", data = {status = false}
    }))
    state.filtering = false
    addLog("已发送停止筛选指令")
end

local function updateClientFile(fileName, shouldReboot)
    if shouldReboot == nil then shouldReboot = true end
    local file = io.open("/home/" .. fileName, "r")
    if not file then
        addLog("推送失败: 找不到 /home/" .. fileName)
        return
    end
    local data = file:read("*a")
    file:close()

    -- 先停机让终端空闲，避免发包时终端卡在扫 AE
    modem.broadcast(config.network.port, serialization.serialize({
        name = "setFilterStatus", data = {status = false}, silent = true
    }))
    os.sleep(0.4)
    while getModemMessage(0) ~= nil do end

    local hosts = {}
    local seen = {}
    for _, hostAddr in pairs(state.interfaceHost) do
        if not seen[hostAddr] then
            seen[hostAddr] = true
            table.insert(hosts, hostAddr)
        end
    end

    local okCount = 0
    for _, hostAddr in ipairs(hosts) do
        local seq = nextSeq()
        local okSend, err = pcall(sendMessage, hostAddr, {
            name = "updateFiles",
            seq = seq,
            data = {content = data, fileName = fileName, reboot = shouldReboot}
        })
        if not okSend then
            addLog("发送失败 (" .. fileName .. "): " .. tostring(err))
            return
        end
        if waitResponse(hostAddr, seq) then
            okCount = okCount + 1
        else
            addLog("警告: 终端 " .. hostAddr:sub(1, 8) .. " 更新超时")
        end
    end
    addLog(string.format("推送 %s 完成: 成功 %d/%d 台%s", fileName, okCount, #hosts, shouldReboot and " (已重启)" or ""))
end

local function cloneDisk(targetPath)
    addLog("正在清空目标盘 " .. targetPath .. " ...")
    if redraw then redraw() end
    os.execute("rm -rf " .. targetPath .. "/*")
    for _, name in ipairs({"bin", "boot", "etc", "home", "lib", "usr", "init.lua"}) do
        if fs.exists("/" .. name) then
            os.execute("cp -r /" .. name .. " " .. targetPath .. "/")
        end
    end
    local f = io.open(targetPath .. "/home/.shrc", "w")
    if f then
        f:write("run-client.lua\n")
        f:close()
    end
    state.confirmDisk = false
    state.selectedDisk = nil
    addLog("刷盘完成！可拔出 " .. targetPath .. " 插到终端开机")
end

-- 检查某个职责是否可以合法接在当前流程链末尾
local function canAppendRole(role)
    local mType = setting.getRole(role)
    local ruleDef = mType and machineTypes[mType]
    if not ruleDef then return false end
    if #state.editChain == 0 then
        return ruleDef.self ~= nil
    else
        local prevRole = state.editChain[#state.editChain]
        local prevType = setting.getRole(prevRole)
        return ruleDef.self ~= nil or (prevType ~= nil and ruleDef[prevType] ~= nil)
    end
end

-- 临时切终端用于少量键盘输入（新建自定义职责 / 手动补录不在 AE 里的矿名）
local function runInTerminal(fn)
    gpu.setBackground(0x000000)
    gpu.setForeground(0xFFFFFF)
    term.clear()
    term.setCursor(1, 1)
    local ok, err = pcall(fn)
    if not ok then
        print("执行出错: " .. tostring(err))
        print("按回车返回触屏界面...")
        io.read()
    end
    gpu.setResolution(W, H)
end

local function createNewRoleInteractive(bindAddr)
    runInTerminal(function()
        print("=== 新建职责 ===")
        io.write("请输入新职责名称 (例如: 熔炉)，留空取消:\n> ")
        local roleName = io.read()
        if type(roleName) ~= "string" or roleName == "" then return end

        local types = {}
        for k, _ in pairs(machineTypes) do table.insert(types, k) end
        table.sort(types)
        print("\n请选择该职责对应的机器类型:")
        for i, t in ipairs(types) do
            print(string.format("  %d. %s", i, t))
        end
        io.write("输入编号:\n> ")
        local idx = tonumber(io.read())
        if idx and types[idx] then
            setting.setRole(roleName, types[idx])
            if bindAddr then
                setting.setInterfaceRole(bindAddr, roleName)
            end
            setting.store()
            addLog(string.format("已新建职责 [%s] -> %s", roleName, types[idx]))
        end
    end)
end

local function manualAddOreToSelection()
    runInTerminal(function()
        print("=== 手动输入矿名加入选中列表 ===")
        print("只输入矿名本身 (例如: 铜)，留空回车返回 GUI:")
        while true do
            io.write("> ")
            local ore = io.read()
            if type(ore) ~= "string" or ore == "" then break end
            state.selectedOres[ore] = true
            local exists = false
            for _, item in ipairs(state.aeOres) do
                if item.n == ore then exists = true; break end
            end
            if not exists then
                table.insert(state.aeOres, 1, { n = ore, c = 0 })
            end
            print("  已勾选: " .. ore)
        end
    end)
end

-- 扫描 AE 物品（带关键词过滤 + 最多保留前 200 项，防止主控内存爆缓冲区 OOM）
local function fetchAeAllItems()
    state.wlAeItems = {}
    addLog("正在扫描 AE 物品...")
    if redraw then redraw() end
    local list = {}
    local kw = (state.wlFilter or ""):lower()
    local function handle(item)
        if item and (item.size or 0) > 0 and item.name then
            local id = string.format("%s:%d", tostring(item.name), tonumber(item.damage) or 0)
            local lbl = tostring(item.label or id)
            if kw == "" or string.find(lbl:lower(), kw, 1, true) or string.find(id:lower(), kw, 1, true) then
                table.insert(list, {
                    id = id,
                    label = lbl,
                    c = item.size or 0,
                })
            end
        end
    end
    local scanned = false
    for address in pairs(component.list("me_interface")) do
        local me = component.proxy(address)
        -- 严禁调用 me.allItems()（避免 OC NetworkContents.postChange 触发 AE2 重入崩服）
        local ok, items = pcall(me.getItemsInNetwork)
        if ok and type(items) == "table" then
            scanned = true
            for _, item in ipairs(items) do handle(item) end
            items = nil
            break
        end
    end
    if not scanned then
        addLog("扫描失败: 主控未直连 ME 接口（请使用[手动输ID]或在主控旁贴ME接口）")
        return
    end
    table.sort(list, function(a, b) return a.c > b.c end)
    -- 仅保留前 200 项，避免驻留几千项撑爆主控内存
    local capped = {}
    for i = 1, math.min(#list, 200) do capped[i] = list[i] end
    list = nil
    state.wlAeItems = capped
    state.wlAeLoaded = true
    state.wlScroll = 0
    addLog(string.format("AE 物品扫描完成: 显示前 %d 种%s", #capped, kw ~= "" and (" (关键词:" .. kw .. ")") or ""))
end

local function manualAddWhitelistId(role)
    if not role then return end
    runInTerminal(function()
        print("=== 为 [" .. role .. "] 手动添加自定义物品 ID ===")
        print("格式: 模组ID:物品名:Meta (支持 :* 通配任意Meta)")
        print("例如: minecraft:stained_hardened_clay:8  或  minecraft:stained_hardened_clay:*")
        print("留空回车返回 GUI:")
        local added = 0
        while true do
            io.write("> ")
            local id = io.read()
            if type(id) ~= "string" or id == "" then break end
            setting.addIdWhitelist(role, id, true, "手动添加")
            added = added + 1
            print("  已加入白名单: " .. id)
        end
        if added > 0 then
            setting.store()
            addLog(string.format("已为 [%s] 添加 %d 条自定义物品白名单", role, added))
        end
    end)
end

local function inputWhitelistFilter()
    runInTerminal(function()
        print("=== 搜索 AE 物品 (英文名或物品ID关键字) ===")
        print("例如: clay / stained / cobblestone，留空回车显示库存前200种:")
        io.write("> ")
        local kw = io.read()
        if type(kw) == "string" then
            state.wlFilter = kw:lower()
        else
            state.wlFilter = ""
        end
        state.wlScroll = 0
        state.wlAeLoaded = false
    end)
    fetchAeAllItems()
end

-- =====================
-- 界面绘制
-- =====================

local SIDE_W = 18
local MAIN_X = SIDE_W + 2
local MAIN_W = W - MAIN_X

local function countTable(t)
    local n = 0
    for _ in pairs(t or {}) do n = n + 1 end
    return n
end

local function getFilteredAeOres()
    local res = {}
    local allProc = setting.getAllProcess() or {}
    for _, item in ipairs(state.aeOres) do
        local hasProc = allProc[item.n] ~= nil
        if (not state.onlyUnconfigured) or (not hasProc) then
            table.insert(res, { n = item.n, c = item.c, hasProc = hasProc })
        end
    end
    return res
end

local function drawHeader()
    fillRect(1, 1, W, 3, C.header, C.white)
    drawText(3, 2, "GTNH 矿处中控系统 [触屏版]", C.white, C.header)

    local stText = state.filtering and " ● 运行中 " or " ○ 已停止 "
    local stBg = state.filtering and C.green or C.red
    drawText(34, 2, stText, C.white, stBg)

    local freeK = math.floor((computer.freeMemory() or 0) / 1024)
    local totalK = math.floor((computer.totalMemory() or 0) / 1024)
    local stats = string.format("节点:%d 工艺:%d 内存:%d/%dK", countTable(state.interfaceHost), countTable(setting.getAllProcess()), freeK, totalK)
    drawText(46, 2, stats, freeK < 80 and C.yellow or C.muted, C.header, math.max(10, W - 56))

    addButton(W - 9, 1, 9, 3, "退出", C.red, C.white, function()
        state.running = false
    end)
end

local function drawSidebar()
    fillRect(1, 4, SIDE_W, H - 3, C.panel, C.text)
    local btnH = (H >= 28) and 3 or 2
    local y = 5
    local function sideBtn(label, bg, onClick)
        addButton(2, y, SIDE_W - 2, btnH, label, bg, C.white, onClick)
        y = y + btnH
    end

    sideBtn("▶ 开始筛选", C.green, function()
        pushRulesAndStart()
    end)
    sideBtn("■ 停止筛选", C.red, function()
        stopFiltering()
    end)
    if H >= 28 then y = y + 1 end
    sideBtn("总览与日志", state.tab == "overview" and C.btnActive or C.btnBg, function()
        state.wlAeItems = {}; state.wlAeLoaded = false
        state.tab = "overview"
    end)
    sideBtn("节点管理", state.tab == "nodes" and C.btnActive or C.btnBg, function()
        state.wlAeItems = {}; state.wlAeLoaded = false
        state.tab = "nodes"
        state.selectedInterface = nil
    end)
    sideBtn("矿处工艺", (state.tab == "ores" or state.tab == "ores_edit" or state.tab == "custom_items") and C.btnActive or C.btnBg, function()
        state.wlAeItems = {}; state.wlAeLoaded = false
        state.tab = "ores"
    end)
    sideBtn("刷终端盘", state.tab == "disk" and C.btnActive or C.btnBg, function()
        state.wlAeItems = {}; state.wlAeLoaded = false
        state.tab = "disk"
        state.confirmDisk = false
    end)
    sideBtn("远程更新", state.tab == "update" and C.btnActive or C.btnBg, function()
        state.wlAeItems = {}; state.wlAeLoaded = false
        state.tab = "update"
    end)
end

local function drawOverviewTab()
    drawText(MAIN_X, 5, "在线节点总览", C.white, C.bg)
    addButton(W - 15, 4, 14, 3, "↻ 搜寻节点", C.accent, C.white, function()
        searchInterfaces()
    end)

    local y = 8
    local list = {}
    for addr, host in pairs(state.interfaceHost) do
        table.insert(list, {addr = addr, host = host, role = setting.getAddressName(addr)})
    end
    table.sort(list, function(a, b) return (a.role or "zzz") < (b.role or "zzz") end)

    if #list == 0 then
        drawText(MAIN_X, y, "暂无在线节点，请点击右上角 [搜寻节点]", C.yellow, C.bg)
    else
        local maxNodes = math.min(#list, 7)
        for i = 1, maxNodes do
            local item = list[i]
            local badge = item.role or "未配置!"
            local badgeBg = item.role and C.cyan or C.yellow
            drawText(MAIN_X, y, " " .. badge .. " ", C.white, badgeBg)
            local info = string.format(" ME:%s  终端:%s", item.addr:sub(1, 8), item.host:sub(1, 8))
            drawText(MAIN_X + unicode.wlen(badge) + 3, y, info, C.text, C.bg, MAIN_W - 14)
            y = y + 1
        end
        if #list > maxNodes then
            drawText(MAIN_X, y, string.format("... 还有 %d 个节点 (点左侧[节点管理]查看)", #list - maxNodes), C.muted, C.bg)
        end
    end

    local logTop = math.max(16, H - 11)
    fillRect(MAIN_X, logTop, MAIN_W, 1, C.border, C.muted)
    drawText(MAIN_X + 1, logTop, " 实时日志 ", C.white, C.border)
    for i = 1, math.min(#state.logs, H - logTop - 1) do
        drawText(MAIN_X, logTop + i, "> " .. state.logs[i], C.muted, C.bg, MAIN_W)
    end
end

local function drawNodesTab()
    if state.selectedInterface then
        local addr = state.selectedInterface
        drawText(MAIN_X, 5, "为接口分配职责: " .. addr:sub(1, 13) .. "...", C.white, C.bg)
        addButton(W - 11, 4, 10, 3, "← 返回", C.btnBg, C.white, function()
            state.selectedInterface = nil
        end)

        local roles = {}
        for r, mType in pairs(setting.getRoles()) do
            table.insert(roles, {role = r, mType = mType})
        end
        table.sort(roles, function(a, b) return a.role < b.role end)

        local col, row = 0, 0
        local bw = math.floor((MAIN_W - 4) / 3)
        for _, item in ipairs(roles) do
            local bx = MAIN_X + col * (bw + 1)
            local by = 8 + row * 4
            if by + 2 <= H - 4 then
                local cur = setting.getAddressName(addr) == item.role
                local label = item.role .. "(" .. item.mType .. ")"
                addButton(bx, by, bw, 3, label, cur and C.green or C.btnBg, C.white, function()
                    setting.setInterfaceRole(addr, item.role)
                    setting.store()
                    addLog(string.format("已绑定 %s -> %s", addr:sub(1, 8), item.role))
                    state.selectedInterface = nil
                end)
            end
            col = col + 1
            if col >= 3 then col = 0; row = row + 1 end
        end

        addButton(MAIN_X, H - 3, 22, 3, "+ 新建自定义职责", C.purple, C.white, function()
            createNewRoleInteractive(addr)
            state.selectedInterface = nil
        end)
        return
    end

    drawText(MAIN_X, 5, "节点管理 (点击接口绑定职责，支持滚轮)", C.white, C.bg)
    addButton(W - 15, 4, 14, 3, "↻ 重新搜索", C.accent, C.white, function()
        searchInterfaces()
    end)

    local list = {}
    for addr, host in pairs(state.interfaceHost) do
        table.insert(list, {addr = addr, host = host, role = setting.getAddressName(addr)})
    end
    table.sort(list, function(a, b)
        if (a.role == nil) ~= (b.role == nil) then return a.role == nil end
        return a.addr < b.addr
    end)

    if #list == 0 then
        drawText(MAIN_X, 9, "未找到在线节点，请点击右上角 [重新搜索]", C.yellow, C.bg)
        return
    end

    local visible = math.max(1, math.floor((H - 9) / 2))
    local maxScroll = math.max(0, #list - visible)
    if state.nodeScroll > maxScroll then state.nodeScroll = maxScroll end
    if state.nodeScroll < 0 then state.nodeScroll = 0 end

    local y = 8
    for i = state.nodeScroll + 1, math.min(#list, state.nodeScroll + visible) do
        local item = list[i]
        local roleStr = item.role and ("[" .. item.role .. "]") or "[未配置 - 点此绑定]"
        local bg = item.role and C.btnBg or C.yellow
        local label = string.format("%s  ME:%s  终端:%s", roleStr, item.addr:sub(1, 8), item.host:sub(1, 8))
        addButton(MAIN_X, y, MAIN_W - 1, 1, label, bg, C.white, function()
            state.selectedInterface = item.addr
        end, true)
        y = y + 2
    end
end

local function drawOresTab()
    drawText(MAIN_X, 5, "已配矿处工艺 (滚轮翻页, 点击编辑)", C.white, C.bg, math.max(10, (W - 35) - MAIN_X))
    addButton(W - 34, 4, 16, 3, "★ 自定义物品", C.purple, C.white, function()
        state.tab = "custom_items"
        if not state.wlRole then
            for r, _ in pairs(setting.getRoles()) do state.wlRole = r; break end
        end
    end)
    addButton(W - 17, 4, 16, 3, "+ 编排新工艺", C.green, C.white, function()
        state.editChain = {}
        state.selectedOres = {}
        state.tab = "ores_edit"
        if not state.aeLoaded then
            fetchAeOres()
        end
    end)

    local list = {}
    for ore, chain in pairs(setting.getAllProcess() or {}) do
        local chainStr = (type(chain) == "table") and table.concat(chain, "->") or tostring(chain)
        table.insert(list, {rawOre = ore, ore = tostring(ore), chain = chainStr, rawChain = chain})
    end
    table.sort(list, function(a, b) return a.ore < b.ore end)

    local visible = math.max(1, H - 11)
    local maxScroll = math.max(0, #list - visible)
    if state.oreScroll > maxScroll then state.oreScroll = maxScroll end
    if state.oreScroll < 0 then state.oreScroll = 0 end

    if #list == 0 then
        drawText(MAIN_X, 9, "尚未配置任何矿物工艺，点击右上角 [+ 编排新工艺]", C.yellow, C.bg)
    else
        local y = 8
        for i = state.oreScroll + 1, math.min(#list, state.oreScroll + visible) do
            local item = list[i]
            local lineText = string.format("%s: %s", displayOre(item.ore, true), item.chain)
            addButton(MAIN_X, y, MAIN_W - 8, 1, lineText, C.btnBg, C.text, function()
                state.editChain = {}
                if type(item.rawChain) == "table" then
                    for _, step in ipairs(item.rawChain) do
                        table.insert(state.editChain, step)
                    end
                end
                state.selectedOres = { [item.ore] = true }
                state.tab = "ores_edit"
                if not state.aeLoaded then fetchAeOres() end
            end, true)
            addButton(W - 7, y, 6, 1, "删除", C.red, C.white, function()
                setting.removeProcess(item.rawOre)
                setting.store()
                addLog("已删除矿物工艺: " .. item.ore)
            end)
            y = y + 1
        end
    end

    -- 底部滚动控制栏
    addButton(MAIN_X, H - 2, 10, 1, "▲ 上滚", C.btnBg, C.white, function()
        state.oreScroll = math.max(0, state.oreScroll - 5)
    end)
    addButton(MAIN_X + 11, H - 2, 10, 1, "▼ 下滚", C.btnBg, C.white, function()
        state.oreScroll = math.min(maxScroll, state.oreScroll + 5)
    end)
    drawText(MAIN_X + 23, H - 2, string.format("共 %d 种工艺 (显示 %d-%d)", #list, #list > 0 and (state.oreScroll + 1) or 0, math.min(#list, state.oreScroll + visible)), C.muted, C.bg)
end

-- 全 GUI 工艺编辑器（选流程 + 滚轮多选 AE 已有矿物 + 保存）
local function drawOresEditTab()
    drawText(MAIN_X, 4, "GUI 工艺编排器", C.white, C.bg)
    addButton(W - 11, 4, 10, 1, "← 返回", C.btnBg, C.white, function()
        state.wlAeItems = {}; state.wlAeLoaded = false
        state.tab = "ores"
    end)

    -- 1. 当前流程链显示条
    local chainText = (#state.editChain > 0) and table.concat(state.editChain, " => ") or "(请点下方职责按钮依次添加步骤)"
    fillRect(MAIN_X, 6, MAIN_W - 15, 1, C.panel, C.white)
    drawText(MAIN_X + 1, 6, "流程: " .. chainText, #state.editChain > 0 and C.white or C.muted, C.panel, MAIN_W - 17)
    addButton(W - 14, 6, 6, 1, "退格", C.yellow, C.white, function()
        if #state.editChain > 0 then table.remove(state.editChain) end
    end)
    addButton(W - 7, 6, 6, 1, "清空", C.red, C.white, function()
        state.editChain = {}
    end)

    -- 2. 职责步骤按钮区（最多占 2 行，每行最多 6 个）
    local roles = {}
    for r, _ in pairs(setting.getRoles()) do
        table.insert(roles, r)
    end
    table.sort(roles)

    local cols = math.min(6, math.max(1, math.floor(MAIN_W / 12)))
    local bw = math.floor((MAIN_W - cols) / cols)
    local roleRows = 0
    for idx, r in ipairs(roles) do
        local col = (idx - 1) % cols
        local row = math.floor((idx - 1) / cols)
        if row < 2 then
            roleRows = row + 1
            local bx = MAIN_X + col * (bw + 1)
            local by = 8 + row * 2
            local legal = canAppendRole(r)
            addButton(bx, by, bw, 1, r, legal and C.cyan or C.btnDim, legal and C.white or C.dim, function()
                if legal then
                    table.insert(state.editChain, r)
                else
                    addLog("无法添加 [" .. r .. "]：不能接在当前步骤之后")
                end
            end)
        end
    end

    -- 3. AE 已有矿物多选列表（支持滚轮）
    local aeHeaderY = 8 + roleRows * 2 + 1
    drawText(MAIN_X, aeHeaderY, "AE 已有矿物 (滚轮翻页, 点击多选):", C.white, C.bg, math.max(10, (W - 36) - MAIN_X))
    addButton(W - 35, aeHeaderY, 10, 1, "↻ 刷新AE", C.accent, C.white, function()
        fetchAeOres()
    end)
    addButton(W - 24, aeHeaderY, 11, 1, state.onlyUnconfigured and "[✓]未配" or "[ ]仅未配", state.onlyUnconfigured and C.purple or C.btnBg, C.white, function()
        state.onlyUnconfigured = not state.onlyUnconfigured
        state.aeScroll = 0
    end)
    addButton(W - 12, aeHeaderY, 11, 1, "⌨ 手动输入", C.btnBg, C.white, function()
        manualAddOreToSelection()
    end)

    local listTop = aeHeaderY + 2
    local listBottom = H - 4
    local visibleRows = math.max(1, listBottom - listTop + 1)
    local aeList = getFilteredAeOres()

    -- 双列显示 AE 矿物，一屏能看 16~20 种！
    local perRow = 2
    local colW = math.floor((MAIN_W - 2) / perRow)
    local totalRows = math.ceil(#aeList / perRow)
    local maxScroll = math.max(0, totalRows - visibleRows)
    if state.aeScroll > maxScroll then state.aeScroll = maxScroll end
    if state.aeScroll < 0 then state.aeScroll = 0 end

    if state.aeError then
        drawText(MAIN_X, listTop + 1, state.aeError, C.yellow, C.bg, MAIN_W)
    elseif #aeList == 0 then
        drawText(MAIN_X, listTop + 1, "列表为空 (可点 [刷新AE] 或 [手动输入])", C.muted, C.bg)
    else
        for r = 0, visibleRows - 1 do
            local rowIdx = state.aeScroll + r
            for c = 0, perRow - 1 do
                local itemIdx = rowIdx * perRow + c + 1
                local item = aeList[itemIdx]
                if item then
                    local bx = MAIN_X + c * (colW + 1)
                    local by = listTop + r
                    local checked = state.selectedOres[item.n] == true
                    local tag = item.hasProc and "★" or ""
                    local label = string.format("%s %s%s (%s)", checked and "[✓]" or "[ ]", displayOre(item.n, false), tag, formatCount(item.c))
                    local bg = checked and C.green or C.btnBg
                    addButton(bx, by, colW, 1, label, bg, C.white, function()
                        if state.selectedOres[item.n] then
                            state.selectedOres[item.n] = nil
                        else
                            state.selectedOres[item.n] = true
                        end
                    end, true)
                end
            end
        end
    end

    -- 4. 底部保存栏
    local selCount = countTable(state.selectedOres)
    addButton(MAIN_X, H - 2, 8, 1, "▲上滚", C.btnBg, C.white, function()
        state.aeScroll = math.max(0, state.aeScroll - 4)
    end)
    addButton(MAIN_X + 9, H - 2, 8, 1, "▼下滚", C.btnBg, C.white, function()
        state.aeScroll = math.min(maxScroll, state.aeScroll + 4)
    end)
    drawText(MAIN_X + 19, H - 2, string.format("已选:%d种  流程:%d步", selCount, #state.editChain), C.text, C.bg)

    local canSave = (selCount > 0 and #state.editChain > 0)
    addButton(W - 21, H - 3, 20, 3, "✓ 保存选中工艺", canSave and C.green or C.btnDim, canSave and C.white or C.dim, function()
        if not canSave then
            addLog("请先选择至少 1 个流程步骤和 1 种矿物！")
            return
        end
        local saved = 0
        for ore, _ in pairs(state.selectedOres) do
            if type(ore) == "string" and ore ~= "" then
                local chainCopy = {}
                for _, step in ipairs(state.editChain) do table.insert(chainCopy, step) end
                setting.setProcess(ore, chainCopy)
                saved = saved + 1
            end
        end
        setting.store()
        state.selectedOres = {}
        addLog(string.format("已保存 %d 种矿物工艺 (%s)", saved, table.concat(state.editChain, "=>")))
        state.tab = "ores"
        if state.filtering then
            pushRulesAndStart()
        end
    end)
end

local function drawCustomItemsTab()
    drawText(MAIN_X, 4, "自定义物品白名单 (任意非矿石物品)", C.white, C.bg, math.max(10, (W - 12) - MAIN_X))
    addButton(W - 11, 4, 10, 1, "← 返回", C.btnBg, C.white, function()
        state.wlAeItems = {}; state.wlAeLoaded = false
        state.tab = "ores"
    end)

    -- 1. 选择目标职责
    local roles = {}
    for r, _ in pairs(setting.getRoles()) do table.insert(roles, r) end
    table.sort(roles)
    if not state.wlRole and #roles > 0 then state.wlRole = roles[1] end

    local cols = math.min(6, math.max(1, math.floor(MAIN_W / 12)))
    local bw = math.floor((MAIN_W - cols) / cols)
    local roleRows = 0
    for idx, r in ipairs(roles) do
        local col = (idx - 1) % cols
        local row = math.floor((idx - 1) / cols)
        if row < 2 then
            roleRows = row + 1
            local bx = MAIN_X + col * (bw + 1)
            local by = 6 + row * 2
            local isCur = (state.wlRole == r)
            addButton(bx, by, bw, 1, r, isCur and C.green or C.btnBg, C.white, function()
                state.wlRole = r
                state.wlScroll = 0
            end)
        end
    end

    -- 2. 模式切换与操作栏
    local barY = 6 + roleRows * 2 + 1
    addButton(MAIN_X, barY, 14, 1, "已添加列表", state.wlMode == "list" and C.btnActive or C.btnBg, C.white, function()
        state.wlMode = "list"
        state.wlScroll = 0
    end)
    addButton(MAIN_X + 15, barY, 16, 1, "从AE选任意物品", state.wlMode == "ae" and C.btnActive or C.btnBg, C.white, function()
        state.wlMode = "ae"
        state.wlScroll = 0
        if not state.wlAeLoaded then fetchAeAllItems() end
    end)
    if state.wlMode == "ae" then
        addButton(MAIN_X + 32, barY, 10, 1, "↻ 刷新AE", C.accent, C.white, function()
            fetchAeAllItems()
        end)
        local kwLabel = (state.wlFilter ~= "") and ("🔍:" .. state.wlFilter) or "🔍 搜索"
        addButton(MAIN_X + 43, barY, 14, 1, kwLabel, state.wlFilter ~= "" and C.purple or C.btnBg, C.white, function()
            inputWhitelistFilter()
        end)
    end
    addButton(W - 12, barY, 11, 1, "⌨ 手动输ID", C.cyan, C.white, function()
        manualAddWhitelistId(state.wlRole)
    end)

    -- 3. 列表区域
    local listTop = barY + 2
    local listBottom = H - 4
    local visible = math.max(1, listBottom - listTop + 1)
    local allWl = setting.getAllIdWhitelist() or {}
    local roleWl = (state.wlRole and allWl[state.wlRole]) or {}

    if state.wlMode == "list" then
        local entries = {}
        for id, meta in pairs(roleWl) do
            local enabled = (meta == true) or (type(meta) == "table" and meta.enable)
            if enabled then
                local cmt = (type(meta) == "table" and meta.comments and meta.comments ~= "") and meta.comments or ""
                table.insert(entries, { id = tostring(id), rawId = id, cmt = cmt })
            end
        end
        table.sort(entries, function(a, b) return a.id < b.id end)

        local maxScroll = math.max(0, #entries - visible)
        if state.wlScroll > maxScroll then state.wlScroll = maxScroll end
        if state.wlScroll < 0 then state.wlScroll = 0 end

        if #entries == 0 then
            drawText(MAIN_X, listTop + 1, string.format("[%s] 暂无自定义白名单物品，可点上方 [从AE选任意物品] 或 [手动输ID]", tostring(state.wlRole or "")), C.muted, C.bg, MAIN_W)
        else
            for i = 0, math.min(visible - 1, #entries - state.wlScroll - 1) do
                local it = entries[state.wlScroll + i + 1]
                local y = listTop + i
                local txt = (it.cmt ~= "") and (it.cmt .. "  [" .. it.id .. "]") or it.id
                drawText(MAIN_X, y, txt, C.text, C.bg, MAIN_W - 8)
                addButton(W - 7, y, 6, 1, "删除", C.red, C.white, function()
                    if setting.data.idWhitelist[state.wlRole] then
                        setting.data.idWhitelist[state.wlRole][it.rawId] = nil
                        setting.store()
                        addLog("已移除白名单: " .. it.id)
                    end
                end)
            end
        end

        addButton(MAIN_X, H - 2, 8, 1, "▲上滚", C.btnBg, C.white, function()
            state.wlScroll = math.max(0, state.wlScroll - 4)
        end)
        addButton(MAIN_X + 9, H - 2, 8, 1, "▼下滚", C.btnBg, C.white, function()
            state.wlScroll = math.min(maxScroll, state.wlScroll + 4)
        end)
        drawText(MAIN_X + 19, H - 2, string.format("共 %d 条", #entries), C.muted, C.bg)
    else
        -- 从 AE 全物品列表筛选 + 点击勾选加入/移出当前职责白名单
        local filtered = {}
        local kw = state.wlFilter or ""
        for _, it in ipairs(state.wlAeItems) do
            if kw == "" or string.find(it.label:lower(), kw, 1, true) or string.find(it.id:lower(), kw, 1, true) then
                table.insert(filtered, it)
            end
        end
        local maxScroll = math.max(0, #filtered - visible)
        if state.wlScroll > maxScroll then state.wlScroll = maxScroll end
        if state.wlScroll < 0 then state.wlScroll = 0 end

        if #filtered == 0 then
            drawText(MAIN_X, listTop + 1, "没有匹配的 AE 物品 (点 [刷新AE] 或清空搜索关键词)", C.yellow, C.bg, MAIN_W)
        else
            for i = 0, math.min(visible - 1, #filtered - state.wlScroll - 1) do
                local it = filtered[state.wlScroll + i + 1]
                local y = listTop + i
                local meta = roleWl[it.id]
                local checked = (meta == true) or (type(meta) == "table" and meta.enable)
                local line = string.format("%s %s (%s)  [%s]", checked and "[✓]" or "[ ]", it.label, formatCount(it.c), it.id)
                addButton(MAIN_X, y, MAIN_W - 1, 1, line, checked and C.green or C.btnBg, C.white, function()
                    if not state.wlRole then return end
                    if checked then
                        if setting.data.idWhitelist[state.wlRole] then
                            setting.data.idWhitelist[state.wlRole][it.id] = nil
                        end
                        addLog(string.format("从 [%s] 移除: %s", state.wlRole, it.label))
                    else
                        setting.addIdWhitelist(state.wlRole, it.id, true, it.label)
                        addLog(string.format("已加入 [%s]: %s", state.wlRole, it.label))
                    end
                    setting.store()
                end, true)
            end
        end

        addButton(MAIN_X, H - 2, 8, 1, "▲上滚", C.btnBg, C.white, function()
            state.wlScroll = math.max(0, state.wlScroll - 5)
        end)
        addButton(MAIN_X + 9, H - 2, 8, 1, "▼下滚", C.btnBg, C.white, function()
            state.wlScroll = math.min(maxScroll, state.wlScroll + 5)
        end)
        drawText(MAIN_X + 19, H - 2, string.format("匹配 %d / %d 种", #filtered, #state.wlAeItems), C.muted, C.bg)
    end

    -- 右下角一键推送生效
    addButton(W - 21, H - 3, 20, 3, "✓ 立即同步到终端", C.green, C.white, function()
        pushRulesAndStart()
    end)
end

local function drawDiskTab()
    drawText(MAIN_X, 5, "一键刷终端硬盘 (插入空白/旧硬盘到第二槽位)", C.white, C.bg)

    local rootProxy = fs.get("/")
    local disks = {}
    for proxy, path in fs.mounts() do
        if proxy ~= rootProxy and not proxy.isReadOnly() and path:sub(1, 5) == "/mnt/" then
            table.insert(disks, {
                path = path,
                label = proxy.getLabel() or ("未命名-" .. proxy.address:sub(1, 6))
            })
        end
    end
    table.sort(disks, function(a, b) return a.path < b.path end)

    if #disks == 0 then
        drawText(MAIN_X, 9, "未检测到可写硬盘！请把目标硬盘插进机箱第二个硬盘槽。", C.yellow, C.bg)
        addButton(MAIN_X, 12, 16, 3, "↻ 刷新硬盘", C.accent, C.white, function() end)
        return
    end

    local y = 8
    for _, d in ipairs(disks) do
        local isSel = (state.selectedDisk == d.path)
        local text = string.format("%s  (%s)", d.path, d.label)
        addButton(MAIN_X, y, MAIN_W - 2, 3, text, isSel and C.btnActive or C.btnBg, C.white, function()
            state.selectedDisk = d.path
            state.confirmDisk = false
        end)
        y = y + 4
    end

    if state.selectedDisk then
        if not state.confirmDisk then
            addButton(MAIN_X, H - 4, 26, 3, "刷机到 " .. state.selectedDisk, C.yellow, C.white, function()
                state.confirmDisk = true
            end)
        else
            drawText(MAIN_X, H - 6, "警告: 将清空 " .. state.selectedDisk .. " 所有数据并写入终端系统！", C.yellow, C.bg)
            addButton(MAIN_X, H - 4, 22, 3, "确认清空并刷盘", C.red, C.white, function()
                cloneDisk(state.selectedDisk)
            end)
            addButton(MAIN_X + 24, H - 4, 12, 3, "取消", C.btnBg, C.white, function()
                state.confirmDisk = false
            end)
        end
    end
end

local function drawUpdateTab()
    drawText(MAIN_X, 5, "无线远程热更新全网终端", C.white, C.bg)
    drawText(MAIN_X, 7, "修改本地 client 代码后，点下方按钮即可无线推送并热重启所有终端：", C.muted, C.bg, MAIN_W)

    addButton(MAIN_X, 10, 34, 3, "⬆ 一键推送高性能版 (worker+client)", C.green, C.white, function()
        updateClientFile("client/worker.lua", false)
        os.sleep(0.5)
        updateClientFile("client/client.lua", true)
    end)
    addButton(MAIN_X, 14, 34, 3, "⬆ 仅推送更新 client/worker.lua", C.accent, C.white, function()
        updateClientFile("client/worker.lua", true)
    end)
    addButton(MAIN_X, 18, 34, 3, "⬆ 仅推送更新 client/client.lua", C.purple, C.white, function()
        updateClientFile("client/client.lua", true)
    end)
end

redraw = function()
    state.buttons = {}
    fillRect(1, 1, W, H, C.bg, C.text)
    drawHeader()
    drawSidebar()

    if state.tab == "overview" then
        drawOverviewTab()
    elseif state.tab == "nodes" then
        drawNodesTab()
    elseif state.tab == "ores" then
        drawOresTab()
    elseif state.tab == "ores_edit" then
        drawOresEditTab()
    elseif state.tab == "custom_items" then
        drawCustomItemsTab()
    elseif state.tab == "disk" then
        drawDiskTab()
    elseif state.tab == "update" then
        drawUpdateTab()
    end
end

-- =====================
-- 主循环（支持触屏点击 + 鼠标滚轮）
-- =====================

gpu.setResolution(W, H)
addLog("触屏中控系统 v2 已启动")
searchInterfaces()

local dirty = true
while state.running do
    if dirty then
        redraw()
        dirty = false
    end
    local ev, _, x, y, dir = event.pull()
    if ev == "touch" and x and y then
        for i = #state.buttons, 1, -1 do
            local b = state.buttons[i]
            if x >= b.x1 and x <= b.x2 and y >= b.y1 and y <= b.y2 then
                local ok, err = pcall(b.onClick)
                if not ok then
                    addLog("操作出错: " .. tostring(err))
                end
                dirty = true
                break
            end
        end
    elseif ev == "scroll" and dir then
        -- OC 滚轮事件: dir = 1 向上滚, dir = -1 向下滚
        local delta = (dir > 0) and -2 or 2
        if state.tab == "ores_edit" then
            state.aeScroll = math.max(0, state.aeScroll + delta)
            dirty = true
        elseif state.tab == "custom_items" then
            state.wlScroll = math.max(0, state.wlScroll + delta)
            dirty = true
        elseif state.tab == "ores" then
            state.oreScroll = math.max(0, state.oreScroll + delta)
            dirty = true
        elseif state.tab == "nodes" and not state.selectedInterface then
            state.nodeScroll = math.max(0, state.nodeScroll + delta)
            dirty = true
        end
    end
end

-- 安全退出，恢复终端
gpu.setResolution(origW, origH)
gpu.setBackground(0x000000)
gpu.setForeground(0xFFFFFF)
term.clear()
term.setCursor(1, 1)
print("已安全退出触屏中控界面。")
