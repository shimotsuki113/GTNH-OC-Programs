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
}

-- 排序规则（按 priority 升序）
local rules = {}
for i, r in ipairs(cfg.rules or {}) do
    r._idx = i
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
    tab = "overview", -- overview | rules | craftables | stock
    buttons = {},
    logs = {},
    -- 实时缓存
    items = {},       -- [lower(label)] = totalSize
    fluids = {},      -- [lower(label)] = totalAmount
    rawItems = {},    -- sorted list for stock tab
    rawFluids = {},   -- sorted list for stock tab
    craftMap = {},    -- [lower(normLabel)] = { proxy=c, label=..., size=... }
    craftList = {},   -- sorted list for craftables tab
    activeJobs = {},  -- [rule.id] = { job=status, batches=N, started=uptime }
    ruleStatus = {},  -- [rule.id] = { code="RUN|READY|WAIT|MAX|NOPAT|OFF", detail="..." }
    cpuFree = 0,
    cpuTotal = 0,
    cpuMaxStorage = 0,
    busyOutputs = {},  -- [lower(normLabel)] = true (从 AE 真实忙碌 CPU 读取，严防同产物重复占多CPU)
    failCooldown = {}, -- [rule.id] = uptime until retry
    failReason = {},   -- [rule.id] = string
    -- 滚动偏移
    ruleScroll = 0,
    craftScroll = 0,
    stockScroll = 0,
    stockMode = "fluid", -- fluid | item
}

local function addLog(msg)
    table.insert(state.logs, 1, tostring(msg))
    if #state.logs > 30 then table.remove(state.logs) end
end

local function normLabel(s)
    s = tostring(s or ""):lower()
    -- 兼容 AE2FC 流体样板返回的 "Drop of xxx"
    s = s:gsub("^drop of ", "")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    return s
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
            local entry = {
                proxy = c,
                label = lbl,
                norm = key,
                size = st.size or 1,
                isFluid = (st.name == "ae2fc:fluid_drop"),
            }
            state.craftMap[key] = entry
            table.insert(state.craftList, entry)
        end
    end
    table.sort(state.craftList, function(a, b) return a.label < b.label end)
end

local function refreshNetwork()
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

    -- 3. 合成 CPU 状态（同时采集所有忙碌 CPU 的 finalOutput，杜绝同配方重复占多 CPU）
    local okC, cpus = pcall(me.getCpus)
    local total, free, maxStore = 0, 0, 0
    local busyOutputs = {}
    if okC and type(cpus) == "table" then
        for _, cpu in ipairs(cpus) do
            total = total + 1
            local isBusy = cpu.busy
            if isBusy == nil and cpu.cpu and cpu.cpu.isBusy then
                local okB, b = pcall(cpu.cpu.isBusy)
                if okB then isBusy = b end
            end
            if not isBusy then
                free = free + 1
                if (cpu.storage or 0) > maxStore then
                    maxStore = cpu.storage or 0
                end
            else
                -- 记录该忙碌 CPU 正在合成的目标产物
                if cpu.cpu and cpu.cpu.finalOutput then
                    local okOut, fout = pcall(cpu.cpu.finalOutput)
                    if okOut and type(fout) == "table" and (fout.label or fout.name) then
                        busyOutputs[normLabel(fout.label or fout.name)] = true
                    end
                end
                if cpu.cpu and cpu.cpu.activeItems then
                    local okAct, aitems = pcall(cpu.cpu.activeItems)
                    if okAct and type(aitems) == "table" then
                        for _, ai in ipairs(aitems) do
                            if type(ai) == "table" and (ai.label or ai.name) then
                                busyOutputs[normLabel(ai.label or ai.name)] = true
                            end
                        end
                    end
                end
            end
        end
    end
    state.cpuTotal = total
    state.cpuFree = free
    state.cpuMaxStorage = maxStore
    state.busyOutputs = busyOutputs

    -- 4. 清理已完成/已取消的任务（并捕获 AE 拒单与自动降批）
    local now = computer.uptime()
    for id, info in pairs(state.activeJobs) do
        local isDone, isCanceled, cancelReason = false, false, nil
        if info.job then
            if info.job.isDone then
                local okD, d = pcall(info.job.isDone)
                if okD then isDone = (d == true) end
            end
            if info.job.isCanceled then
                local okX, x, reason = pcall(info.job.isCanceled)
                if okX then
                    isCanceled = (x == true)
                    if reason then cancelReason = tostring(reason) end
                end
            end
            if not isCanceled and info.job.hasFailed then
                local okF, f = pcall(info.job.hasFailed)
                if okF and f == true then isCanceled = true end
            end
        else
            isDone = true
        end

        if isCanceled then
            state.activeJobs[id] = nil
            local elapsed = now - (info.started or now)
            if info.batches and info.batches > 1 and elapsed < 10 then
                -- 大批量被拒（常见于 CPU 内存装不下流体样板），自动减半重试
                local nextCap = math.max(1, math.floor(info.batches / 2))
                if info.rule then info.rule._capBatch = nextCap end
                addLog(string.format("[%s] x%d 被AE取消(%s)，降为最多x%d重试", id, info.batches, cancelReason or "CPU容量/缺料", nextCap))
            else
                state.failCooldown[id] = now + 10
                state.failReason[id] = cancelReason or ("AE取消(请求:" .. fmtNum(info.reqAmt or 0) .. ")")
                addLog(string.format("[%s] 下单失败! 请求%s被AE取消: %s", id, fmtNum(info.reqAmt or 0), cancelReason or "查CPU容量或样板缺料"))
            end
        elseif isDone or (now - (info.started or 0) > 1800) then
            state.activeJobs[id] = nil
            state.failReason[id] = nil
        end
    end
end

local function findCraftable(outputSpec)
    if type(outputSpec) == "table" then
        for _, name in ipairs(outputSpec) do
            local c = state.craftMap[normLabel(name)]
            if c then return c end
        end
        return nil
    end
    return state.craftMap[normLabel(outputSpec)]
end

local function outputDisplay(outputSpec)
    if type(outputSpec) == "table" then return tostring(outputSpec[1] or "") end
    return tostring(outputSpec or "")
end

local function evaluateAndSchedule()
    refreshNetwork()
    local freeCpus = state.cpuFree - (cfg.keepFreeCpus or 0)

    for _, rule in ipairs(rules) do
        if not rule.enable then
            state.ruleStatus[rule.id] = { code = "OFF", detail = "已禁用" }
        elseif state.activeJobs[rule.id] then
            state.ruleStatus[rule.id] = { code = "RUN", detail = "合成中 x" .. tostring(state.activeJobs[rule.id].batches) }
        else
            local craft = findCraftable(rule.output)
            if not craft then
                state.ruleStatus[rule.id] = { code = "NOPAT", detail = "缺样板: " .. outputDisplay(rule.output) }
            elseif state.busyOutputs[craft.norm] then
                -- AE 已经有 CPU 正在合成该产物，严格拒绝再分配第二个处理器！
                state.ruleStatus[rule.id] = { code = "RUN", detail = "CPU合成中(已拦截重复下单)" }
            elseif rule.stopIf and getStock(rule.stopIf.type, rule.stopIf.label) >= (rule.stopIf.max or 0) then
                state.ruleStatus[rule.id] = { code = "MAX", detail = "达上限 " .. fmtNum(rule.stopIf.max) }
            else
                -- 计算原料能支撑的最大批次数
                local batches = rule._capBatch or rule.maxBatch or 1
                local shortMsg = nil
                for _, inp in ipairs(rule.inputs or {}) do
                    local cur = getStock(inp.type, inp.label)
                    local usable = cur - (inp.reserve or 0)
                    local need = inp.perBatch or 1
                    local can = math.floor(usable / need)
                    if can < batches then
                        batches = can
                        if can <= 0 then
                            shortMsg = string.format("缺 %s (%s/%s)", inp.label, fmtNum(math.max(0, usable)), fmtNum(need))
                        end
                    end
                end

                if batches <= 0 then
                    state.ruleStatus[rule.id] = { code = "WAIT", detail = shortMsg or "等料" }
                elseif state.failCooldown[rule.id] and computer.uptime() < state.failCooldown[rule.id] then
                    state.ruleStatus[rule.id] = { code = "FAIL", detail = state.failReason[rule.id] or "AE拒单" }
                else
                    if state.autoRun and freeCpus > 0 then
                        local reqAmt = math.max(1, (craft.size or 1) * batches)
                        local okReq, job = pcall(craft.proxy.request, reqAmt)
                        if okReq and job then
                            state.activeJobs[rule.id] = {
                                job = job,
                                batches = batches,
                                reqAmt = reqAmt,
                                rule = rule,
                                started = computer.uptime()
                            }
                            state.busyOutputs[craft.norm] = true
                            freeCpus = freeCpus - 1
                            state.ruleStatus[rule.id] = { code = "RUN", detail = "已提交 x" .. batches .. " (" .. fmtNum(reqAmt) .. ")" }
                            addLog(string.format("[%s] 提交 x%d (量:%s) %s", rule.id, batches, fmtNum(reqAmt), rule.name))
                        else
                            state.ruleStatus[rule.id] = { code = "FAIL", detail = "request调用异常: " .. tostring(job) }
                        end
                    else
                        state.ruleStatus[rule.id] = {
                            code = "READY",
                            detail = state.autoRun and ("待空闲CPU (可下x" .. batches .. ")") or ("就绪 (可下x" .. batches .. ")")
                        }
                    end
                end
            end
        end
    end
end

-- =====================
-- 界面绘制
-- =====================

local SIDE_W = 18
local MAIN_X = SIDE_W + 2
local MAIN_W = W - MAIN_X

local function drawHeader()
    fillRect(1, 1, W, 3, C.header, C.white)
    drawText(3, 2, "GTNH 硅岩三合一中控 [单步样板调度]", C.white, C.header)

    local stText = state.autoRun and " ● 调度运行中 " or " ○ 已暂停 "
    local stBg = state.autoRun and C.green or C.red
    drawText(40, 2, stText, C.white, stBg)

    local cpuTxt = string.format("CPU:%d/%d(最大%s) 板:%d", state.cpuFree, state.cpuTotal, fmtNum(state.cpuMaxStorage), #state.craftList)
    drawText(55, 2, cpuTxt, C.muted, C.header)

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
        for _, r in ipairs(rules) do r._capBatch = nil end
        state.failCooldown = {}
        refreshCraftables()
        evaluateAndSchedule()
        addLog("已重扫 AE 样板(" .. #state.craftList .. "张)并重置批量上限")
    end)
end

local function drawOverviewTab()
    drawText(MAIN_X, 5, "循环剂与核心原料水位 (3列实时监控)", C.white, C.bg)

    local cols = 3
    local cw = math.floor((MAIN_W - 2) / cols)
    local mons = cfg.monitors or {}
    for i, m in ipairs(mons) do
        local col = (i - 1) % cols
        local row = math.floor((i - 1) / cols)
        local bx = MAIN_X + col * (cw + 1)
        local by = 7 + row * 3
        if by + 1 < H - 10 then
            local amt = getStock(m.type, m.label)
            local isLow = (m.low or 0) > 0 and amt < m.low
            local unit = (m.type == "fluid") and "L" or ""
            fillRect(bx, by, cw, 2, isLow and C.yellow or C.panel, C.white)
            drawText(bx + 1, by, m.name, isLow and C.white or C.muted, isLow and C.yellow or C.panel, cw - 2)
            drawText(bx + 1, by + 1, fmtNum(amt) .. unit, C.white, isLow and C.yellow or C.panel, cw - 2)
        end
    end

    -- 规则汇总状态条
    local nRun, nReady, nNoPat = 0, 0, 0
    for _, r in ipairs(rules) do
        local st = state.ruleStatus[r.id]
        if st then
            if st.code == "RUN" then nRun = nRun + 1
            elseif st.code == "READY" then nReady = nReady + 1
            elseif st.code == "NOPAT" then nNoPat = nNoPat + 1 end
        end
    end
    local sumY = H - 12
    fillRect(MAIN_X, sumY, MAIN_W, 1, C.border, C.white)
    drawText(MAIN_X + 1, sumY, string.format("规则:%d | 执行中:%d | 待触发:%d | 缺样板:%d", #rules, nRun, nReady, nNoPat), nNoPat > 0 and C.yellow or C.white, C.border, MAIN_W - 2)

    -- 日志区
    local logTop = sumY + 2
    drawText(MAIN_X, logTop - 1, "实时调度日志:", C.muted, C.bg)
    for i = 1, math.min(#state.logs, H - logTop) do
        drawText(MAIN_X, logTop + i - 1, "> " .. state.logs[i], C.text, C.bg, MAIN_W)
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
        READY = C.green,
        WAIT = C.btnBg,
        MAX = C.cyan,
        NOPAT = C.red,
        FAIL = C.yellow,
        OFF = C.dim,
    }
    local badgeLabels = {
        RUN = "运行",
        READY = "就绪",
        WAIT = "等料",
        MAX = "满仓",
        NOPAT = "缺板",
        FAIL = "被拒",
        OFF = "停用",
    }

    local y = 7
    for i = state.ruleScroll + 1, math.min(#rules, state.ruleScroll + visible) do
        local r = rules[i]
        local st = state.ruleStatus[r.id] or { code = "WAIT", detail = "" }
        local bg = badgeColors[st.code] or C.btnBg
        local tag = badgeLabels[st.code] or st.code
        local line = string.format("[%s] %s | %s", tag, r.name, st.detail)
        addButton(MAIN_X, y, MAIN_W - 1, 1, line, bg, C.white, function()
            r.enable = not r.enable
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

local function drawCraftablesTab()
    drawText(MAIN_X, 5, "子网已检测到的 AE 样板 (若规则显示[缺板]，请核对这里的英文名)", C.white, C.bg, MAIN_W - 15)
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
            local txt = string.format("%s %s (单批产出:%s)", kind, c.label, fmtNum(c.size))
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
        drawText(MAIN_X, y, string.format("%-40s %10s%s", fitText(it.label, 38), fmtNum(it.amt), unit), C.text, C.bg, MAIN_W)
        y = y + 1
    end

    addButton(MAIN_X, H - 2, 10, 1, "▲ 上滚", C.btnBg, C.white, function()
        state.stockScroll = math.max(0, state.stockScroll - 5)
    end)
    addButton(MAIN_X + 11, H - 2, 10, 1, "▼ 下滚", C.btnBg, C.white, function()
        state.stockScroll = math.min(maxScroll, state.stockScroll + 5)
    end)
    drawText(MAIN_X + 23, H - 2, string.format("共 %d 种", #list), C.muted, C.bg)
end

local function redraw()
    state.buttons = {}
    fillRect(1, 1, W, H, C.bg, C.text)
    drawHeader()
    drawSidebar()
    if state.tab == "overview" then
        drawOverviewTab()
    elseif state.tab == "rules" then
        drawRulesTab()
    elseif state.tab == "craftables" then
        drawCraftablesTab()
    elseif state.tab == "stock" then
        drawStockTab()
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
local uiInterval = cfg.uiInterval or 1.5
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
        end
    end

    now = computer.uptime()
    if now - lastTick >= interval then
        lastTick = now
        evaluateAndSchedule()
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
