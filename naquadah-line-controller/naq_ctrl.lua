-- GTNH 通用 AE 单步样板自动调度器（硅岩三合一中控触屏版）
-- 放到连接硅岩子网 ME 接口的 OC 电脑 /home/naq_ctrl.lua
-- 配套配置：/home/naq_config.lua
-- 硬件：1 台 OC 电脑 + 适配器紧贴硅岩子网 ME 接口 + T2/T3 触屏即可（零网络、零数据库升级！）

local component = require("component")
local computer = require("computer")
local event = require("event")
local term = require("term")
local unicode = require("unicode")

local cfg = require("naq_config")
local gpu = component.gpu
local uiInterval = cfg.uiInterval or 1.5
local keepFree = cfg.keepFreeCpus or 0
local queueSameMachine = cfg.queueSameMachine ~= false
local targetSeconds = cfg.targetJobSeconds or 20
local inletLow = cfg.inletLowFraction or 0.25
-- 低水位优先派单后，给同机其他配方的正常竞争轮数。化反还有 14 条默认规则。
local inletTurns = {["EBF-1"]=1, ["LCR-5"]=2, ["CENT-2"]=1}

if not component.isAvailable("me_interface") then
    print("错误: 未检测到 ME 接口 (me_interface)！请用适配器紧贴硅岩子网的方块版 ME 接口。")
    return
end
local me = component.me_interface

local origW, origH = gpu.getResolution()
local maxW, maxH = gpu.maxResolution()
local W = math.min(maxW, 100)
local H = math.min(maxH, 30)
if W < 50 then W = maxW end
if H < 16 then H = maxH end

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
    white = 0xFFFFFF,
    healthy = 0x72E6BF,
    low = 0xFFD166,
    empty = 0xFF8383,
    highlight = 0x7DD3FC,
}

-- 排序规则（按 priority 升序）
local rules = {}
for i, r in ipairs(cfg.rules or {}) do
    r._idx = i
    -- 只迁移旧版默认顺序。硫酸也可能由 LCR-8/9 交付，钠粉才指向硫酸钠回收。
    if r.id == "LCR-14" and type(r.output) == "table" and #r.output == 2
        and r.output[1] == "Sulfuric Acid" and r.output[2] == "Sodium Dust" then
        r.output = {"Sodium Dust", "Sulfuric Acid"}
    end
    -- 旧配置直接按编号归组。不同实体机可显式指定不同的 machine。
    r._machine = r.machine or r.id:match("^([A-Z]+)%-") or r.id
    r._minBatch = math.max(1, math.min(r.maxBatch or 1, math.floor(r.minBatch or cfg.minBatch or 8)))
    r._wait = r.batchWaitSeconds or cfg.batchWaitSeconds or 4
    r._skips = 0
    if r.enable == nil then r.enable = true end
    table.insert(rules, r)
end
table.sort(rules, function(a, b)
    if (a.priority or 50) ~= (b.priority or 50) then
        return (a.priority or 50) < (b.priority or 50)
    end
    return a._idx < b._idx
end)

local state = {
    running = true,
    autoRun = false,
    tab = "overview", -- overview | rules | craftables | stock | levels
    buttons = {},
    logs = {},
    -- 实时缓存
    items = {},       -- [lower(label)] = totalSize
    fluids = {},      -- [lower(label)] = totalAmount
    rawItems = {},    -- sorted list for stock tab
    rawFluids = {},   -- sorted list for stock tab
    craftMap = {},    -- [lower(normLabel)] = { proxy=c, label=..., size=... }
    craftList = {},   -- sorted list for craftables tab
    activeJobs = {},  -- 包括 AE 仍在计算、尚未绑定 CPU 的请求
    ruleStatus = {},  -- [rule.id] = { code="RUN|READY|WAIT|MAX|NOPAT|OFF", detail="..." }
    cpuFree = 0,
    cpuTotal = 0,
    cpuMaxStorage = 0,
    lastScan = -math.huge,
    pending = 0,
    completed = 0,
    batches = {},
    normalTurns = {},
    rejected = 0,
    -- 滚动偏移
    ruleScroll = 0,
    craftScroll = 0,
    stockScroll = 0,
    levelScroll = 0,
    stockMode = "fluid", -- fluid | item
}

local function addLog(msg)
    table.insert(state.logs, 1, tostring(msg))
    if #state.logs > 30 then table.remove(state.logs) end
end

local function normLabel(s)
    s = tostring(s or ""):lower()
    -- 兼容 AE2FC 流体样板返回的 "Drop of xxx"
    s = s:gsub("^%s+", ""):gsub("^drop of%s+", ""):gsub("%s+$", "")
    return s
end

-- GTNH 2.9.0 客户端 GregTech_zh_CN.lang 和 txloader 的简体中文名称。
-- 只用于显示，库存键、样板选择及发单始终使用 AE 的原名。
local chineseLabels = {
    ["adamantine dust"] = "氧化精金粉",
    ["antimony dust"] = "锑粉",
    ["antimony pentafluoride"] = "五氟化锑",
    ["antimony pentafluoride solution"] = "五氟化锑溶液",
    ["barite dust"] = "重晶石粉",
    ["calcium dust"] = "钙粉",
    ["carbon dust"] = "碳粉",
    ["chrome dust"] = "铬粉",
    ["concentrated enriched-naquadah sludge dust"] = "浓缩富集硅岩矿泥粉",
    ["crushed ice"] = "碎冰",
    ["diluted sulfuric acid"] = "稀硫酸",
    ["enriched-naquadah oxide mixture dust"] = "氧化富集硅岩混合物粉",
    ["enriched-naquadah sulphate dust"] = "硫酸富集硅岩粉",
    ["enriched-naquadah-rich solution"] = "高纯富集硅岩溶液",
    ["ether"] = "乙醚",
    ["fluorine"] = "氟",
    ["fluorine-rich waste liquid"] = "富氟废液",
    ["fluoroantimonic acid"] = "氟锑酸",
    ["fluorspar dust"] = "氟石粉",
    ["gallium dust"] = "镓粉",
    ["gallium hydroxide dust"] = "氢氧化镓粉",
    ["hot enriched naquadah ingot"] = "热富集硅岩锭",
    ["hot naquadah ingot"] = "热硅岩锭",
    ["hot naquadria ingot"] = "热超能硅岩锭",
    ["hot titanium ingot"] = "热钛锭",
    ["hydrochloric acid"] = "氢氯酸",
    ["hydrofluoric acid"] = "氢氟酸",
    ["hydrogen"] = "氢",
    ["indium comb"] = "铟蜂窝",
    ["indium dust"] = "铟粉",
    ["indium phosphate dust"] = "磷酸铟粉",
    ["low quality naquadah emulsion"] = "低纯硅岩乳液",
    ["low quality naquadah solution"] = "低纯硅岩溶液",
    ["low quality naquadria phosphate dust"] = "低纯磷酸超能硅岩粉",
    ["low quality naquadria sulphate"] = "低纯硫酸超能硅岩",
    ["low quality naquadria sulphate dust"] = "低纯硫酸超能硅岩粉",
    ["magnesium dust"] = "镁粉",
    ["magnesium sulphate dust"] = "硫酸镁粉",
    ["naquadah dust"] = "硅岩粉",
    ["naquadah oxide mixture dust"] = "氧化硅岩混合物粉",
    ["naquadah-adamantium solution"] = "硅岩-精金溶液",
    ["naquadah-rich solution"] = "高纯硅岩溶液",
    ["naquadahine dust"] = "氧化硅岩粉",
    ["naquadria oxide mixture dust"] = "氧化超能硅岩混合物粉",
    ["naquadria sulphate dust"] = "硫酸超能硅岩粉",
    ["naquadria-rich solution"] = "高纯超能硅岩溶液",
    ["oxygen"] = "氧",
    ["p-507"] = "P-507",
    ["phenol"] = "苯酚",
    ["phosphate dust"] = "磷酸盐粉",
    ["phosphoric acid"] = "磷酸",
    ["quicklime dust"] = "生石灰粉",
    ["salt water"] = "盐水",
    ["sodium dust"] = "钠粉",
    ["sodium hydroxide dust"] = "氢氧化钠粉",
    ["sodium oxide dust"] = "氧化钠粉",
    ["sodium sulfate dust"] = "硫酸钠粉",
    ["sulfur dust"] = "硫粉",
    ["sulfuric acid"] = "硫酸",
    ["titanium trifluoride dust"] = "三氟化钛粉",
    ["tricalcium phosphate dust"] = "磷酸三钙粉",
    ["trinium dust"] = "三元金属粉",
    ["trinium sulphate dust"] = "硫酸三元粉",
    ["waste liquid"] = "废液",
    ["water"] = "水",
    ["zinc dust"] = "锌粉",
    ["zinc sulfate dust"] = "硫酸锌粉",
}

local function displayLabel(label)
    return chineseLabels[normLabel(label)] or label
end

-- update.lua 保留配置。仅替换旧版的原样标题，保留玩家改过的说明。
do
    local oldTitles = {
        ["高压釜: 硅岩富液 -> 氧化硅岩 + 回收P507"] = "高纯硅岩溶液 -> 氧化硅岩粉 + P-507",
        ["高压釜: 富集富液 -> 浓缩泥 + 回收P507"] = "高纯富集硅岩溶液 -> 浓缩富集硅岩矿泥粉 + P-507",
        ["大离心: 低质乳液 -> 低质液 + 回收锑粉/镓"] = "低纯硅岩乳液 -> 低纯硅岩溶液 + 锑粉 + 氢氧化镓粉",
        ["化反: 劣质硫酸超能硅岩 -> 低质液(去蒸馏回P507)"] = "低纯硫酸超能硅岩粉 -> 低纯硫酸超能硅岩（流体）",
        ["高炉: 三氟化钛还原 -> 热钛锭 + 回收HF"] = "三氟化钛粉 + 氢 -> 热钛锭 + 氢氟酸",
        ["化反(C24): 锑+乙醚+氟(+直连碎冰) -> 五氟化锑液"] = "C24 锑粉 + 乙醚 + 氟 + 碎冰 -> 五氟化锑溶液",
        ["化反(C1): 五氟化锑 + HF -> 氟锑酸"] = "C1 五氟化锑 + 氢氟酸 -> 氟锑酸",
        ["化反(C1): 氢 + 氟 -> 补充氢氟酸 HF"] = "C1 氢 + 氟 -> 氢氟酸",
        ["化反(C1): 钙 + 氧 -> 回收生石灰 (萤石闭环)"] = "C1 钙粉 + 氧 -> 生石灰粉",
        ["化反: 硫酸钠 + 氢 -> 回收钠粉 + 硫酸"] = "硫酸钠粉 + 氢 -> 钠粉 + 硫酸",
        ["化反(C1): 钠(+蓄水仓) -> 回收NaOH + 氢"] = "C1 钠粉 + 水 -> 氢氧化钠粉 + 氢",
        ["[可选-转粉] 化反: 氧化硅岩(NqO2) + 钠 -> 硅岩粉 + 氧化钠"] = "氧化硅岩粉 + 钠粉 -> 硅岩粉 + 氧化钠粉",
        ["[可选-烧锭] 高炉(5000K): 氧化硅岩(NqO2) + 碳 -> 热硅岩锭"] = "5000K 氧化硅岩粉 + 碳粉 -> 热硅岩锭",
        ["[默认禁用] 高炉(7500K): 硫酸富集硅岩 + 锌 -> 热富集硅岩锭"] = "7500K 硫酸富集硅岩粉 + 锌粉 -> 热富集硅岩锭",
        ["[待9100K线圈] 高炉: 硫酸超能硅岩 + 镁 -> 热超能硅岩锭"] = "9100K 硫酸超能硅岩粉 + 镁粉 -> 热超能硅岩锭",
        ["化反: 低质硅岩液 + P507 -> 硅岩精金液"] = "低纯硅岩溶液 + P-507 -> 硅岩-精金溶液",
        ["化反: 劣质磷酸超能硅岩 + 硫酸 -> 超能硅岩富液"] = "低纯磷酸超能硅岩粉 + 硫酸 -> 高纯超能硅岩溶液",
        ["化反: 含氟废液 + 生石灰 -> 废液 + 萤石"] = "富氟废液 + 生石灰粉 -> 氟石粉 + 废液",
        ["化反: 硫酸凯金 + 氢 -> 凯金粉 + 回收硫酸"] = "硫酸三元粉 + 氢 -> 三元金属粉 + 硫酸",
        ["化反: 硫酸锌 + 氢 -> 回收锌粉 + 硫酸"] = "硫酸锌粉 + 氢 -> 锌粉 + 硫酸",
        ["化反: 氢氧化镓 + 钠 -> 镓粉 + 回收NaOH"] = "氢氧化镓粉 + 钠粉 -> 镓粉 + 氢氧化钠粉",
        ["化反(C2-3倍铟): 磷酸铟 + 钙 + 铟蜂窝 -> 6铟粉 + 磷酸三钙"] = "C2 磷酸铟粉 + 钙粉 + 铟蜂窝 -> 6 铟粉 + 磷酸三钙粉",
        ["大离心: 磷酸三钙 -> 回收钙粉 + 磷酸根"] = "磷酸三钙粉 -> 钙粉 + 磷酸盐粉",
        ["入口1[高炉C1]: 硅岩土 + 氟锑酸 -> 低质硅岩乳液"] = "C1 氧化硅岩混合物粉 + 氟锑酸 -> 低纯硅岩乳液",
        ["入口2[化反]: 富集硅岩土 + P507 + 硫酸 -> 富集富液"] = "氧化富集硅岩混合物粉 + P-507 + 硫酸 -> 高纯富集硅岩溶液",
        ["入口3[双LuV仓大离心]: 超能硅岩土 + 磷酸 -> 劣质磷酸超能硅岩"] = "氧化超能硅岩混合物粉 + 磷酸 -> 低纯磷酸超能硅岩粉",
    }
    for _, r in ipairs(rules) do r.name = oldTitles[r.name] or r.name end
end

local function fmtNum(n)
    n = tonumber(n) or 0
    if n >= 1000000 then return string.format("%.1fM", n / 1000000) end
    if n >= 1000 then return string.format("%.1fK", n / 1000) end
    return tostring(math.floor(n))
end

local function fitText(str, maxCols)
    str = tostring(str or "")
    if maxCols <= 0 then return "" end
    if unicode.wlen(str) <= maxCols then return str end
    local out, cols = "", 0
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
-- AE 扫描与调度核心
-- =====================

local function getStock(kind, label)
    local key = normLabel(label)
    if kind == "fluid" then
        return state.fluids[key] or 0
    else
        return state.items[key] or 0
    end
end

-- 单步样板清单中的流体产量（L）。旧配置无需更新。按实际选中的产物匹配，
-- 避免把主产物的数量用于同一规则的副产物。
local fluidPerBatch = {
    ["low quality naquadah solution"] = 9000,
    ["low quality naquadria sulphate"] = 3500,
    ["antimony pentafluoride solution"] = 8000,
    ["fluoroantimonic acid"] = 1000,
    ["hydrofluoric acid"] = 1000,
    ["sulfuric acid"] = 1000,
    ["naquadah-adamantium solution"] = 30000,
    ["fluorine-rich waste liquid"] = 10000,
    ["naquadria-rich solution"] = 9000,
    ["waste liquid"] = 1000,
    ["low quality naquadah emulsion"] = 2000,
    ["enriched-naquadah-rich solution"] = 4000,
}

local function positive(value)
    local n = tonumber(value)
    if n and n > 0 then return n end
end

local function refreshCraftables()
    state.craftMap = {}
    state.craftList = {}
    local ok, list = pcall(me.getCraftables)
    if not ok or type(list) ~= "table" then return end
    for _, c in ipairs(list) do
        local getter = c.getStack or c.getItemStack
        local okS, st = false, nil
        if getter then
            okS, st = pcall(getter)
        end
        if okS and st and (st.label or st.name) then
            local lbl = st.label or st.name
            local key = normLabel(lbl)
            -- Lua 中 0 为真。OC 返回零数量仍可能有可用的 request 代理。
            local reported = positive(st.amount) or positive(st.size)
            local size = reported or fluidPerBatch[key]
            if not size and key == "sodium dust" then size = 2 end -- LCR-14 每批回收 2 钠
            local entry = {
                proxy = c,
                label = lbl,
                norm = key,
                size = size,
                reported = reported,
                isFluid = st.amount ~= nil or st.name == "ae2fc:fluid_drop" or fluidPerBatch[key] ~= nil,
            }
            -- 同名代理中优先选能读到实际产量的那个。
            if not state.craftMap[key] or reported then state.craftMap[key] = entry end
            table.insert(state.craftList, entry)
        end
    end
    table.sort(state.craftList, function(a, b) return a.label < b.label end)
end

local function refreshStock()
    -- 1. 物品库存
    state.items = {}
    state.rawItems = {}
    local okI, items = pcall(me.getItemsInNetwork)
    if okI and type(items) == "table" then
        for _, it in ipairs(items) do
            if it and it.label and (it.size or 0) > 0 then
                local k = normLabel(it.label)
                state.items[k] = (state.items[k] or 0) + it.size
                table.insert(state.rawItems, { label = it.label, amt = it.size })
            end
        end
        table.sort(state.rawItems, function(a, b) return a.amt > b.amt end)
    end

    -- 2. 流体库存
    state.fluids = {}
    state.rawFluids = {}
    local okF, fluids = pcall(me.getFluidsInNetwork)
    if okF and type(fluids) == "table" then
        for _, fl in ipairs(fluids) do
            if fl and (fl.amount or 0) > 0 then
                local lbl = fl.label or fl.name or "?"
                local k1 = normLabel(lbl)
                state.fluids[k1] = (state.fluids[k1] or 0) + fl.amount
                if fl.name then
                    local k2 = normLabel(fl.name)
                    if k2 ~= k1 then state.fluids[k2] = (state.fluids[k2] or 0) + fl.amount end
                end
                table.insert(state.rawFluids, { label = lbl, amt = fl.amount })
            end
        end
        table.sort(state.rawFluids, function(a, b) return a.amt > b.amt end)
    end

    -- 任一类库存读失败都不能用空表代替，否则 stopIf 会失效。
    state.stockValid = okI and type(items) == "table" and okF and type(fluids) == "table"
    return state.stockValid
end

local function readCpus()
    local ok, cpus = pcall(me.getCpus)
    state.cpuTotal, state.cpuFree, state.cpuMaxStorage = 0, 0, 0
    if not ok or type(cpus) ~= "table" then return nil end
    for _, cpu in ipairs(cpus) do
        if cpu.busy == nil and cpu.cpu and cpu.cpu.isBusy then
            local okB, b = pcall(cpu.cpu.isBusy)
            if okB then cpu.busy = b end
        end
        state.cpuTotal = state.cpuTotal + 1
        if cpu.busy == false then
            state.cpuFree = state.cpuFree + 1
            state.cpuMaxStorage = math.max(state.cpuMaxStorage, cpu.storage or 0)
        end
    end
    return cpus
end

-- 重启或有人手动下单时，本地没有对应的 job。没有合成监控器时
-- finalOutput 会返回 nil，尚未投料的产物则只在 pendingItems 中。
local function scanBusyOutputs(cpus, outputs)
    local function mark(stack)
        if type(stack) == "table" and (stack.label or stack.name) then
            outputs[normLabel(stack.label or stack.name)] = true
            return true
        end
    end
    for _, c in ipairs(cpus) do
        if c.busy ~= false then
            local cpu, seen = c.cpu, false
            if not cpu then return false end
            for _, method in ipairs({"activeItems", "pendingItems"}) do
                if cpu[method] then
                    local ok, stacks = pcall(cpu[method])
                    if ok and type(stacks) == "table" then
                        for _, st in pairs(stacks) do
                            if mark(st) then seen = true end
                        end
                    end
                end
            end
            if cpu.finalOutput then
                local ok, st = pcall(cpu.finalOutput)
                if ok and mark(st) then seen = true end
            end
            if not seen then return false end
        end
    end
    return true
end

local function retry(rule, reason, batches)
    local now = computer.uptime()
    local delay = 10
    if batches then
        state.rejected = state.rejected + 1
        if batches > 1 then
            -- AE 的拒单原因并不区分缺料与容量不足。先减半，成功后再试探恢复。
            rule._capBatch = math.floor(batches / 2)
            -- 首次拒单在下一次成功后试探回升；同一批量反复被拒才延缓试探。
            rule._probeAt = now + (rule._lastRejected == batches and 30 or 0)
            rule._lastRejected = batches
            delay = 1
        end
    end
    rule._retryAt, rule._reason = now + delay, tostring(reason or "AE拒单")
    addLog(string.format("[%s] %s，%ds 后重试", rule.id, rule._reason, delay))
end

local function completed(info)
    local r, n = info.rule, info.batches
    local now = computer.uptime()
    local elapsed = math.max(0.05, now - info.started)
    state.completed = state.completed + 1
    state.batches[r.id] = (state.batches[r.id] or 0) + n
    -- 只从达到目标的订单学习。排队、缺料或补尾单不能把正常批量压到 1。
    if targetSeconds > 0 and n >= (r._pace or r._minBatch) then
        local estimate = math.floor(n * targetSeconds / elapsed + 0.5)
        r._pace = math.max(r._minBatch, math.min(r.maxBatch or 1, n * 2, estimate))
    end
    if r._lastRejected and n >= r._lastRejected then r._lastRejected = nil end
    if r._capBatch and n >= r._capBatch and now >= r._probeAt then
        r._capBatch = math.min(r.maxBatch or 1, n * 2)
        if r._capBatch >= (r.maxBatch or 1) then r._capBatch = nil end
    end
    addLog(string.format("[%s] 完成 x%d，%.1fs", r.id, n, elapsed))
end

local function pollJob(info)
    local job, rule = info.job, info.rule
    local ok, done, detail = pcall(job.isDone)
    if not ok or done == nil then return false end
    if done then
        state.activeJobs[rule.id] = nil
        completed(info)
        return true
    end
    if detail == "computing" then return true end

    local okC, canceled, reason = pcall(job.isCanceled)
    if not okC or canceled == nil then return false end
    if canceled then
        state.activeJobs[rule.id] = nil
        local known, failed, why = pcall(job.hasFailed)
        if known and failed then
            retry(rule, why or reason, info.batches)
        else
            retry(rule, reason or "任务取消")
        end
    elseif info.pending and reason ~= "computing" then
        -- 部分 OC 版本不返回第二个值；仅在过渡期再确认一次。
        if job.isComputing then
            local okP, computing = pcall(job.isComputing)
            if not okP or computing == nil then return false end
            info.pending = computing
        else
            info.pending = false
        end
    end
    return true
end

local function findCraftable(outputSpec)
    if type(outputSpec) == "table" then
        local unknown
        for _, name in ipairs(outputSpec) do
            local c = state.craftMap[normLabel(name)]
            if c and c.size then return c end
            unknown = unknown or c
        end
        return unknown
    end
    return state.craftMap[normLabel(outputSpec)]
end

local function outputDisplay(outputSpec)
    if type(outputSpec) == "table" then return tostring(outputSpec[1] or "") end
    return tostring(outputSpec or "")
end

local function outputBusy(spec, outputs)
    if type(spec) ~= "table" then return outputs[normLabel(spec)] end
    for _, name in ipairs(spec) do
        if outputs[normLabel(name)] then return true end
    end
    return false
end

-- 本轮新订单和上轮仍在计算的订单共享一份预留表。已接单的原料由 AE 扣除。
local function inputKey(input)
    return (input.type or "item") .. ":" .. normLabel(input.label)
end

local function reserveInputs(held, info)
    for _, input in ipairs(info.rule.inputs or {}) do
        local key = inputKey(input)
        held[key] = (held[key] or 0) + info.batches * (input.perBatch or 1)
    end
end

local function availableBatches(rule, craft, held)
    local batches = rule.maxBatch or 1
    local goal = math.min(rule._minBatch, rule._capBatch or math.huge)
    local limit
    if targetSeconds > 0 then
        local pace = rule._pace or rule._minBatch
        -- 活化一次出 140 硫酸钠，AUTO-2 一单 8 批可供活化 4 次。
        -- 这条 LV 快配方的等待时间主要来自排队。积料时一次可收 4 轮，
        -- 仍按原门槛凑批，受 maxBatch、拒单降批及本轮氢气余额约束。
        if rule.id == "LCR-14" and craft.norm == "sodium dust"
            and getStock("item", "Sodium Sulfate Dust") >= 140 then
            pace = math.max(pace, 80)
        end
        batches = math.min(batches, pace)
    end
    if rule._capBatch and rule._capBatch < batches then
        batches, limit = rule._capBatch, "AE降批"
    end
    local stop = rule.stopIf
    if stop then
        local room = (stop.max or 0) - getStock(stop.type, stop.label)
        if room <= 0 then return 0, "MAX", "达上限 " .. fmtNum(stop.max) end
        -- 接近满仓时等消耗出一单的空间，避免每用掉一批就补一批。
        local yield = stop.perBatch or (normLabel(stop.label) == craft.norm and craft.size)
        if yield and yield > 0 then
            local fit = math.ceil(room / yield)
            local refill = math.min(goal, math.max(1, math.floor(stop.max / (2 * yield))))
            if fit < refill then return 0, "MAX", "水位高，等可补 x" .. refill end
            if fit < batches then batches, limit = fit, "水位" end
        end
    end
    for _, input in ipairs(rule.inputs or {}) do
        local usable = getStock(input.type, input.label) - (held[inputKey(input)] or 0) - (input.reserve or 0)
        local need = input.perBatch or 1
        if usable < need then
            return 0, "WAIT", string.format("缺 %s (%s/%s)", displayLabel(input.label), fmtNum(math.max(0, usable)), fmtNum(need))
        end
        local count = math.floor(usable / need)
        if count < batches then batches, limit = count, displayLabel(input.label) end
    end
    -- 小量连续进料时短暂等料。不占用 CPU 和原料，截止时间不随每次补料顺延。
    if state.autoRun and batches < goal and rule._wait > 0 then
        local now = computer.uptime()
        rule._fillUntil = rule._fillUntil or (now + rule._wait)
        if now < rule._fillUntil then
            return 0, "FILL", string.format("%d/%d 剩%.1fs %s", batches, goal,
                rule._fillUntil - now, limit or "")
        end
    else
        rule._fillUntil = nil
    end
    return batches, nil, limit
end

local function status(rule, code, detail)
    state.ruleStatus[rule.id] = {code = code, detail = detail}
    if code ~= "READY" and code ~= "FILL" then
        rule._skips, rule._fillUntil = 0, nil
    end
end

local function submit(rule, craft, batches, note)
    local amount = craft.size * batches
    local ok, job, reason = pcall(craft.proxy.request, amount)
    if not ok or not job then
        retry(rule, (ok and reason or job) or "request 调用失败")
        status(rule, "FAIL", rule._reason)
        return nil
    end
    local info = {job = job, rule = rule, batches = batches, started = computer.uptime(),
                  output = craft.norm, pending = true, note = note}
    state.activeJobs[rule.id] = info
    local machine = rule._machine
    state.normalTurns[machine] = inletTurns[rule.id] or math.max(0, (state.normalTurns[machine] or 0) - 1)
    status(rule, "RUN", "计算中 x" .. batches .. note)
    addLog(string.format("[%s] 提交 x%d%s (量:%s) %s", rule.id, batches, note, fmtNum(amount), rule.name))
    return info
end

local function evaluateAndSchedule(periodic)
    -- 满载时先看廉价的 CPU 总表。有空位立刻补单，否则只按屏幕周期做完整检查。
    if periodic and state.pending == 0 and state.cpuFree <= keepFree
        and computer.uptime() - state.lastScan < uiInterval then
        if readCpus() and state.cpuFree <= keepFree then return end
    end
    local healthy = true
    for _, r in ipairs(rules) do
        local info = state.activeJobs[r.id]
        if info and not pollJob(info) then healthy = false end
    end
    -- 任务状态查询会跨游戏 tick。按更新后的 CPU 和库存快照派单。
    local cpus = readCpus()
    state.lastScan = computer.uptime()
    local held, occupied, outputs = {}, {}, {}
    local running = 0
    state.pending = 0
    for _, info in pairs(state.activeJobs) do
        occupied[info.rule._machine] = true
        outputs[info.output] = true
        if info.pending then
            state.pending = state.pending + 1
            reserveInputs(held, info)
        else
            running = running + 1
        end
    end

    local free = state.cpuFree - keepFree - state.pending
    local problem
    if not healthy then
        problem = "任务读取失败"
    elseif not cpus then
        problem = "CPU读取失败"
    elseif state.cpuTotal - state.cpuFree > running then
        if not scanBusyOutputs(cpus, outputs) then problem = "CPU产物未知" end
    end
    if not refreshStock() then problem = "库存读取失败" end
    if problem then free = 0 end
    state.problem = problem

    -- 机器占用决定优先顺序；同产物和同一条规则始终不能重复提交。
    local queue = {}
    for _, r in ipairs(rules) do
        local info = state.activeJobs[r.id]
        local craft = findCraftable(r.output)
        local busy = outputBusy(r.output, outputs)
        if busy then occupied[r._machine] = true end
        if info then
            status(r, "RUN", string.format("%s x%d 已过%ds", info.pending and "计算中" or "合成中",
                info.batches, math.floor(state.lastScan - info.started)) .. info.note)
        elseif not r.enable then
            status(r, "OFF", "已禁用")
        elseif not craft then
            status(r, "NOPAT", "缺样板: " .. displayLabel(outputDisplay(r.output)))
        elseif not craft.size then
            status(r, "NOQTY", "已找到，单批产量未知: " .. displayLabel(craft.label))
        elseif busy then
            status(r, "RUN", "AE已有任务")
        elseif r._retryAt and state.lastScan < r._retryAt then
            status(r, "FAIL", r._reason)
        else
            -- 正常轮次仍允许入口接单，不让没有其他任务的机器空等。
            local stop = r.stopIf
            local urgent = inletTurns[r.id] and stop and (state.normalTurns[r._machine] or 0) == 0
                and getStock(stop.type, stop.label) < (stop.max or 0) * inletLow
            queue[#queue+1] = {rule = r, craft = craft, urgent = urgent or false,
                priority = (r.priority or 50) - 10 * r._skips}
        end
    end
    -- 按实际让出的同机订单数提升优先级，轮询次数不影响排序。
    table.sort(queue, function(a, b)
        if a.urgent ~= b.urgent then return a.urgent end
        if a.priority ~= b.priority then return a.priority < b.priority end
        return a.rule._idx < b.rule._idx
    end)
    local dispatched, deferred = {}, {}
    local function consider(entry, queued)
        local r, craft = entry.rule, entry.craft
        local n, code, detail = availableBatches(r, craft, held)
        if n <= 0 then
            status(r, code, detail)
        elseif outputBusy(r.output, outputs) then
            status(r, "RUN", "同产物已有任务")
        elseif not state.autoRun or free <= 0 or (queued and not queueSameMachine) then
            local why = state.autoRun and "等CPU" or "就绪"
            if queued and not queueSameMachine then why = "等 " .. r._machine .. " 空闲" end
            status(r, "READY", problem or (why .. " x" .. n))
            r._skips = r._skips + (dispatched[r._machine] or 0)
        else
            local note = entry.urgent and " 入口优先" or ""
            if queued then note = note .. " 同机预派" end
            if detail then note = note .. " 限:" .. detail end
            local info = submit(r, craft, n, note)
            if info then
                reserveInputs(held, info)
                occupied[r._machine] = true
                dispatched[r._machine] = (dispatched[r._machine] or 0) + 1
                outputs[craft.norm] = true
                state.pending = state.pending + 1
                free = free - 1
            end
        end
    end
    -- 先给每台有料的机器派一单，再用剩余 CPU 为已隔离的不同配方提前投料。
    -- 第二轮使用第一轮扣减后的原料和 CPU 余额。
    for _, entry in ipairs(queue) do
        if occupied[entry.rule._machine] then
            deferred[#deferred+1] = entry
        else
            consider(entry, false)
        end
    end
    for _, entry in ipairs(deferred) do consider(entry, true) end
    state.inputHeld = held -- 总览只读本轮预留，避免把计算中的用料算入下一单。
end

-- =====================
-- 界面绘制
-- =====================

local SIDE_W = 18
local MAIN_X = SIDE_W + 2
local MAIN_W = W - MAIN_X
local roomy = H >= 28

-- 总览各字段占用固定列。只写有变化的字段，补空格覆盖上次较长的值。
local painted = {}
local function field(x, y, width, value, fg, bg)
    if y > H or width < 1 then return end
    local key = y * W + x
    local old = painted[key]
    if old and old.value == value and old.fg == fg and old.bg == bg then return end
    painted[key] = {value=value, fg=fg, bg=bg}
    local shown = fitText(value, width)
    drawText(x, y, shown .. string.rep(" ", width - unicode.wlen(shown)), fg, bg)
end

local function drawCpu()
    local cpu = string.format("CPU 空%d/%d 计算%d", math.max(0, state.cpuFree - state.pending),
        state.cpuTotal, state.pending)
    if W >= 95 then
        cpu = cpu .. "   样板 " .. #state.craftList
        if state.cpuMaxStorage > 0 then cpu = cpu .. "   最大 " .. fmtNum(state.cpuMaxStorage) end
    end
    field(46, 2, W - 56, cpu, C.text, C.header)
end

local function drawHeader()
    fillRect(1, 1, W, 3, C.header, C.white)
    drawText(3, 2, "GTNH  /  硅岩三线中控", C.white, C.header)
    local stText = state.autoRun and "  调度运行中  " or "  调度已暂停  "
    local stBg = state.autoRun and C.green or C.red
    drawText(27, 2, stText, C.white, stBg)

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

    sideBtn("▶ 启动调度", state.autoRun and C.dim or C.green, function()
        state.startedAt = state.startedAt or computer.uptime()
        state.autoRun = true
        addLog("已启动硅岩线自动调度！")
        evaluateAndSchedule()
    end)
    sideBtn("■ 暂停调度", state.autoRun and C.red or C.dim, function()
        state.autoRun = false
        addLog("已暂停新下单（正在跑的AE任务会自动完成）")
    end)
    if H >= 28 then y = y + 1 end
    sideBtn("水位与总览", state.tab == "overview" and C.btnActive or C.btnBg, function()
        state.tab = "overview"
    end)
    sideBtn("配方规则", state.tab == "rules" and C.btnActive or C.btnBg, function()
        state.tab = "rules"
    end)
    sideBtn("扫样板诊断", state.tab == "craftables" and C.btnActive or C.btnBg, function()
        state.tab = "craftables"
        refreshCraftables()
    end)
    sideBtn("子网库存", state.tab == "stock" and C.btnActive or C.btnBg, function()
        state.tab = "stock"
    end)
    sideBtn("↻ 刷新样板", C.cyan, function()
        for _, r in ipairs(rules) do
            r._capBatch, r._retryAt, r._pace = nil, nil, nil
            r._lastRejected, r._fillUntil = nil, nil
        end
        refreshCraftables()
        evaluateAndSchedule()
        addLog("已重扫 AE 样板(" .. #state.craftList .. "张)并重置批量上限")
    end)
    if y + btnH - 1 <= H then
        sideBtn("水位明细", state.tab == "levels" and C.btnActive or C.btnBg, function()
            state.tab = "levels"
        end)
    end
end

-- 水位只作显示。把启用的每条用料规则各备一单，公共保底取最大值，只加一次。
local levels, byKey, byId = {}, {}, {}
local function addLevel(label, kind, low, name)
    local key = (kind or "fluid") .. ":" .. normLabel(label)
    local m = byKey[key]
    if not m then
        m = {name=name or displayLabel(label), label=label, type=kind or "fluid", key=key}
        levels[#levels+1], byKey[key] = m, m
    end
    m.low = low or 0
end
addLevel("Fluoroantimonic Acid")
addLevel("P-507")
addLevel("Sodium Hydroxide Dust", "item")
addLevel("Antimony Pentafluoride")
addLevel("Sulfuric Acid")
addLevel("Sodium Dust", "item")
addLevel("Hydrofluoric Acid")
addLevel("Phosphoric Acid")
addLevel("Quicklime Dust", "item")
addLevel("Antimony Dust", "item")
addLevel("Fluorine")
addLevel("Calcium Dust", "item")
addLevel("Ether")
addLevel("Hydrogen")
addLevel("Oxygen")
local overviewCount = #levels
addLevel("Enriched-Naquadah Sulphate Dust", "item")
addLevel("Zinc Dust", "item")
for _, m in ipairs(cfg.monitors or {}) do
    local name = m.name == "硅岩土" and displayLabel(m.label) or m.name
    addLevel(m.label, m.type or "item", m.low, name)
end
local function updateReferences()
    for _, m in ipairs(levels) do m.need, m.reserve = 0, 0 end
    for _, r in ipairs(rules) do
        byId[r.id] = r
        if r.enable then
            for _, input in ipairs(r.inputs or {}) do
                local m = byKey[inputKey(input)]
                if m then
                    m.need = m.need + (input.perBatch or 1) * r._minBatch
                    m.reserve = math.max(m.reserve, input.reserve or 0)
                end
            end
        end
    end
    for _, m in ipairs(levels) do m.ref = math.max(m.low, m.need + m.reserve) end
end
updateReferences()

local function pad(s, width, right)
    local text = fitText(s, width)
    local space = string.rep(" ", width - unicode.wlen(text))
    return right and space .. text or text .. space
end

local function short(n)
    if n == nil then return "--" end
    if n < 1000 or (n < 10000 and n%100 ~= 0) then return tostring(math.floor(n)) end
    -- 向下取一位小数，避免把 29999 / 30000 显示成已达标。
    local scale, unit = 1000, "K"
    if n >= 1e9 then scale, unit = 1e9, "G"
    elseif n >= 1e6 then scale, unit = 1e6, "M" end
    local tenth = math.floor(n*10/scale)
    return math.floor(tenth/10) .. (tenth%10 == 0 and "" or "." .. (tenth%10)) .. unit
end

local function reading(m)
    if not state.stockValid then return nil, C.muted, "?" end
    local qty = getStock(m.type, m.label)
    if m.ref == 0 then return qty, C.text, " " end
    if qty == 0 then return qty, C.empty, "!" end
    if qty < m.ref then return qty, C.low, "-" end
    return qty, C.healthy, " "
end

local function drawLevelsTab()
    drawText(MAIN_X, 5, "原料水位   参考量取备料量与配置低线的较大值", C.white, C.bg, MAIN_W)
    local function row(y, name, qty, ref, gap, low, color, bg)
        local width = math.floor((MAIN_W - 16) / 4)
        local line = pad(name, MAIN_W - 4*width) .. pad(qty, width, true) .. pad(ref, width, true)
            .. pad(gap, width, true) .. pad(low, width, true)
        drawText(MAIN_X, y, line, color, bg)
    end
    row(6, "原料 / 单位", "库存", "参考量", "缺口", "配置低线", C.highlight, C.border)
    local visible = H - 10
    local maxScroll = math.max(0, #levels - visible)
    state.levelScroll = math.min(maxScroll, state.levelScroll)
    for i = 1, math.min(visible, #levels - state.levelScroll) do
        local m = levels[i + state.levelScroll]
        local qty, color = reading(m)
        row(6+i, m.name .. (m.type == "fluid" and " L" or ""), qty or "--", m.ref,
            qty and math.max(0, m.ref - qty) or "--", m.low, color, i%2 == 0 and C.panel or C.bg)
    end
    addButton(MAIN_X, H-2, 10, 1, "上滚", C.btnBg, C.white, function()
        state.levelScroll = math.max(0, state.levelScroll - 5)
    end)
    addButton(MAIN_X+11, H-2, 10, 1, "下滚", C.btnBg, C.white, function()
        state.levelScroll = math.min(maxScroll, state.levelScroll + 5)
    end)
    drawText(MAIN_X+23, H-2, "每条启用配方按起始批量备一单", C.muted, C.bg, MAIN_W-23)
end

local inlets = {{"普通","EBF-1"}, {"富集","LCR-5"}, {"超能","CENT-2"}}
local groups = {
    {"化反","LCR", "低纯液","Low Quality Naquadah Solution", "富氟废液","Fluorine-Rich Waste Liquid"},
    {"高炉","EBF", "硫酸盐","Enriched-Naquadah Sulphate Dust", "锌粉","Zinc Dust", "item","item"},
    {"高压釜","AUTO", "高纯液","Naquadah-Rich Solution", "富集液","Enriched-Naquadah-Rich Solution"},
    {"离心","CENT", "乳液","Low Quality Naquadah Emulsion", "磷酸三钙","Tricalcium Phosphate Dust", "fluid","item"},
}
local gateNames = {NOPAT="缺样板", NOQTY="核对产量", OFF="已停用", MAX="水位高",
    RUN="AE已有任务", FAIL="等待重试", FILL="凑批", READY="就绪", WAIT="等料"}

-- 仅按用料估算下一单的可投批数。不要在绘制时调用会推进凑批计时的 availableBatches。
local function capacity(r)
    if not r or not state.stockValid then return nil end
    local count, first, missing
    for i, input in ipairs(r.inputs or {}) do
        local key = inputKey(input)
        local usable = getStock(input.type, input.label) - (state.inputHeld[key] or 0) - (input.reserve or 0)
        local n = math.max(0, math.floor(usable / (input.perBatch or 1)))
        if i == 1 then first = n end
        if n == 0 and not missing then
            missing = (i == 1 and inletTurns[r.id]) and "混合物粉" or displayLabel(input.label)
        end
        count = math.min(count or n, n)
    end
    return count, first, missing
end

local function gate(id, missing)
    local job, st = state.activeJobs[id], state.ruleStatus[id]
    if not st then return "未配置", C.muted end
    if job then return (job.pending and "计算 " or "在途 ") .. "x" .. job.batches, C.highlight end
    local code = st.code
    if not state.stockValid and (code == "WAIT" or code == "READY") then return "库存未知", C.muted end
    if code == "WAIT" and missing then return "缺" .. missing, C.low end
    if code == "READY" then return state.autoRun and "待派" or "就绪", C.healthy end
    if code == "FILL" then return "凑批 " .. (st.detail:match("^%d+/%d+") or ""), C.low end
    local warn = code == "NOPAT" or code == "NOQTY" or code == "FAIL"
    return gateNames[code] or code, warn and C.empty or C.muted
end

local function drawOverviewTab()
    local now = computer.uptime()
    local elapsed = state.startedAt and (now - state.startedAt) or 0
    local stats, missing, unknown = {}, 0, 0
    for _, g in ipairs(groups) do stats[g[2]] = {jobs=0, ready=0} end
    for _, r in ipairs(rules) do
        local st, job = state.ruleStatus[r.id], state.activeJobs[r.id]
        local group = stats[r.id:match("^([A-Z]+)%-")]
        if st.code == "NOPAT" then missing = missing + 1 end
        if st.code == "NOQTY" then unknown = unknown + 1 end
        if group then
            if st.code == "READY" then group.ready = group.ready + 1 end
            if job then
                group.jobs = group.jobs + 1
                if not group.oldest or job.started < group.oldest.started then group.oldest = job end
            end
        end
    end
    local function line(y, text, fg, bg)
        field(MAIN_X, y, MAIN_W, text, fg or C.highlight, bg or C.border)
    end
    local function qty(kind, label)
        if state.stockValid then return getStock(kind, label) end
    end
    local top = roomy and 5 or 4
    local summary = string.format(" %.1f 分钟   完成 %d 单   拒单 %d   缺板 %d   核量 %d",
        elapsed / 60, state.completed, state.rejected, missing, unknown)
    line(top, state.problem and (" 暂停下单    " .. state.problem) or summary,
        state.problem and C.empty or (missing+unknown > 0 and C.low or C.white), C.bg)
    line(top+1, " 关键水位    库存 / 参考量     ! 耗尽    - 偏低    L 流体")
    local cw = math.floor((MAIN_W+1) / 3)
    for i = 1, overviewCount do
        local m = levels[i]
        local col, row = (i-1)%3, math.floor((i-1)/3)
        local width = col == 2 and MAIN_W-2*cw or cw-1
        local amount, color, mark = reading(m)
        local label = mark .. m.name
        local unit = m.type == "fluid" and "L" or ""
        local room = width - unicode.wlen(label)
        local value = short(amount) .. unit
        local pair = short(amount) .. "/" .. short(m.ref) .. unit
        if amount and m.ref > 0 and #pair < room then value = pair end
        field(MAIN_X + col*cw, top+2+row, width, label .. pad(value, room, true), color, C.panel)
    end

    local inletY = top + (roomy and 8 or 7)
    local extra = math.floor((MAIN_W - 60) / 5)
    local function inlet(y, name, raw, count, done, buffer, statusText, color)
        local bg = y == inletY and C.border or (y%2 == 0 and C.panel or C.bg)
        local left = pad(" " .. name, 6+extra) .. pad(raw, 7+extra, true)
            .. pad(count, 8+extra, true) .. pad(done, 8+extra, true) .. pad(buffer, 15+extra, true)
        local width = unicode.wlen(left)
        field(MAIN_X, y, width, left, y == inletY and C.highlight or C.text, bg)
        field(MAIN_X+width, y, MAIN_W-width, "   " .. statusText, color, bg)
    end
    inlet(inletY, "入口", "混合物", "可投批", "已完批", "产物/上限", "状态", C.highlight)
    for i, entry in ipairs(inlets) do
        local id = entry[2]
        local r = byId[id]
        local raw = r and r.inputs and r.inputs[1]
        local stop = r and r.stopIf
        local count, _, lack = capacity(r)
        local buffer = stop and short(qty(stop.type, stop.label)) .. "/" .. short(stop.max)
            .. (stop.type == "fluid" and "L" or "") or "--"
        inlet(inletY+i, entry[1], short(raw and qty(raw.type, raw.label)), short(count),
            short(state.batches[id] or 0), buffer, gate(id, lack))
    end

    local machineY = inletY + (roomy and 5 or 4)
    local margin = math.floor(extra / 2)
    local firstColumn = math.floor((MAIN_W - 30 - 4*margin)/2)
    local function machine(y, name, jobs, ready, oldest, a, b)
        local left = pad(" " .. name, 7+margin) .. pad(jobs, 5+margin, true) .. pad(ready, 5+margin, true)
            .. " " .. pad(oldest, 12+margin)
        local width = unicode.wlen(left)
        local bg = y == machineY and C.border or (y%2 == 0 and C.panel or C.bg)
        local fg = y == machineY and C.highlight or C.text
        field(MAIN_X, y, width, left, fg, bg)
        field(MAIN_X+width, y, MAIN_W-width, pad(a, firstColumn) .. b, fg, bg)
    end
    machine(machineY, "AE订单", "在途", "待派", "最久未完", "中间料", "配套库存")
    for i, g in ipairs(groups) do
        local group = stats[g[2]]
        local j = group.oldest
        local age = j and math.floor(now-j.started) or 0
        local oldest = j and (j.rule.id .. " " .. (age < 1000 and age .. "s" or math.floor(age/60) .. "m")) or "--"
        local function stock(abbr, label, kind, space)
            local value = short(qty(kind or "fluid", label)) .. (kind == "item" and "" or "L")
            local name = displayLabel(label)
            if unicode.wlen(name) + 1 + #value > space then name = abbr end
            return name .. " " .. value
        end
        machine(machineY+i, g[1], group.jobs, group.ready, oldest,
            stock(g[3],g[4],g[7],firstColumn-1), stock(g[5],g[6],g[8],firstColumn))
    end
    local burn, powder, lack = capacity(byId["EBF-4"])
    local tag, color = gate("EBF-4", lack)
    local burnY = machineY + 5
    local gap = W >= 95 and "    " or "  "
    local detail = (W >= 95 and " EBF-4 热富集硅岩锭" or " EBF-4 富集锭") .. gap .. "粉够 " .. short(powder) .. gap .. "可烧 " .. short(burn)
        .. gap .. "已烧 " .. short(state.batches["EBF-4"] or 0)
    field(MAIN_X, burnY, MAIN_W-13, detail, C.white, C.header)
    field(MAIN_X+MAIN_W-13, burnY, 13, tag, color, C.header)

    -- 回收订单可能经旧样板请求硫酸。显示实际请求目标，便于对照硫酸钠库存。
    local recovery = byId["LCR-14"]
    local job = state.activeJobs["LCR-14"]
    local craft = recovery and findCraftable(recovery.output)
    local product = job and job.output or (craft and craft.norm)
    local target = product == "sodium dust" and "钠粉" or (product == "sulfuric acid" and "硫酸" or "--")
    local stock = qty("item", "Sodium Sulfate Dust")
    local available, _, need = capacity(recovery)
    local statusText, statusColor = gate("LCR-14", need)
    if stock == 0 and recovery and state.ruleStatus["LCR-14"].code == "WAIT" then
        statusText, statusColor = "已清空", C.healthy
    end
    local recoveryText = " LCR-14 硫酸钠粉 " .. short(stock)
        .. (W >= 95 and gap .. "可做 " .. short(available) .. "批" or "")
        .. gap .. "已完 " .. short(state.batches["LCR-14"] or 0) .. "批" .. gap .. "请求" .. target
    field(MAIN_X, burnY+1, MAIN_W-13, recoveryText, target == "硫酸" and C.low or C.white, C.header)
    field(MAIN_X+MAIN_W-13, burnY+1, 13, statusText, statusColor, C.header)

    local logY = burnY + 2
    line(logY, " 最近调度")
    for i = 1, H-logY do
        line(logY+i, state.logs[i] and (" " .. state.logs[i]) or "", i == 1 and C.text or C.muted, C.bg)
    end
end

local function drawRulesTab()
    drawText(MAIN_X, 5, "配方调度表 (支持滚轮，点击任意规则切换启用/禁用)", C.white, C.bg)

    local visible = math.max(1, H - 10)
    local maxScroll = math.max(0, #rules - visible)
    if state.ruleScroll > maxScroll then state.ruleScroll = maxScroll end
    if state.ruleScroll < 0 then state.ruleScroll = 0 end

    local badgeColors = {
        RUN = C.accent,
        FILL = C.purple,
        READY = C.green,
        WAIT = C.btnBg,
        MAX = C.cyan,
        NOPAT = C.red,
        NOQTY = C.yellow,
        FAIL = C.yellow,
        OFF = C.dim,
    }
    local badgeLabels = {
        RUN = "运行",
        FILL = "凑批",
        READY = "就绪",
        WAIT = "等料",
        MAX = "满仓",
        NOPAT = "缺板",
        NOQTY = "核量",
        FAIL = "被拒",
        OFF = "停用",
    }

    local y = 7
    for i = state.ruleScroll + 1, math.min(#rules, state.ruleScroll + visible) do
        local r = rules[i]
        local st = state.ruleStatus[r.id] or { code = "WAIT", detail = "" }
        local bg = badgeColors[st.code] or C.btnBg
        local tag = badgeLabels[st.code] or st.code
        local line = string.format("[%s] %s %s | %s", tag, r.id, st.detail, r.name)
        addButton(MAIN_X, y, MAIN_W - 1, 1, line, bg, C.white, function()
            r.enable = not r.enable
            updateReferences()
            addLog(string.format("规则 [%s] 已%s", r.id, r.enable and "启用" or "禁用"))
            evaluateAndSchedule()
        end, true)
        y = y + 1
    end

    addButton(MAIN_X, H - 2, 10, 1, "▲ 上滚", C.btnBg, C.white, function()
        state.ruleScroll = math.max(0, state.ruleScroll - 5)
    end)
    addButton(MAIN_X + 11, H - 2, 10, 1, "▼ 下滚", C.btnBg, C.white, function()
        state.ruleScroll = math.min(maxScroll, state.ruleScroll + 5)
    end)
    drawText(MAIN_X + 23, H - 2, string.format("共 %d 条规则 (显示 %d-%d)", #rules, state.ruleScroll + 1, math.min(#rules, state.ruleScroll + visible)), C.muted, C.bg)
end

-- 诊断时可以切换回 AE 原名，保留流体的 Drop of 前缀及自定义名称。
local function labelButton()
    addButton(W-13, H-2, 13, 1, state.rawLabels and "中文名" or "AE 原名", C.btnBg, C.white, function()
        state.rawLabels = not state.rawLabels
    end)
end

local function listLabel(label, width)
    if state.rawLabels then return pad(label, width) end
    local name = displayLabel(label)
    if name ~= label and unicode.wlen(name) + 2 + unicode.wlen(label) <= width then
        name = name .. "  " .. label
    end
    return pad(name, width)
end

local function drawCraftablesTab()
    drawText(MAIN_X, 5, "子网 AE 样板   可切换原名核对缺板", C.white, C.bg, MAIN_W - 15)
    addButton(W - 14, 4, 13, 3, "↻ 重扫样板", C.accent, C.white, function()
        refreshCraftables()
    end)

    local list = state.craftList
    local visible = math.max(1, H - 11)
    local maxScroll = math.max(0, #list - visible)
    if state.craftScroll > maxScroll then state.craftScroll = maxScroll end
    if state.craftScroll < 0 then state.craftScroll = 0 end

    if #list == 0 then
        drawText(MAIN_X, 9, "未检测到任何 AE 样板！请把单步样板放入共享机的双接口/样板输入总成。", C.yellow, C.bg, MAIN_W)
    else
        local y = 8
        for i = state.craftScroll + 1, math.min(#list, state.craftScroll + visible) do
            local c = list[i]
            local kind = c.isFluid and "[流体]" or "[物品]"
            local qty = c.size and fmtNum(c.size) or "未知"
            if c.size and not c.reported then qty = qty .. " 按配方" end
            local amount = (state.rawLabels and "  " or "  单批 ") .. qty
            local txt = kind .. " " .. listLabel(c.label, MAIN_W-7-unicode.wlen(amount)) .. amount
            drawText(MAIN_X, y, txt, c.isFluid and C.cyan or C.text, C.bg, MAIN_W)
            y = y + 1
        end
    end

    addButton(MAIN_X, H - 2, 10, 1, "▲ 上滚", C.btnBg, C.white, function()
        state.craftScroll = math.max(0, state.craftScroll - 5)
    end)
    addButton(MAIN_X + 11, H - 2, 10, 1, "▼ 下滚", C.btnBg, C.white, function()
        state.craftScroll = math.min(maxScroll, state.craftScroll + 5)
    end)
    drawText(MAIN_X + 23, H - 2, string.format("共 %d 张样板", #list), C.muted, C.bg)
    labelButton()
end

local function drawStockTab()
    drawText(MAIN_X, 5, "硅岩子网实时库存 (支持滚轮)", C.white, C.bg)
    addButton(W - 25, 4, 11, 3, "流体库存", state.stockMode == "fluid" and C.btnActive or C.btnBg, C.white, function()
        state.stockMode = "fluid"
        state.stockScroll = 0
    end)
    addButton(W - 13, 4, 11, 3, "物品库存", state.stockMode == "item" and C.btnActive or C.btnBg, C.white, function()
        state.stockMode = "item"
        state.stockScroll = 0
    end)

    local list = (state.stockMode == "fluid") and state.rawFluids or state.rawItems
    local visible = math.max(1, H - 11)
    local maxScroll = math.max(0, #list - visible)
    if state.stockScroll > maxScroll then state.stockScroll = maxScroll end
    if state.stockScroll < 0 then state.stockScroll = 0 end

    local y = 8
    for i = state.stockScroll + 1, math.min(#list, state.stockScroll + visible) do
        local it = list[i]
        local unit = (state.stockMode == "fluid") and " L" or ""
        drawText(MAIN_X, y, listLabel(it.label, MAIN_W-13) .. pad(fmtNum(it.amt) .. unit, 13, true), C.text, C.bg, MAIN_W)
        y = y + 1
    end

    addButton(MAIN_X, H - 2, 10, 1, "▲ 上滚", C.btnBg, C.white, function()
        state.stockScroll = math.max(0, state.stockScroll - 5)
    end)
    addButton(MAIN_X + 11, H - 2, 10, 1, "▼ 下滚", C.btnBg, C.white, function()
        state.stockScroll = math.min(maxScroll, state.stockScroll + 5)
    end)
    drawText(MAIN_X + 23, H - 2, string.format("共 %d 种", #list), C.muted, C.bg)
    labelButton()
end

local previousTab, previousRun
local function redraw()
    -- 总览没有动态按钮；换页或切换调度时才需要重建按钮和静态背景。
    if state.tab ~= "overview" or previousTab ~= state.tab or previousRun ~= state.autoRun then
        previousTab, previousRun = state.tab, state.autoRun
        state.buttons, painted = {}, {}
        fillRect(1, 1, W, H, C.bg, C.text)
        drawHeader()
        drawSidebar()
    end
    drawCpu()
    if state.tab == "overview" then
        drawOverviewTab()
    elseif state.tab == "rules" then
        drawRulesTab()
    elseif state.tab == "craftables" then
        drawCraftablesTab()
    elseif state.tab == "stock" then
        drawStockTab()
    elseif state.tab == "levels" then
        drawLevelsTab()
    end
end

-- =====================
-- 主循环（定时自动调度 + 即时触屏/滚轮响应）
-- =====================

gpu.setResolution(W, H)
refreshCraftables()
evaluateAndSchedule()
addLog("硅岩三合一中控已就绪，请检查 [配方规则] 无缺板后点 [启动调度]")

local lastTick = computer.uptime()
local lastUi = computer.uptime()
local interval = cfg.interval or 0.4
local dirty = true

while state.running do
    if dirty then
        redraw()
        lastUi = computer.uptime()
        dirty = false
    end

    local now = computer.uptime()
    local remain = math.max(0.05, interval - (now - lastTick))
    local ev, _, x, y, dir = event.pull(remain)

    if ev == "touch" and x and y then
        for i = #state.buttons, 1, -1 do
            local b = state.buttons[i]
            if x >= b.x1 and x <= b.x2 and y >= b.y1 and y <= b.y2 then
                b.onClick()
                dirty = true
                break
            end
        end
    elseif ev == "scroll" and dir then
        local delta = (dir > 0) and -2 or 2
        if state.tab == "rules" then
            state.ruleScroll = math.max(0, state.ruleScroll + delta)
            dirty = true
        elseif state.tab == "craftables" then
            state.craftScroll = math.max(0, state.craftScroll + delta)
            dirty = true
        elseif state.tab == "stock" then
            state.stockScroll = math.max(0, state.stockScroll + delta)
            dirty = true
        elseif state.tab == "levels" then
            state.levelScroll = math.max(0, state.levelScroll + delta)
            dirty = true
        end
    end

    now = computer.uptime()
    if state.running and now - lastTick >= interval then
        lastTick = now
        evaluateAndSchedule(true)
        if now - lastUi >= uiInterval then
            dirty = true
        end
    end
end

gpu.setResolution(origW, origH)
gpu.setBackground(0x000000)
gpu.setForeground(0xFFFFFF)
term.clear()
term.setCursor(1, 1)
print("已安全退出硅岩三合一中控。")
