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
}

-- 排序规则（按 priority 升序）
local rules = {}
for i, r in ipairs(cfg.rules or {}) do
    r._idx = i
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
    return okI and type(items) == "table" and okF and type(fluids) == "table"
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
    if targetSeconds > 0 then batches = math.min(batches, rule._pace or rule._minBatch) end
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
            return 0, "WAIT", string.format("缺 %s (%s/%s)", input.label, fmtNum(math.max(0, usable)), fmtNum(need))
        end
        local count = math.floor(usable / need)
        if count < batches then batches, limit = count, input.label end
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
            status(r, "NOPAT", "缺样板: " .. outputDisplay(r.output))
        elseif not craft.size then
            status(r, "NOQTY", "已找到，单批产量未知: " .. craft.label)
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

    local cpuTxt = string.format("空:%d/%d 算:%d", math.max(0, state.cpuFree - state.pending), state.cpuTotal, state.pending)
    if W >= 95 then cpuTxt = cpuTxt .. " 最大" .. fmtNum(state.cpuMaxStorage) .. " 板:" .. #state.craftList end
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
end

local function drawOverviewTab()
    local elapsed = state.startedAt and (computer.uptime() - state.startedAt) or 0
    local summary = string.format("启动后 %.1f 分钟    完成 %d 单    AE拒单 %d", elapsed / 60, state.completed, state.rejected)
    drawText(MAIN_X, 5, state.problem and ("暂停下单：" .. state.problem) or summary,
        state.problem and C.yellow or C.white, C.bg, MAIN_W)
    local b = state.batches
    drawText(MAIN_X, 6, string.format("入口完成批次    普通 %d    富集 %d    超能 %d",
        b["EBF-1"] or 0, b["LCR-5"] or 0, b["CENT-2"] or 0), C.muted, C.bg, MAIN_W)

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
    local sumY = math.max(15, H - 12)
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
            local qty = c.size and fmtNum(c.size) or "未知"
            if c.size and not c.reported then qty = qty .. " 按配方" end
            local txt = string.format("%s %s (单批产出:%s)", kind, c.label, qty)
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
