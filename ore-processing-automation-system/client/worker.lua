local comp=require("component")
local computer=require("computer")
local IU=require("common.item_util")
local LR=require("common.logical_rule")
local LE=require("common.logical_exectors")
local newRule=require("common.rule_define")

local cmds={}
local W={rules={},lastSlots={},hot={},lastFull={},working=false,onYield=nil}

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

function cmds.clear(d)
  local a=d.address
  W.rules[a]=newRule(); W.hot[a]=nil; W.lastFull[a]=0
  W.lastSlots[a]={true,true,true,true,true,true,true,true,true}
end

function cmds.addOre(d)
  local a=d.address
  W.rules[a]=W.rules[a] or newRule()
  if d.rules and d.rules.whitelist then addA(W.rules[a].whitelist.labels,d.rules.whitelist.labels) end
  W.hot[a]=nil; W.lastFull[a]=0
end

function cmds.addNormal(d)
  local a=d.address
  W.rules[a]=W.rules[a] or newRule()
  local rr,rm=W.rules[a],d.rules
  if not rm then return end
  if rm.whitelist then addA(rr.whitelist.ids,rm.whitelist.ids); addA(rr.whitelist.labels,rm.whitelist.labels) end
  if rm.blacklist then addT(rr.blacklist.ids,rm.blacklist.ids); addT(rr.blacklist.labels,rm.blacklist.labels) end
  if rm.logicals then addA(rr.logicals,rm.logicals) end
  W.hot[a]=nil; W.lastFull[a]=0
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
  if d.done then
    print(string.format("IF %s ready: %dL %dI",a:sub(1,8),#rr.whitelist.labels,#rr.whitelist.ids))
  end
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

function W.findSuit(me,fi,rules,cb)
  if W.onYield then W.onYield() end
  if not W.working then return false end
  local ok,res=pcall(me.getItemsInNetwork,fi)
  if not ok or type(res)~="table" then return false end
  local hit=false
  local blI,blL=rules.blacklist.ids,rules.blacklist.labels
  for _,it in pairs(res) do
    if not W.working then break end
    if it and (it.size or 0)>0 then
      local blocked=(it.label and blL[it.label])
      if not blocked and next(blI)~=nil then blocked=blI[IU.getId(it)] end
      if not blocked then cb(it); hit=true end
    end
  end
  return hit
end

local function queryLabel(me,l,rules,push)
  if string.find(l,"#",1,true) then
    local p=split(l,"#")
    local lbl=p[1]
    if not lbl then return false end
    local any=false
    for i=2,#p do
      local modName=p[i]
      W.findSuit(me,{name=modName,label=lbl},rules,function(it)
        if modName=="gregtech:gt.metaitem.01" then
          local dm=it.damage or 0
          if dm>=2000 and dm<3000 then push(it); any=true end
        else
          push(it); any=true
        end
      end)
    end
    return any
  end
  return W.findSuit(me,{label=l},rules,push)
end

local function queryId(me,id,rules,push)
  if id:sub(-2)==":*" then
    return W.findSuit(me,{name=id:sub(1,-3)},rules,push)
  end
  local fi=IU.getItemFromId(id)
  if not fi then return false end
  return W.findSuit(me,fi,rules,push)
end

function W.work()
  local res=false
  local dbA=comp.list("database")()
  if not dbA then print("No Database") return false end
  local db=comp.proxy(dbA)
  local now=computer.uptime()
  for a in pairs(comp.list("me_interface")) do
    if not W.working then break end
    local rules=W.rules[a]
    if rules then
      local me,its,seen=comp.proxy(a),{},{}
      local function push(it)
        local k=tostring(it.name)..":"..tostring(it.damage)..":"..tostring(it.label)
        if not seen[k] then
          seen[k]=true
          its[#its+1]={label=it.label,name=it.name,damage=it.damage,size=it.size or 0,key=k}
        end
      end

      local h=W.hot[a]
      local doFull=(not h) or ((#h.L+#h.I)<9) or ((now-(W.lastFull[a] or 0))>=30)
      local scanL=doFull and rules.whitelist.labels or h.L
      local scanI=doFull and rules.whitelist.ids or h.I
      local newH=doFull and {L={},I={}} or nil

      for _,l in ipairs(scanL) do
        if not W.working then break end
        if queryLabel(me,l,rules,push) and doFull then newH.L[#newH.L+1]=l end
      end
      for _,id in ipairs(scanI) do
        if not W.working then break end
        if queryId(me,id,rules,push) and doFull then newH.I[#newH.I+1]=id end
      end

      if not W.working then break end
      if doFull then W.hot[a]=newH; W.lastFull[a]=computer.uptime() end

      if #rules.logicals>0 then
        LE.setComponent(LE.COMPONENT_NAME.ME,me)
        for _,rl in ipairs(rules.logicals) do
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
