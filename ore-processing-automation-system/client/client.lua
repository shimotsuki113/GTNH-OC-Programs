local component=require("component")
local computer=require("computer")
local serialization=require("serialization")
local modem=component.modem
local config=require("config")

local filter=false
local MIN_SLEEP=math.max(config.client.sleepTick or 2,2)
local MAX_SLEEP=math.min(config.client.maxSleepTime or 20,25)
local sleepTime=MIN_SLEEP
local runningFlag=true

modem.open(config.network.port)
local worker,commands={},{}

local function sendMessage(addr,port,tbl)
  modem.send(addr,port,serialization.serialize(tbl))
end

local function sendAck(addr,port,msg,seq)
  sendMessage(addr,port,{name="showMessage",data=msg,seq=seq})
end

local function handleSignal(t,from,port,msg)
  if t=="modem_message" and from~=modem.address and msg then
    local m,err=serialization.unserialize(msg)
    if not m then print(err)
    elseif m.name and commands[m.name] then pcall(commands[m.name],from,port,m) end
  end
end

local function pullModem(timeout)
  local t,_,from,port,_,msg=computer.pullSignal(timeout)
  handleSignal(t,from,port,msg)
end

-- 一次性排空所有积压的网卡事件，绝不积压主控指令
local function drainModem()
  while true do
    local t,_,from,port,_,msg=computer.pullSignal(0)
    if not t then break end
    handleSignal(t,from,port,msg)
  end
end

local function sleep(dur)
  local endT=computer.uptime()+(dur or MIN_SLEEP)
  while runningFlag and computer.uptime()<endT do
    local dt=math.min(0.2,endT-computer.uptime())
    if dt>0 then pullModem(dt) end
  end
end

local PATS={
  "^粗(.+)矿石$","^粉碎的(.+)矿石$","^洗净的(.+)矿石$","^离心(.+)矿石$","^(.+)矿石$",
  "^粉碎的(.+)蕴魔石$","^洗净的(.+)蕴魔石$","^离心(.+)蕴魔石$","^(.+)蕴魔石$",
  "^精研(.+)矿砂$","^洗净的(.+)矿砂$","^离心(.+)矿砂$","^含杂(.+)矿砂$","^洁净(.+)矿砂$",
  "^(.+)矿沙砾$","^含杂(.+)魔晶粉$","^洁净(.+)魔晶粉$","^含杂(.+)粉$","^洁净(.+)粉$",
  "^Raw (.+) Sand Ore$","^Raw (.+) Ore$","^Purified Crushed (.+) Ore$","^Centrifuged Crushed (.+) Ore$",
  "^Crushed (.+) Ore$","^Ground (.+) Ore$","^Purified (.+) Ore$","^Centrifuged (.+) Ore$",
  "^(.+) Gravel Ore$","^(.+) Infused Stone$","^(.+) Ore$",
  "^Impure Pile of (.+) Dust$","^Purified Pile of (.+) Dust$","^Impure Pile of (.+)$","^Purified Pile of (.+)$",
  "^Impure (.+) Dust$","^Purified (.+) Dust$"
}

local function extractOre(it)
  local lbl=it and it.label
  if type(lbl)~="string" then return nil end
  for _,p in ipairs(PATS) do local m=string.match(lbl,p); if m and m~="" then return m end end
  local nm=tostring(it.name or "")
  local okDust=(nm=="gregtech:gt.metaitem.01" and (it.damage or 0)>=2000 and (it.damage or 0)<3000)
    or string.find(nm,"bwMetaGenerateddust",1,true) or string.find(nm,"miscutils:itemDust",1,true)
  if okDust then
    local m=string.match(lbl,"^(.+)粉$") or string.match(lbl,"^(.+) Dust$")
    if m and m~="" then return m end
  end
  return nil
end

function commands.getInterfaces(from,port,m)
  local ifs={}
  for a in pairs(component.list("me_interface")) do table.insert(ifs,a) end
  sendMessage(from,port,{name="registerInterfaces",data=ifs,seq=m.seq})
end

function commands.getAeOres(from,port,m)
  local counts={}
  local function handle(it)
    if it and (it.size or 0)>0 then
      local o=extractOre(it)
      if o then counts[o]=(counts[o] or 0)+(it.size or 0) end
    end
  end
  for a in pairs(component.list("me_interface")) do
    local me=component.proxy(a)
    -- 严禁调用 me.allItems()（避免 OC NetworkContents.postChange 引发 AE2 ItemList 重入崩服）
    local ok,its=pcall(me.getItemsInNetwork)
    if ok and type(its)=="table" then for _,it in ipairs(its) do handle(it) end end
    break
  end
  local list={}
  for o,c in pairs(counts) do table.insert(list,{n=o,c=c}) end
  table.sort(list,function(a,b) return a.c>b.c end)
  local out={}
  for i=1,math.min(#list,120) do table.insert(out,list[i]) end
  sendMessage(from,port,{name="aeOresResult",data=out,seq=m.seq})
end

function commands.setFilterStatus(from,port,m)
  filter=m.data.status
  if worker.setWorking then worker.setWorking(filter) end
  sleepTime=MIN_SLEEP
  print("筛选:",filter)
  if not m.silent then sendAck(from,port,filter and "on" or "off",m.seq) end
end

function commands.shutdown(from,port,m)
  runningFlag=false
  sendAck(from,port,"shutdown",m.seq)
end

function commands.updateRules(from,port,m)
  if worker.updateRules then worker.updateRules(m.data) end
  sendAck(from,port,"ok",m.seq)
end

function commands.updateFiles(from,port,m)
  local mode=m.data.append and "a" or "w"
  local f=io.open("/home/"..m.data.fileName,mode)
  if f then
    f:write(m.data.content); f:flush(); f:close()
    if not m.data.more then print("updated:"..m.data.fileName) end
    sendAck(from,port,"ok",m.seq)
    if m.data.reboot then os.sleep(0.5); computer.shutdown(true) end
  end
end

local function main()
  if filter and worker.work then
    worker.setWorking(filter)
    if worker.work() then sleepTime=MIN_SLEEP
    else sleepTime=math.min(sleepTime*2,MAX_SLEEP) end
  end
  sleep(sleepTime)
end

local f=io.open("/home/client/worker.lua")
if f then
  f:close()
  worker=require("client.worker")
  worker.onYield=drainModem
end

print("Client 已启动 (高性能模式)")
while runningFlag do main() end
