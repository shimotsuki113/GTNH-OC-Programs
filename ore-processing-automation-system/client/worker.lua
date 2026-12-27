local comp=require("component")
local computer=require("computer")
local IU=require("common.item_util")
local LR=require("common.logical_rule")
local LE=require("common.logical_exectors")
local newRule=require("common.rule_define")

local cmds={}
local W={rules={},compiled={},lastSlots={},hot={},lastFull={},working=false,onYield=nil}

local function split(s,c)
  local r={}
  string.gsub(s,"[^"..c.."]+",function(x) r[#r+1]=x end)
  return r
end

local function addA(t,v)
  if type(v)=="table" then for _,e in ipairs(v) do t[#t+1]=e end
  elseif v~=nil then t[#t+1]=v end
end

local function addT(t,m)
  if type(m)=="table" then for k,v in pairs(m) do t[k]=v end end
end

local function compile(a)
  local r=W.rules[a]
  if not r then W.compiled[a]=nil return end
  local c={L={},LN={},I={},bI=r.blacklist.ids or {},bL=r.blacklist.labels or {},lg=r.logicals or {},queries={}}
  local seenQ={}
  local function addQ(q,key)
    if not seenQ[key] then seenQ[key]=true; c.queries[#c.queries+1]={q=q,k=key} end
  end
  for _,l in ipairs(r.whitelist.labels or {}) do
    if type(l)=="string" and l~="" then
      if string.find(l,"#",1,true) then
        local p=split(l,"#")
        if p[1] then
          c.LN[p[1]]=c.LN[p[1]] or {}
          for i=2,#p do
            c.LN[p[1]][p[i]]=true
            addQ({name=p[i],label=p[1]},"LN:"..p[1].."#"..p[i])
          end
        end
      else
        c.L[l]=true
        addQ({label=l},"L:"..l)
      end
    end
  end
  for _,id in ipairs(r.whitelist.ids or {}) do
    if type(id)=="string" and id~="" then
      c.I[id]=true
      if id:sub(-2)==".*" or id:sub(-2)==":*" then
        local nm=id:sub(1,-3)
        addQ({name=nm},"IW:"..nm)
      else
        local fi=IU.getItemFromId(id)
        if fi then addQ(fi,"I:"..id) end
      end
    end
  end
  W.compiled[a]=c
end

function cmds.clear(d)
  local a=d.address
  W.rules[a]=newRule(); W.compiled[a]=nil; W.hot[a]=nil; W.lastFull[a]=0
  W.lastSlots[a]={true,true,true,true,true,true,true,true,true}
end

function cmds.addOre(d)
  W.rules[d.address]=W.rules[d.address] or newRule()
  if d.rules and d.rules.whitelist then addA(W.rules[d.address].whitelist.labels,d.rules.whitelist.labels) end
  W.hot[d.address]=nil; W.lastFull[d.address]=0
  compile(d.address)
end

function cmds.addNormal(d)
  W.rules[d.address]=W.rules[d.address] or newRule()
  local rr,rm=W.rules[d.address],d.rules
  if not rm then return end
  if rm.whitelist then addA(rr.whitelist.ids,rm.whitelist.ids); addA(rr.whitelist.labels,rm.whitelist.labels) end
  if rm.blacklist then addT(rr.blacklist.ids,rm.blacklist.ids); addT(rr.blacklist.labels,rm.blacklist.labels) end
  if rm.logicals then addA(rr.logicals,rm.logicals) end
  W.hot[d.address]=nil; W.lastFull[d.address]=0
  compile(d.address)
end

function cmds.addBatch(d)
  local a=d.address
  if d.reset then
    W.rules[a]=newRule(); W.hot[a]=nil; W.lastFull[a]=0
    W.lastSlots[a]={true,true,true,true,true,true,true,true,true}
  else
    W.rules[a]=W.rules[a] or newRule()
  end
  local rr=W.rules[a]
  if d.labels then addA(rr.whitelist.labels,d.labels) end
  if d.ids then addA(rr.whitelist.ids,d.ids) end
  if d.blIds then addT(rr.blacklist.ids,d.blIds) end
  if d.blLabels then addT(rr.blacklist.labels,d.blLabels) end
  if d.logicals then addA(rr.logicals,d.logicals) end
  compile(a)
  if d.done then print(string.format("接口 %s 就绪: %d规则",a:sub(1,8),#(W.compiled[a] and W.compiled[a].queries or {}))) end
end

function W.updateRules(d) if d and d.method and cmds[d.method] then cmds[d.method](d) end end

function W.setInterface(db,me,idx,fi)
  if idx<1 or idx>9 then return false end
  db.clear(1)
  me.store(fi,db.address,1,64)
  if db.get(1)~=nil then me.setInterfaceConfiguration(idx,db.address,1,64) return true end
  return false
end

function W.setWorking(f) W.working=f end

local function match(c,it)
  if not it or not it.size or it.size<=0 then return false end
  local l,ok,id=it.label,false,nil
  if l then
    if c.L[l] then ok=true
    elseif c.LN[l] and it.name and c.LN[l][it.name] then
      if it.name=="gregtech:gt.metaitem.01" then
        local dm=it.damage or 0
        if dm>=2000 and dm<3000 then ok=true end
      else ok=true end
    end
  end
  if not ok and next(c.I)~=nil then
    id=IU.getId(it)
    if c.I[id] or c.I[tostring(it.name)..":*"] then ok=true end
  end
  if not ok then return false end
  if l and c.bL[l] then return false end
  if next(c.bI)~=nil then id=id or IU.getId(it); if c.bI[id] then return false end end
  return true
end

-- 严禁使用 me.allItems()（GTNH OC NetworkContents.postChange 会触发 AE2 ItemList 重入崩服）
-- 仅使用主线程安全的 me.getItemsInNetwork(filter)
function W.findSuit(me,fi,rules,cb)
  if W.onYield then W.onYield() end
  if not W.working then return false end
  local ok,res=pcall(me.getItemsInNetwork,fi)
  if not ok or type(res)~="table" then return false end
  local hit=false
  for _,it in pairs(res) do
    if not W.working then break end
    if it and (it.size or 0)>0 then
      local id=IU.getId(it)
      if not rules.blacklist.ids[id] and not rules.blacklist.labels[it.label] then
        cb(it); hit=true
      end
    end
  end
  return hit
end

function W.work()
  local res=false
  local dbA=comp.list("database")()
  if not dbA then print("No Database") return false end
  local db=comp.proxy(dbA)
  local now=computer.uptime()
  for a in pairs(comp.list("me_interface")) do
    if not W.working then break end
    local rules,c=W.rules[a],W.compiled[a]
    if rules and c then
      local me,its,seen=comp.proxy(a),{},{}
      local function push(it)
        local k=tostring(it.name)..":"..tostring(it.damage)..":"..tostring(it.label)
        if not seen[k] then
          seen[k]=true
          its[#its+1]={label=it.label,name=it.name,damage=it.damage,size=it.size or 0,key=k}
        end
      end

      -- 冷热分层扫描：有 >=9 个热规则且距上次全扫不足 30 秒时，仅扫热规则（毫秒级完成）
      local hotList=W.hot[a]
      local doFull=(not hotList) or (#hotList<9) or ((now-(W.lastFull[a] or 0))>=30)
      local scanList=doFull and c.queries or hotList
      local newHot=doFull and {} or nil

      for _,entry in ipairs(scanList) do
        if not W.working then break end
        local matchedAny=false
        W.findSuit(me,entry.q,rules,function(it)
          if match(c,it) then push(it); matchedAny=true end
        end)
        if doFull and matchedAny then newHot[#newHot+1]=entry end
      end

      if not W.working then break end
      if doFull then W.hot[a]=newHot; W.lastFull[a]=computer.uptime() end

      if #c.lg>0 then
        LE.setComponent(LE.COMPONENT_NAME.ME,me)
        for _,rl in ipairs(c.lg) do
          if not W.working then break end
          local ok,r,ca=pcall(LR.eval,rl,LE.exector)
          if ok and r and ca then for _,mk in ipairs(ca.markedItems or {}) do W.findSuit(me,mk,rules,push) end end
        end
        LE.clearComponent()
      end
      if not W.working then break end

      table.sort(its,function(x,y) return x.size>y.size end)
      W.lastSlots[a]=W.lastSlots[a] or {}
      local prev,cnt=W.lastSlots[a],math.min(#its,9)
      for i=1,cnt do
        local it=its[i]; res=true
        if prev[i]~=it.key then
          if W.setInterface(db,me,i,{label=it.label,name=it.name,damage=it.damage}) then prev[i]=it.key end
        end
      end
      for i=cnt+1,9 do if prev[i]~=nil then pcall(me.setInterfaceConfiguration,i); prev[i]=nil end end
    end
  end
  return res
end

return W
