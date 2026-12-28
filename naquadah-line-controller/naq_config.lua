-- GTNH 2.9.0 三合一硅岩线 (普通硅岩 + 富集硅岩 + 超能硅岩) 通用 OC 单步样板调度配置
-- 放到与硅岩子网相连的 OC 电脑 /home/naq_config.lua
--
-- 说明：
-- 1. 碎冰 (Crushed Ice) 直连共享化反输入仓；水 (Water) 直接在共享化反装 1 个【蓄水仓（无限水仓）】，均不进网、不写进样板。
-- 2. 免样板直抽区：1 台丹戈特蒸馏塔(EV四重仓4槽正好全包: 废液/低质超能液/五氟化锑液/稀硫酸) + 1 台大电解机(ME输出总线直抽: 萤石/氧化钠/硫酸镁) + 3 台独立中子活化器(中子传感器红石)。
-- 3. 子网内全闭环自循环：P-507、乙醚、锑粉、生石灰、钠粉、氢氧化钠(富集线)、氢氟酸、钙粉、锌粉 全部自循环！
-- 4. 三条入口默认开启。默认关闭 LCR-12、EBF-3、EBF-4、EBF-5，需转粉或烧锭时在触屏开启。

return {
    -- 调度检查间隔（秒）。满载时先查 CPU 总表，空出名额时重新核对任务和库存。
    interval = 0.4,
    -- 正常目标批量下限与凑批等待秒数（可在单条规则中覆盖）。不足时到期按实有原料发单。
    minBatch = 8,
    batchWaitSeconds = 4,
    -- 每单目标秒数，调节范围 minBatch 到 maxBatch。0 关闭时间调节。
    targetJobSeconds = 20,
    -- 三种土粉入口产物低于上限的这一比例时优先派单。0 关闭入口优先。
    inletLowFraction = 0.25,
    -- 屏幕刷新周期（秒）：与调度解耦，避免频繁重绘 GPU 拖慢调度
    uiInterval = 1.5,
    -- 至少保留几个空闲合成 CPU 不被占满（0 = 允许用满全部 CPU）
    keepFreeCpus = 0,
    -- 已隔离输入时，空余 CPU 可提前给同机不同配方下单。未隔离时设为 false。
    queueSameMachine = true,

    -- 总览页顶部“循环剂与关键库存水位监控”
    monitors = {
        { name = "P-507 (闭环)", type = "fluid", label = "P-507", low = 16000 },
        { name = "乙醚 (闭环)", type = "fluid", label = "Ether", low = 2000 },
        { name = "氟锑酸", type = "fluid", label = "Fluoroantimonic Acid", low = 12000 },
        { name = "锑粉 (闭环)", type = "item", label = "Antimony Dust", low = 8 },
        { name = "生石灰 (闭环)", type = "item", label = "Quicklime Dust", low = 40 },
        { name = "NaOH (循环)", type = "item", label = "Sodium Hydroxide Dust", low = 64 },
        { name = "钠粉 (闭环)", type = "item", label = "Sodium Dust", low = 32 },
        { name = "氢氟酸 HF", type = "fluid", label = "Hydrofluoric Acid", low = 12000 },
        { name = "硅岩土", type = "item", label = "Naquadah Oxide Mixture Dust", low = 0 },
    },

    -- =====================================================================
    -- 配方调度规则表（priority 越小优先级越高：10循环回收 > 20酸液 > 30中下游 > 40副产 > 50入口）
    -- 字段说明：
    --   id       : 唯一编号
    --   name     : 界面中文名
    --   enable   : 是否默认启用（可先开普通硅岩，建好其余线后在触屏一键启用）
    --   machine  : 可选，默认取 id 中横线前的机器编号。优先为不同机器各派一单。
    --   priority : 初始优先级（越小越先执行），同机每让出一单临时减 10，提交后复位
    --   output   : 该单步样板的【主产物】英文名（流体样板自动兼容 "Drop of xxx"）
    --   maxBatch : 单个 AE 请求的批次硬上限
    --   inputs   : 触发所需原料 { type="item"|"fluid", label="英文名", perBatch=单批耗量, reserve=保底留存(可选) }
    --   stopIf   : 可选上限条件 { type="item"|"fluid", label="英文名", max=达到此值则停产, perBatch=监控产物单批产量(可选) }
    -- =====================================================================
    rules = {
        -- =====================================================
        -- 第一梯队 (10)：循环剂回收最优先（防止 P-507 / 乙醚 / 锑 被吃干）
        -- =====================================================
        {
            id = "AUTO-1",
            name = "高压釜: 硅岩富液 -> 氧化硅岩 + 回收P507",
            enable = true,
            priority = 10,
            output = "Naquadahine Dust",
            maxBatch = 64,
            inputs = {
                { type = "fluid", label = "Naquadah-Rich Solution", perBatch = 5000 },
                { type = "item",  label = "Sodium Hydroxide Dust",  perBatch = 27 },
            },
        },
        {
            id = "AUTO-2",
            name = "高压釜: 富集富液 -> 浓缩泥 + 回收P507",
            enable = true,
            priority = 10,
            output = "Concentrated Enriched-Naquadah Sludge Dust",
            maxBatch = 64,
            inputs = {
                { type = "fluid", label = "Enriched-Naquadah-Rich Solution", perBatch = 10000 },
                { type = "item",  label = "Sodium Hydroxide Dust",           perBatch = 60 },
            },
        },
        {
            id = "CENT-1",
            name = "大离心: 低质乳液 -> 低质液 + 回收锑粉/镓",
            enable = true,
            priority = 11,
            output = { "Low Quality Naquadah Solution", "Gallium Hydroxide Dust", "Antimony Dust" },
            maxBatch = 64,
            inputs = {
                { type = "fluid", label = "Low Quality Naquadah Emulsion", perBatch = 10000 },
                { type = "item",  label = "Sodium Hydroxide Dust",         perBatch = 27 },
            },
        },
        {
            id = "LCR-7",
            name = "化反: 劣质硫酸超能硅岩 -> 低质液(去蒸馏回P507)",
            enable = true,
            priority = 12,
            output = "Low Quality Naquadria Sulphate", -- fluid: lowQualityNaquadriaSolution
            maxBatch = 64,
            inputs = {
                { type = "item",  label = "Low Quality Naquadria Sulphate Dust", perBatch = 3 },
                { type = "fluid", label = "P-507",                               perBatch = 500, reserve = 4000 },
            },
        },

        -- =====================================================
        -- 第二梯队 (20)：氟锑酸高效闭环（碎冰直连共享化反输入仓，不进网）
        -- =====================================================
        {
            id = "EBF-2",
            name = "高炉: 三氟化钛还原 -> 热钛锭 + 回收HF",
            enable = true,
            priority = 20,
            output = "Hot Titanium Ingot",
            maxBatch = 128,
            inputs = {
                { type = "item",  label = "Titanium Trifluoride Dust", perBatch = 4 },
                { type = "fluid", label = "Hydrogen",                  perBatch = 3000 },
            },
        },
        {
            id = "LCR-1",
            name = "化反(C24): 锑+乙醚+氟(+直连碎冰) -> 五氟化锑液",
            enable = true,
            priority = 21,
            output = "Antimony Pentafluoride Solution",
            maxBatch = 32,
            inputs = {
                { type = "item",  label = "Antimony Dust", perBatch = 8 },
                { type = "fluid", label = "Ether",         perBatch = 1000 },
                { type = "fluid", label = "Fluorine",      perBatch = 40000 },
            },
            stopIf = { type = "fluid", label = "Antimony Pentafluoride", max = 256000 },
        },
        {
            id = "LCR-2",
            name = "化反(C1): 五氟化锑 + HF -> 氟锑酸",
            enable = true,
            priority = 22,
            output = "Fluoroantimonic Acid",
            maxBatch = 64,
            inputs = {
                { type = "fluid", label = "Antimony Pentafluoride", perBatch = 1000 },
                { type = "fluid", label = "Hydrofluoric Acid",      perBatch = 1000 },
            },
            stopIf = { type = "fluid", label = "Fluoroantimonic Acid", max = 512000 },
        },
        {
            id = "LCR-16",
            name = "化反(C1): 氢 + 氟 -> 补充氢氟酸 HF",
            enable = true,
            priority = 23,
            output = "Hydrofluoric Acid",
            maxBatch = 128,
            inputs = {
                { type = "fluid", label = "Hydrogen", perBatch = 1000 },
                { type = "fluid", label = "Fluorine", perBatch = 1000 },
            },
            stopIf = { type = "fluid", label = "Hydrofluoric Acid", max = 256000 },
        },
        {
            id = "LCR-13",
            name = "化反(C1): 钙 + 氧 -> 回收生石灰 (萤石闭环)",
            enable = true,
            priority = 24,
            output = "Quicklime Dust",
            maxBatch = 128,
            inputs = {
                -- 留 12 个钙粉给 LCR-11 还原磷酸铟，其余钙全部转回生石灰
                { type = "item",  label = "Calcium Dust", perBatch = 1, reserve = 12 },
                { type = "fluid", label = "Oxygen",       perBatch = 1000 },
            },
            stopIf = { type = "item", label = "Quicklime Dust", max = 2048 },
        },
        {
            id = "LCR-14",
            name = "化反: 硫酸钠 + 氢 -> 回收钠粉 + 硫酸",
            enable = true,
            priority = 25,
            -- LCR-8、LCR-9 也产硫酸。优先请求钠粉，避免 AE 改用其他回收配方。
            output = { "Sodium Dust", "Sulfuric Acid" },
            maxBatch = 128,
            inputs = {
                { type = "item",  label = "Sodium Sulfate Dust", perBatch = 7 },
                { type = "fluid", label = "Hydrogen",            perBatch = 2000 },
            },
        },
        {
            id = "LCR-15",
            name = "化反(C1): 钠(+蓄水仓) -> 回收NaOH + 氢",
            enable = true,
            priority = 26,
            output = "Sodium Hydroxide Dust",
            maxBatch = 128,
            inputs = {
                -- 留 12 个钠粉给 LCR-10 还原氢氧化镓，其余钠全转成 NaOH
                { type = "item", label = "Sodium Dust", perBatch = 1, reserve = 12 },
            },
            stopIf = { type = "item", label = "Sodium Hydroxide Dust", max = 2048 },
        },

        -- =====================================================
        -- 第三梯队 (30)：三线主干中下游（LuV默认不烧热锭：普通硅岩化反出粉，富集/超能保留半成品粉）
        -- =====================================================
        {
            id = "LCR-12",
            name = "[可选-转粉] 化反: 氧化硅岩(NqO2) + 钠 -> 硅岩粉 + 氧化钠",
            enable = false, -- 默认停在 NqO2 (氧化硅岩粉) 方便做掺杂单晶硅；需要转硅岩粉时在触屏开启
            priority = 30,
            output = "Naquadah Dust",
            maxBatch = 16,
            inputs = {
                { type = "item", label = "Naquadahine Dust", perBatch = 3 },
                { type = "item", label = "Sodium Dust",      perBatch = 4 },
            },
        },
        {
            id = "EBF-3",
            name = "[可选-烧锭] 高炉(5000K): 氧化硅岩(NqO2) + 碳 -> 热硅岩锭",
            enable = false, -- 默认停在 NqO2 (氧化硅岩粉)；需要烧热硅岩锭时在触屏开启
            priority = 30,
            output = "Hot Naquadah Ingot",
            maxBatch = 16,
            inputs = {
                { type = "item", label = "Naquadahine Dust", perBatch = 3 },
                { type = "item", label = "Carbon Dust",      perBatch = 1 },
            },
        },
        {
            id = "EBF-4",
            name = "[默认禁用] 高炉(7500K): 硫酸富集硅岩 + 锌 -> 热富集硅岩锭",
            enable = false, -- 默认禁用，保留半成品【硫酸富集硅岩粉】；需要烧锭时在触屏一键启用
            priority = 30,
            output = "Hot Enriched Naquadah Ingot",
            maxBatch = 128,
            inputs = {
                { type = "item", label = "Enriched-Naquadah Sulphate Dust", perBatch = 11 },
                { type = "item", label = "Zinc Dust",                       perBatch = 2 },
            },
        },
        {
            id = "EBF-5",
            name = "[待9100K线圈] 高炉: 硫酸超能硅岩 + 镁 -> 热超能硅岩锭",
            enable = false, -- LuV 唯一无法烧的配方，默认关闭并保留半成品【硫酸超能硅岩粉】
            priority = 30,
            output = "Hot Naquadria Ingot",
            maxBatch = 128,
            inputs = {
                { type = "item", label = "Naquadria Sulphate Dust", perBatch = 11 },
                { type = "item", label = "Magnesium Dust",          perBatch = 2 },
            },
        },
        {
            id = "LCR-3",
            name = "化反: 低质硅岩液 + P507 -> 硅岩精金液",
            enable = true,
            priority = 32,
            output = { "Naquadah-Adamantium Solution", "Fluorine-Rich Waste Liquid" },
            maxBatch = 32,
            inputs = {
                { type = "fluid", label = "Low Quality Naquadah Solution", perBatch = 36000 },
                { type = "fluid", label = "P-507",                         perBatch = 4000 },
            },
            -- 防止中子活化器来不及消化导致溶液堆积
            stopIf = { type = "fluid", label = "Naquadah-Adamantium Solution", max = 480000 },
        },
        {
            id = "LCR-6",
            name = "化反: 劣质磷酸超能硅岩 + 硫酸 -> 超能硅岩富液",
            enable = true,
            priority = 32,
            output = { "Naquadria-Rich Solution", "Barite Dust" },
            maxBatch = 32,
            inputs = {
                { type = "item",  label = "Low Quality Naquadria Phosphate Dust", perBatch = 10 },
                { type = "fluid", label = "Sulfuric Acid",                        perBatch = 30000 },
            },
            stopIf = { type = "fluid", label = "Naquadria-Rich Solution", max = 360000 },
        },

        -- =====================================================
        -- 第四梯队 (40)：副产处理与废液中和（清空副产回主网）
        -- =====================================================
        {
            id = "LCR-4",
            name = "化反: 含氟废液 + 生石灰 -> 废液 + 萤石",
            enable = true,
            priority = 40,
            output = { "Fluorspar Dust", "Waste Liquid" },
            maxBatch = 128,
            inputs = {
                { type = "fluid", label = "Fluorine-Rich Waste Liquid", perBatch = 1500 },
                { type = "item",  label = "Quicklime Dust",             perBatch = 40 },
            },
        },
        {
            id = "LCR-8",
            name = "化反: 硫酸凯金 + 氢 -> 凯金粉 + 回收硫酸",
            enable = true,
            priority = 41,
            output = "Trinium Dust",
            maxBatch = 128,
            inputs = {
                { type = "item",  label = "Trinium Sulphate Dust", perBatch = 6 },
                { type = "fluid", label = "Hydrogen",              perBatch = 2000 },
            },
        },
        {
            id = "LCR-9",
            name = "化反: 硫酸锌 + 氢 -> 回收锌粉 + 硫酸",
            enable = true,
            priority = 41,
            output = "Zinc Dust",
            maxBatch = 128,
            inputs = {
                { type = "item",  label = "Zinc Sulfate Dust", perBatch = 6 },
                { type = "fluid", label = "Hydrogen",          perBatch = 2000 },
            },
        },
        {
            id = "LCR-10",
            name = "化反: 氢氧化镓 + 钠 -> 镓粉 + 回收NaOH",
            enable = true,
            priority = 42,
            output = "Gallium Dust",
            maxBatch = 128,
            inputs = {
                { type = "item", label = "Gallium Hydroxide Dust", perBatch = 7 },
                { type = "item", label = "Sodium Dust",            perBatch = 3 },
            },
        },
        {
            id = "LCR-11",
            name = "化反(C2-3倍铟): 磷酸铟 + 钙 + 铟蜂窝 -> 6铟粉 + 磷酸三钙",
            enable = true,
            priority = 42,
            output = "Indium Dust",
            maxBatch = 128,
            inputs = {
                { type = "item", label = "Indium Phosphate Dust", perBatch = 12 },
                { type = "item", label = "Calcium Dust",          perBatch = 3 },
                { type = "item", label = "Indium Comb",           perBatch = 8 },
            },
        },
        {
            id = "CENT-3",
            name = "大离心: 磷酸三钙 -> 回收钙粉 + 磷酸根",
            enable = true,
            priority = 43,
            output = { "Phosphate Dust", "Calcium Dust" },
            maxBatch = 128,
            inputs = {
                { type = "item", label = "Tricalcium Phosphate Dust", perBatch = 5 },
            },
        },

        -- =====================================================
        -- 三条入口：低水位优先补料，水位正常时按第五梯队 (50) 参与调度。
        -- =====================================================
        {
            id = "EBF-1",
            name = "入口1[高炉C1]: 硅岩土 + 氟锑酸 -> 低质硅岩乳液",
            enable = true,
            priority = 50,
            output = { "Low Quality Naquadah Emulsion", "Titanium Trifluoride Dust" },
            maxBatch = 64,
            inputs = {
                { type = "item",  label = "Naquadah Oxide Mixture Dust", perBatch = 2 },
                { type = "fluid", label = "Fluoroantimonic Acid",        perBatch = 3000, reserve = 6000 },
            },
            stopIf = { type = "fluid", label = "Low Quality Naquadah Emulsion", max = 256000 },
        },
        {
            id = "LCR-5",
            name = "入口2[化反]: 富集硅岩土 + P507 + 硫酸 -> 富集富液",
            enable = true,
            priority = 51,
            output = { "Enriched-Naquadah-Rich Solution", "Trinium Sulphate Dust" },
            maxBatch = 64,
            inputs = {
                { type = "item",  label = "Enriched-Naquadah Oxide Mixture Dust", perBatch = 4 },
                { type = "fluid", label = "P-507",                                perBatch = 1000, reserve = 8000 },
                { type = "fluid", label = "Sulfuric Acid",                        perBatch = 18000 },
            },
            stopIf = { type = "fluid", label = "Enriched-Naquadah-Rich Solution", max = 256000 },
        },
        {
            id = "CENT-2",
            name = "入口3[双LuV仓大离心]: 超能硅岩土 + 磷酸 -> 劣质磷酸超能硅岩",
            enable = true,
            priority = 52,
            output = { "Low Quality Naquadria Phosphate Dust", "Indium Phosphate Dust" },
            maxBatch = 64,
            inputs = {
                { type = "item",  label = "Naquadria Oxide Mixture Dust", perBatch = 4 },
                { type = "fluid", label = "Phosphoric Acid",              perBatch = 4000 },
            },
            stopIf = { type = "item", label = "Low Quality Naquadria Phosphate Dust", max = 1024 },
        },
    }
}
