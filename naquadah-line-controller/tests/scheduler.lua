-- Run from naquadah-line-controller with Lua 5.2+ or texlua.
-- With an older controller path as argument, just report the comparison cases.
local baseline = arg[1] ~= "-" and arg[1] or nil
local script = baseline or "naq_ctrl.lua"
local function noop() end
-- OC counts Chinese glyphs in two columns. Never cut a UTF-8 byte sequence mid-character.
local glyph = "[%z\1-\127\194-\244][\128-\191]*"
local unicode = {}
function unicode.charWidth(c)
    return c:byte() >= 228 and 2 or 1
end
function unicode.wlen(s)
    local w = 0
    for c in s:gmatch(glyph) do w = w + unicode.charWidth(c) end
    return w
end
function unicode.len(s) return select(2, s:gsub(glyph, "")) end
function unicode.sub(s, pos, last)
    assert(pos == last)
    for c in s:gmatch(glyph) do
        pos = pos - 1
        if pos == 0 then return c end
    end
end
local function run(opt)
    local cfg = dofile(arg[2] or "naq_config.lua")
    local now, started, requests, calls = 0, nil, {}, 0
    local crafts, machines, display = {}, {}, {}
    local rejected, completed, furnace, paused, rulesOpened = 0, 0, 0, false, false
    local function step(t)
        now = t
        for _, j in ipairs(requests) do
            if j.phase == "computing" and now >= j.ready then
                local busy = 0
                for _, other in ipairs(requests) do
                    if other.phase == "working" and other.finish > j.ready then busy = busy + 1 end
                end
                if opt.cancel and opt.cancel(j) then
                    j.phase = "canceled"
                elseif busy + (opt.external and 1 or 0) >= (opt.cpus or 4) or (opt.reject and opt.reject(j)) then
                    j.phase, rejected = "failed", rejected + 1
                else
                    local machine = j.id:match("^%a+")
                    local start = math.max(machines[machine] or 0, j.ready)
                    j.phase, j.finish = "working", start + (opt.duration or 4)
                    machines[machine] = j.finish
                end
            end
            if j.phase == "working" and now >= j.finish then
                j.phase, completed = "done", completed + 1
                if j.id:match("^EBF") then furnace = furnace + 1 end
            end
        end
    end
    local function poll()
        calls = calls + 1
        if started and opt.cost then step(math.min(now + opt.cost, started + opt.seconds)) end
    end
    local function request(id, label, amount)
        if opt.cost then step(math.min(now + opt.cost, started + opt.seconds)) end
        local j = { id=id, label=label, amount=amount, time=now, phase="computing",
                    ready=now + (opt.delay or 0.6), number=#requests + 1 }
        requests[#requests + 1] = j
        if opt.exception then j.phase = "error" error("offline") end
        local function failed()
            if j.phase == "failed" then return true, "request failed (missing resources?)" end
            return false
        end
        return {
            isComputing=function() poll() return j.phase == "computing" end,
            isDone=function()
                poll()
                if j.phase == "computing" then return false, "computing" end
                return j.phase == "done"
            end,
            isCanceled=function()
                poll()
                if j.phase == "computing" then return false, "computing" end
                if j.phase == "canceled" then return true end
                return failed()
            end,
            hasFailed=function() poll() return failed() end,
        }
    end
    if opt.immediate then cfg.batchWaitSeconds = 0 end
    if opt.configure then opt.configure(cfg) end
    -- AE advertises each craftable output separately, including shared byproducts.
    for _, item in ipairs(opt.outputs or {}) do
        crafts[#crafts+1] = {
            getStack=function() return item end,
            request=function(amount) return request(item.id, item.label, amount) end,
        }
    end
    for _, r in ipairs(cfg.rules) do
        local size = opt.patterns[r.id]
        if size then
            local label = type(r.output) == "table" and r.output[1] or r.output
            local stack = {label=label, size=size}
            if opt.fluidOnly then stack.size, stack.amount = nil, size end
            if opt.stack then stack = opt.stack(label, size) end
            if opt.single then r.maxBatch = 1 end
            crafts[#crafts + 1] = {
                getStack=function() return stack end,
                request=function(amount) return request(r.id, stack.label, amount) end,
            }
        end
    end
    local kinds = {}
    for _, r in ipairs(cfg.rules) do
        for _, input in ipairs(r.inputs) do kinds[input.label] = input.type end
        if r.stopIf then kinds[r.stopIf.label] = r.stopIf.type end
    end
    local function stock(field)
        poll()
        if opt.broken == field then error("offline") end
        local out = {}
        local levels = type(opt.stock) == "function" and opt.stock(now) or opt.stock
        for label, amount in pairs(levels) do
            if (kinds[label] == "fluid") == (field == "amount") then
                out[#out + 1] = {label=label, [field]=amount}
            end
        end
        return out
    end
    local function cpu(label, pending)
        local function items(active)
            poll()
            return active and {{label=label}} or {}
        end
        return {busy=true, cpu={
            finalOutput=function() poll() return nil, "No crafting monitor" end,
            activeItems=function() return items(not pending) end,
            pendingItems=function() return items(pending) end,
        }}
    end
    local me = {
        getCraftables=function() return crafts end,
        getItemsInNetwork=function() return stock("size") end,
        getFluidsInNetwork=function() return stock("amount") end,
        getCpus=function()
            poll()
            local cpus = {}
            if opt.external then cpus[1] = cpu(opt.external, true) end
            for _, j in ipairs(requests) do
                if j.phase == "working" then cpus[#cpus+1] = cpu(j.label, false) end
            end
            for i = #cpus + 1, opt.cpus or 4 do cpus[i] = {busy=false, storage=4096} end
            return cpus
        end,
    }
    local function resolution() return opt.width or 100, opt.height or 30 end
    local gpu = setmetatable({getResolution=resolution, maxResolution=resolution},
        {__index=function() return noop end})
    local width, height = resolution()
    local metrics = {writes=0, clears=0}
    local touchIndex = 0
    local function bounds(x, y, w, h)
        if baseline then return end
        assert(x >= 1 and y >= 1 and x+w-1 <= width and y+h-1 <= height,
            ("out of bounds at %d,%d size %dx%d"):format(x,y,w,h))
    end
    function gpu.fill(x, y, w, h)
        bounds(x,y,w,h)
        if w == width and h == height then
            display = {}
            metrics.clears = metrics.clears + 1
        end
    end
    function gpu.set(x, y, value)
        bounds(x,y,unicode.wlen(value),1)
        metrics.writes = metrics.writes + 1
        display[y] = display[y] or {}
        display[y][x] = value
    end
    local modules = {
        naq_config=cfg, component={me_interface=me, gpu=gpu, isAvailable=function() return true end},
        computer={uptime=function() return now end}, term={clear=noop, setCursor=noop},
        unicode=unicode,
        event={pull=function(timeout)
            if not started then started = now return "touch", "screen", 4, 5 end
            local touch = opt.touches and opt.touches[touchIndex + 1]
            if touch then
                touchIndex = touchIndex + 1
                return "touch", "screen", touch[1], touch[2]
            end
            if opt.rulesTab and not rulesOpened then
                rulesOpened = true
                return "touch", "screen", 4, 15
            end
            if opt.pause and not paused and now >= opt.pause then
                paused = true
                return "touch", "screen", 4, 8
            end
            if now + timeout > started + opt.seconds then
                step(started + opt.seconds)
                return "touch", "screen", (opt.width or 100) - 5, 2
            end
            step(now + timeout)
        end},
    }
    local env = setmetatable({require=function(name) return assert(modules[name], name) end,
        print=noop}, {__index=_G})
    assert(loadfile(script, "t", env))()
    local screen = {}
    for y, row in pairs(display) do
        local parts = {}
        for x=20,width do if row[x] then parts[#parts+1] = row[x] end end
        screen[y] = table.concat(parts)
    end
    return requests, rejected, completed, furnace, calls, screen, metrics
end

-- A renewable one-batch supply. Four CPUs, one serial machine per family.
local fixture = {
    patterns={["AUTO-1"]=30, ["AUTO-2"]=8, ["CENT-1"]=9000, ["LCR-7"]=3500, ["EBF-2"]=1},
    stock={["Naquadah-Rich Solution"]=5000, ["Enriched-Naquadah-Rich Solution"]=10000,
           ["Low Quality Naquadah Emulsion"]=10000, ["Sodium Hydroxide Dust"]=200,
           ["Low Quality Naquadria Sulphate Dust"]=3, ["P-507"]=4500,
           ["Titanium Trifluoride Dust"]=4, Hydrogen=3000},
    seconds=120, single=true,
}
local jobs, failed, finished, furnace, calls = run(fixture)
local first = {}
for i=1,4 do first[i] = jobs[i].id end
print(("120s: first=%s requests=%d rejected=%d finished=%d EBF=%d polls=%d")
    :format(table.concat(first, ","), #jobs, failed, finished, furnace, calls))
fixture.cost = 0.05
local delayed, delays, done, hot, scans = run(fixture)
print(("50ms per AE call: requests=%d rejected=%d finished=%d EBF=%d polls=%d")
    :format(#delayed, delays, done, hot, scans))
local overlap = run{patterns={["AUTO-1"]=30, ["CENT-1"]=9000}, immediate=true,
    stock={["Naquadah-Rich Solution"]=5000, ["Low Quality Naquadah Emulsion"]=10000,
           ["Sodium Hydroxide Dust"]=27}, seconds=0.1}
local pending = run{patterns={["EBF-2"]=1, ["LCR-16"]=1000}, cpus=1, immediate=true,
    stock={Hydrogen=5000, Fluorine=1000, ["Titanium Trifluoride Dust"]=4}, seconds=1, delay=2}
local restart = run{patterns={["EBF-2"]=1}, external="Hot Titanium Ingot", immediate=true,
    stock={Hydrogen=3000, ["Titanium Trifluoride Dust"]=4}, seconds=1}
print(("27 NaOH requests=%d | computing on 1 CPU requests=%d | pending duplicate=%d")
    :format(#overlap,#pending,#restart))

local function furnaceRun(options)
    options.patterns = {["EBF-2"]=1}
    options.stock = options.stock or {Hydrogen=600000, ["Titanium Trifluoride Dust"]=800}
    return run(options)
end
local function amounts(list, limit)
    local result = {}
    for i = 1, math.min(limit or #list, #list) do result[i] = list[i].amount end
    return table.concat(result, ",")
end
local slow = furnaceRun{seconds=210, duration=40}
local rebound = furnaceRun{seconds=26, reject=function(j) return j.number <= 3 end}
local trickle = furnaceRun{seconds=5, stock=function(t)
    return {Hydrogen=600000, ["Titanium Trifluoride Dust"]=4*(1+math.floor(t*2))}
end}
print(("EBF-2 batches: 40s/order=[%s] | 3 rejections=[%s] | incoming stock first=%d")
    :format(amounts(slow), amounts(rebound,7), trickle[1].amount))
local competing = {
    seconds=18,
    patterns={["EBF-1"]=2000, ["EBF-2"]=1, ["LCR-5"]=4000, ["LCR-7"]=3500,
              ["CENT-2"]=4, ["CENT-3"]=2},
    stock={["Naquadah Oxide Mixture Dust"]=128, ["Fluoroantimonic Acid"]=250000,
           ["Titanium Trifluoride Dust"]=128, Hydrogen=120000,
           ["Enriched-Naquadah Oxide Mixture Dust"]=128, ["P-507"]=64000,
           ["Sulfuric Acid"]=600000, ["Low Quality Naquadria Sulphate Dust"]=96,
           ["Naquadria Oxide Mixture Dust"]=128, ["Phosphoric Acid"]=200000,
           ["Tricalcium Phosphate Dust"]=160},
}
local low = run(competing)
local function machineOrders(list, key)
    local ids = {}
    for _, j in ipairs(list) do
        if j.id:match("^%a+") == key then ids[#ids+1] = j.id end
    end
    return table.concat(ids, ",")
end
print("low stock: "..machineOrders(low,"EBF").." | "..machineOrders(low,"LCR").." | "..machineOrders(low,"CENT"))
-- The machine still runs recipes serially. Isolated inputs let the next recipe
-- wait in its own buffer while the first one is being processed.
local function serial(cfg) cfg.queueSameMachine = false end
local chem = {patterns={["LCR-7"]=3500, ["LCR-5"]=4000}, seconds=120, single=true,
    stock={["Low Quality Naquadria Sulphate Dust"]=3, ["P-507"]=12000,
           ["Enriched-Naquadah Oxide Mixture Dust"]=4, ["Sulfuric Acid"]=18000}}
local turns, chemRejected, chemDone = run(chem)
chem.configure = serial
local strict, strictRejected, strictDone = run(chem)
print(("120s shared LCR: strict=%d, isolated=%d, first two requests at %.1fs/%.1fs, rejected=%d")
    :format(strictDone, chemDone, turns[1].time, turns[2].time, chemRejected))

-- A craftable can exist even when getStack reports zero. Assert the requested
-- quantity as well as dispatch: requesting a single drop would hide the bug.
local yields = {["CENT-1"]=9000, ["LCR-7"]=3500, ["LCR-1"]=8000,
    ["LCR-2"]=1000, ["LCR-16"]=1000, ["LCR-3"]=30000, ["LCR-6"]=9000,
    ["LCR-14"]=1000, ["EBF-1"]=2000, ["LCR-5"]=4000}
local function fluidCases(stack)
    local count = 0
    for _, r in ipairs(dofile(arg[2] or "naq_config.lua").rules) do
        local perBatch = yields[r.id]
        if perBatch then
            local stock = {}
            for _, input in ipairs(r.inputs) do
                stock[input.label] = input.perBatch * 8 + (input.reserve or 0)
            end
            local jobs = run{patterns={[r.id]=perBatch}, seconds=0.1, stock=stock,
                stack=function(label, size)
                    return stack(r.id == "LCR-14" and "Sulfuric Acid" or label, size)
                end}
            if #jobs == 1 and jobs[1].amount == perBatch * 8 then count = count + 1 end
        end
    end
    return count
end
local mixed = fluidCases(function(label, size) return {label=label, amount=0, size=size} end)
local zero = fluidCases(function(label) return {label="Drop of "..label, amount=0, size=0} end)
print(("fluid requests with zero amount: size present=%d/10, both zero=%d/10"):format(mixed, zero))
if baseline then return end
-- A sulfuric acid request can be fulfilled by zinc recovery instead of LCR-14.
local sodium = {label="Sodium Dust",size=2,id="LCR-14"}
local acid = {label="Drop of Sulfuric Acid",amount=1000,id="LCR-9"}
local sulfate = {patterns={["LCR-8"]=1,["LCR-9"]=1}, outputs={acid,sodium}, seconds=0.1,
    stock={["Sodium Sulfate Dust"]=560, Hydrogen=160000}}
local na, _, _, _, _, sodiumScreen = run(sulfate)
print(("Sulfate recovery: %s x%d via %s"):format(na[1].label,na[1].amount,na[1].id))
assert(#na == 1 and na[1].label == "Sodium Dust" and na[1].amount == 160)
assert(sodiumScreen[24]:match("硫酸钠粉 560.*请求钠粉.*计算 x80"))
-- Single-output patterns with all byproducts removed. The other LCRs only
-- advertise zinc and trinium. Simulate three activations arriving at once.
sulfate.outputs = {sodium}
sulfate.stock["Sodium Sulfate Dust"] = 420
local primaryOnly = run(sulfate)
assert(#primaryOnly == 1 and primaryOnly[1].label == "Sodium Dust" and primaryOnly[1].amount == 120)
print(("Sodium-only pattern: 420 sulfate -> %d sodium"):format(primaryOnly[1].amount))
sulfate.width, sulfate.height = 80, 25
sulfate.stock["Sodium Sulfate Dust"] = 140
sodium.size = 0
local wave, _, _, _, _, compact = run(sulfate)
assert(wave[1].amount == 40 and compact[21]:match("硫酸钠粉 140.*请求钠粉.*计算 x20"))
sodium.size = 2
sulfate.stock.Hydrogen = 18000
assert(run(sulfate)[1].amount == 18)
sulfate.stock.Hydrogen = 1900
local dry, _, _, _, _, noHydrogen = run(sulfate)
assert(#dry == 0 and noHydrogen[21]:match("缺氢"))
sulfate.stock = {["Sodium Sulfate Dust"]=56, Hydrogen=160000}
assert(run(sulfate)[1].amount == 16)
sulfate.stock["Sodium Sulfate Dust"] = 560
sulfate.external = "Sodium Dust"
assert(#run(sulfate) == 0)
sulfate.external = nil
sulfate.configure = function(cfg)
    for _, rule in ipairs(cfg.rules) do
        if rule.id == "LCR-14" then rule.maxBatch = 16 end
    end
end
assert(run(sulfate)[1].amount == 32)
sulfate.configure = nil
sulfate.seconds, sulfate.duration = 45, 37
local waiting = run(sulfate)
assert(#waiting == 2 and waiting[2].amount == 160)
sulfate.seconds, sulfate.duration = 4, 4
sulfate.reject = function(j) return j.number == 1 end
assert(amounts(run(sulfate),2) == "160,80")
sulfate.outputs, sulfate.reject = {acid}, nil
local legacy, _, _, _, _, warning = run(sulfate)
assert(legacy[1].amount == 8000 and warning[21]:match("请求硫酸"))
assert(mixed == 10 and zero == 10)
assert(fluidCases(function(label, size) return {label=label, amount=size, size=0} end) == 10)
assert(fluidCases(function(label) return {label=label, amount=0} end) == 10)
local secondary = run{patterns={["LCR-3"]=1}, seconds=0.1,
    stock={["Low Quality Naquadah Solution"]=288000, ["P-507"]=32000},
    stack=function() return {label="Drop of Fluorine-Rich Waste Liquid", size=0} end}
assert(#secondary == 1 and secondary[1].amount == 80000)
local customYield = run{patterns={["LCR-16"]=500}, seconds=0.1,
    stock={Hydrogen=8000, Fluorine=8000},
    stack=function(label, size) return {label=label, size=size, amount=0} end}
assert(#customYield == 1 and customYield[1].amount == 4000)
local denied, _, _, _, _, rulesScreen = run{patterns={["CENT-1"]=0, ["EBF-2"]=0},
    rulesTab=true, stock={Hydrogen=24000, ["Titanium Trifluoride Dust"]=32}, seconds=1}
assert(#denied == 0)
assert(rulesScreen[9]:find("[等料] CENT-1",1,true))
assert(rulesScreen[10]:find("[缺板] LCR-7",1,true))
assert(rulesScreen[11]:find("[核量] EBF-2",1,true))
assert(low[1].id == "EBF-1" and low[2].id == "LCR-5" and low[3].id == "CENT-2")
assert(low[4].id == "LCR-7" and low[4].time == 0)
competing.configure = serial
local strictLow = run(competing)
assert(machineOrders(strictLow,"EBF") == "EBF-1,EBF-2,EBF-1,EBF-2")
assert(machineOrders(strictLow,"LCR") == "LCR-5,LCR-7,LCR-7,LCR-5")
assert(machineOrders(strictLow,"CENT") == "CENT-2,CENT-3,CENT-2,CENT-3")
competing.seconds = 1
competing.stock["Low Quality Naquadah Emulsion"] = 64000
competing.stock["Enriched-Naquadah-Rich Solution"] = 64000
competing.stock["Low Quality Naquadria Phosphate Dust"] = 256
local normal = run(competing)
assert(machineOrders(normal,"EBF") == "EBF-2" and machineOrders(normal,"LCR") == "LCR-7"
    and machineOrders(normal,"CENT") == "CENT-3")
assert(table.concat(first, ",") == "AUTO-1,CENT-1,LCR-7,EBF-2")
assert(failed == 0 and furnace > 0 and finished >= 90)
assert(#overlap == 1 and overlap[1].id == "AUTO-1")
assert(#pending == 1 and #restart == 0)
assert(delays == 0 and hot > 0 and done >= 80)

-- An order that starts computing in one round holds its inputs until AE takes them.
local function shared(t)
    return {Hydrogen=3000, Fluorine=t >= 0.3 and 3000 or 0, ["Titanium Trifluoride Dust"]=4}
end
local res = run{patterns={["EBF-2"]=1, ["LCR-16"]=1000}, stock=shared, seconds=3, delay=1.5, immediate=true}
assert(#res == 2 and res[1].id == "EBF-2" and res[2].time >= 1.5 and res[2].amount == 3000)
local reserved = run{patterns=fixture.patterns, stock=fixture.stock, seconds=2, delay=3, immediate=true,
    configure=function(cfg) cfg.keepFreeCpus=1 end}
assert(#reserved == 3)
local fill = run{patterns={["LCR-16"]=1000}, fluidOnly=true, seconds=1,
    configure=function(cfg) cfg.minBatch=1 cfg.targetJobSeconds=0 end,
    stock={Hydrogen=90000, Fluorine=90000, ["Hydrofluoric Acid"]=254500}}
assert(#fill == 1 and fill[1].amount == 2000)
local refill = run{patterns={["LCR-16"]=1000}, fluidOnly=true, seconds=12,
    stock=function(t)
        return {Hydrogen=90000, Fluorine=90000, ["Hydrofluoric Acid"]=t < 10 and 255000 or 248000}
    end}
assert(#refill == 1 and refill[1].time >= 10 and refill[1].amount == 8000)
local reserve = run{patterns={["EBF-1"]=2000}, seconds=5,
    stock={["Fluoroantimonic Acid"]=12000, ["Naquadah Oxide Mixture Dust"]=128}}
assert(#reserve == 1 and reserve[1].amount == 4000)

assert(chemRejected == 0 and strictRejected == 0 and chemDone > strictDone)
assert(turns[1].id == "LCR-5" and turns[2].id == "LCR-7" and turns[2].time == 0)
for i=2,#strict do
    assert(strict[i].time >= strict[i-1].finish)
end
-- Pre-queue against a job already accepted by AE, not just another job in this poll.
local late = run{patterns=chem.patterns, seconds=4, single=true, stock=function(t)
    return {["Low Quality Naquadria Sulphate Dust"]=t >= 2 and 3 or 0, ["P-507"]=12000,
            ["Enriched-Naquadah Oxide Mixture Dust"]=4, ["Sulfuric Acid"]=18000}
end}
assert(#late == 2 and late[2].time >= 2 and late[2].time < late[1].finish)
local limited = run{patterns=chem.patterns, stock=chem.stock, seconds=3, single=true, cpus=2,
    configure=function(cfg) cfg.keepFreeCpus=1 end}
assert(#limited == 1)
-- Five ready recipes on one isolated machine: no machine lock, no extra CPU.
local burst, burstFailed = run{patterns={["LCR-1"]=8000, ["LCR-2"]=1000,
    ["LCR-13"]=2, ["LCR-15"]=3, ["LCR-16"]=1000}, seconds=3, single=true, delay=1,
    stock={["Antimony Dust"]=8, Ether=1000, Fluorine=41000, ["Antimony Pentafluoride"]=1000,
           ["Hydrofluoric Acid"]=1000, ["Calcium Dust"]=13, Oxygen=1000,
           ["Sodium Dust"]=13, Hydrogen=1000}}
assert(#burst == 4 and burst[4].time == 0 and burstFailed == 0)
local scarce = run{patterns={["LCR-5"]=4000, ["LCR-6"]=9000}, seconds=1, single=true, delay=2,
    stock={["Low Quality Naquadria Phosphate Dust"]=10, ["P-507"]=12000,
           ["Enriched-Naquadah Oxide Mixture Dust"]=4, ["Sulfuric Acid"]=30000}}
assert(#scarce == 1 and scarce[1].id == "LCR-5")

local reduced = furnaceRun{seconds=48, reject=function(j) return j.number == 1 end}
assert(reduced[1].amount == 8 and reduced[2].amount == 4 and reduced[#reduced].amount >= 8)
local canceled = furnaceRun{seconds=14, cancel=function(j) return j.number == 1 end}
assert(#canceled == 2 and canceled[2].amount == canceled[1].amount and canceled[2].time >= 10)
local fast = furnaceRun{seconds=5}
assert(fast[2].amount > fast[1].amount)
assert(amounts(slow) == "8,8,8,8,8,8")
assert(amounts(rebound,7) == "8,4,2,1,2,4,8")
assert(#trickle == 1 and trickle[1].amount == 8)
local capped = furnaceRun{seconds=30, reject=function(j) return j.amount > 1 end}
assert(amounts(capped,5) == "8,4,2,1,2")
for i=6,#capped do assert(capped[i].amount == 1) end
local partial = furnaceRun{seconds=48, duration=40, stock=function(t)
    return {Hydrogen=600000, ["Titanium Trifluoride Dust"]=t < 10 and 4 or 800}
end}
assert(amounts(partial) == "1,8" and partial[1].time >= 4 and partial[1].time < 5)
local custom = furnaceRun{seconds=0.1, configure=function(cfg) cfg.minBatch=16 end}
assert(custom[1].amount == 16)
assert(#furnaceRun{seconds=1810, duration=1900} == 1)
assert(#furnaceRun{seconds=6, exception=true} == 1)
assert(#furnaceRun{seconds=6, broken="amount"} == 0)
assert(#furnaceRun{seconds=15, pause=1} == 1)
assert(#furnaceRun{seconds=2, external="Hot Titanium Ingot"} == 0)
local old = furnaceRun{seconds=0.1, configure=function(cfg) cfg.targetJobSeconds=nil end}
assert(old[1].amount == 8)
local noPacing = furnaceRun{seconds=0.1, configure=function(cfg) cfg.targetJobSeconds=0 end}
assert(noPacing[1].amount == 128)
local alias = run{patterns={["EBF-1"]=2000}, seconds=6, external="Titanium Trifluoride Dust",
    stock={["Fluoroantimonic Acid"]=12000, ["Naquadah Oxide Mixture Dust"]=128}}
assert(#alias == 0)
local other = furnaceRun{seconds=1, external="Drop of Low Quality Naquadah Emulsion"}
assert(#other == 1 and other[1].id == "EBF-2")
assert(#furnaceRun{seconds=1, external="Drop of Low Quality Naquadah Emulsion",configure=serial} == 0)
local _, _, _, _, _, screen = run{patterns={["EBF-1"]=2000}, seconds=12, width=80, height=25,
    stock={["Fluoroantimonic Acid"]=12000, ["Naquadah Oxide Mixture Dust"]=128}}
assert(screen[12]:match("普通%s+128%s+2%s+2%s") and screen[4]:match("完成 1 单"))

-- Home screen reads the same snapshot as the scheduler, including pending inputs.
local function overview(opt)
    local _, _, _, _, polls, rows, metrics = run(opt)
    return rows, metrics, polls
end
-- Translations are display-only, including with a pre-update configuration.
local names = {width=80, height=25, seconds=0.1, patterns={["LCR-8"]=1},
    stock={["Trinium Sulphate Dust"]=48, Hydrogen=16000, ["Unlisted Dust"]=1},
    touches={{4,13}}}
local metals, _, _, _, _, list = run(names)
assert(#metals == 1 and metals[1].label == "Trinium Dust" and metals[1].amount == 8)
assert(list[8]:find("三元金属粉",1,true) and list[8]:find("Trinium Dust",1,true))
names.touches = {{4,13},{70,23}}
assert(not overview(names)[8]:find("三元金属粉",1,true))
names.touches = {{4,15},{70,5}}
local itemList = overview(names)
assert(itemList[8]:find("硫酸三元粉",1,true) and itemList[9]:find("Unlisted Dust",1,true))
names.stack = function() return {label="Drop of Fluorine-Rich Waste Liquid",size=0} end
names.touches = {{4,13}}
assert(overview(names)[8]:find("富氟废液",1,true))
names.touches = {{4,13},{70,23}}
assert(overview(names)[8]:find("Drop of Fluorine-Rich Waste Liquid",1,true))
names.stack, names.touches, names.patterns = nil, {{4,11}}, {["AUTO-1"]=30}
assert(overview(names)[7]:find("缺 高纯硅岩溶液",1,true))
names.width, names.height, names.touches = 100, 30, {{4,15}}
assert(overview(names)[7]:find("高纯硅岩溶液 -> 氧化硅岩粉",1,true))
names.configure = function(cfg) cfg.rules[1].name = "玩家自定义规则" end
assert(overview(names)[7]:find("玩家自定义规则",1,true))
print("Chinese labels: rules, missing inputs, raw AE labels and custom names passed")
local options = {seconds=0.1, patterns={["EBF-4"]=1, ["EBF-1"]=2000},
    stock={["Sodium Hydroxide Dust"]=56, ["Enriched-Naquadah Sulphate Dust"]=165,
           ["Zinc Dust"]=10, ["Fluoroantimonic Acid"]=6000, ["Naquadah Oxide Mixture Dust"]=70,
           ["Antimony Pentafluoride"]=3500}}
local home = overview(options)
assert(home[7]:match("氢氧化钠粉%s+56/912") and home[7]:match("!P%-507%s+0/52KL"))
assert(home[14]:match("普通%s+70%s+0%s+0") and home[14]:match("缺氟锑酸"))
assert(home[23]:match("粉够 15%s+可烧 5") and home[23]:match("已停用"))
options.configure = function(cfg)
    cfg.monitors[#cfg.monitors+1] = {name="补充项", type="item", label="Custom Dust", low=150}
    for _, r in ipairs(cfg.rules) do
        if r.id == "EBF-4" then r.enable = true end
        if r.id == "AUTO-2" then r.enable = false end
    end
end
options.width, options.height = 80, 25
local small = overview(options)
assert(small[6]:match("氢氧化钠粉%s+56/432") and small[20]:match("凑批 5/8"))
assert(small[7]:match("五氟化锑%s+3.5K/8KL"))
options.stock["Zinc Dust"] = 20
small = overview(options)
assert(small[20]:match("粉够 7%s+可烧 2") and small[20]:match("计算 x8"))
options.stock["Zinc Dust"] = 0
small = overview(options)
assert(small[20]:match("可烧 0") and small[20]:match("缺锌粉"))
options.broken = "amount"
small = overview(options)
assert(small[4]:match("库存读取失败") and small[6]:match("氢氧化钠粉%s+%-%-"))
assert(not small[12]:match("缺") and small[20]:match("可烧 %-%-"))
options.broken = nil
options.touches = {{4,19}}
local details = overview(options)
assert(details[9]:match("氢氧化钠粉%s+56%s+432%s+376%s+64"))
options.touches = {{4,19},{32,23}}
assert(overview(options)[21]:match("补充项%s+0%s+150%s+150%s+150"))
options.touches = {{4,19},{4,9}}
local returned = overview(options)
assert(returned[6]:match("氢氧化钠粉%s+56/432"))
options.touches = {{4,11},{21,7},{4,9}}
assert(overview(options)[6]:match("氢氧化钠粉%s+56/216"))
local idle = {seconds=10, stock={}, patterns={}}
local _, writes, idleCalls = overview(idle)
idle.configure = function(cfg) cfg.uiInterval = 100 end
local _, static, staticCalls = overview(idle)
assert(idleCalls == staticCalls and writes.clears == 2 and writes.writes <= static.writes+2)
local long = overview{patterns={["LCR-16"]=1000}, seconds=12, duration=40,
    stock={Hydrogen=90000, Fluorine=90000}}
assert(long[19]:match("化反%s+1%s+0%s+LCR%-16 1%ds"))
print(("Home screen: 80x25 and 100x30 passed, idle 10s extra GPU writes=%d"):format(writes.writes-static.writes))

-- Sustained demand on every enabled rule, with ingredients replenished between scans.
local line = {patterns={}, stock={}, single=true, seconds=150, cost=0.05}
for _, r in ipairs(dofile(arg[2] or "naq_config.lua").rules) do
    if r.enable then
        line.patterns[r.id] = 1
        for _, input in ipairs(r.inputs) do
            local supply = (input.reserve or 0) + input.perBatch * 4
            line.stock[input.label] = math.max(line.stock[input.label] or 0, supply)
        end
    end
end
local orders, rejected = run(line)
local last, seen, served = {}, {}, 0
for _, order in ipairs(orders) do
    assert(not last[order.id] or order.time >= last[order.id].finish, "duplicate " .. order.id)
    last[order.id] = order
    if order.phase == "done" then seen[order.id] = true end
end
for id in pairs(line.patterns) do
    assert(seen[id], "starved " .. id)
    served = served + 1
end
assert(rejected == 0)
print(("150s sustained demand: %d rules served, no duplicate recipe or rejection"):format(served))
print("All scheduler scenarios passed")
