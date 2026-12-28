-- GTNH 2.9.0 三合一硅岩线 (普通硅岩 + 富集硅岩 + 超能硅岩) 通用 OC 单步样板调度配置
-- 放到与硅岩子网相连的 OC 电脑 /home/naq_config.lua
--
-- 说明：
-- 1. 碎冰 (Crushed Ice) 直连共享大型化学反应釜输入仓；水 (Water) 直接在共享大型化学反应釜装 1 个【蓄水仓（无限水仓）】，均不进网、不写进样板。
-- 2. 免样板直抽区：1 台丹格特蒸馏厂(EV四重仓4槽正好全包: 废液/低纯硫酸超能硅岩/五氟化锑溶液/稀硫酸) + 1 台工业电解机(ME输出总线直抽: 氟石/氧化钠/硫酸镁) + 3 台独立中子活化器(中子传感器红石)。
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
    -- 三种混合物粉入口产物低于上限的这一比例时优先派单。0 关闭入口优先。
    inletLowFraction = 0.25,
    -- 屏幕刷新周期（秒）：与调度解耦，避免频繁重绘 GPU 拖慢调度
    uiInterval = 1.5,
    -- 至少保留几个空闲合成 CPU 不被占满（0 = 允许用满全部 CPU）
    keepFreeCpus = 0,
    -- 已隔离输入时，空余 CPU 可提前给同机不同配方下单。未隔离时设为 false。
    queueSameMachine = true,

    -- 总览页顶部“循环剂与关键库存水位监控”
    monitors = {
        { name = "P-507", type = "fluid", label = "P-507", low = 16000 },
        { name = "乙醚", type = "fluid", label = "Ether", low = 2000 },
        { name = "氟锑酸", type = "fluid", label = "Fluoroantimonic Acid", low = 12000 },
        { name = "锑粉", type = "item", label = "Antimony Dust", low = 8 },
        { name = "生石灰粉", type = "item", label = "Quicklime Dust", low = 40 },
        { name = "氢氧化钠粉", type = "item", label = "Sodium Hydroxide Dust", low = 64 },
        { name = "钠粉", type = "item", label = "Sodium Dust", low = 32 },
        { name = "氢氟酸", type = "fluid", label = "Hydrofluoric Acid", low = 12000 },
        { name = "氧化硅岩混合物粉", type = "item", label = "Naquadah Oxide Mixture Dust", low = 0 },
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
            name = "高纯硅岩溶液 -> 氧化硅岩粉 + P-507",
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
            name = "高纯富集硅岩溶液 -> 浓缩富集硅岩矿泥粉 + P-507",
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
            name = "低纯硅岩乳液 -> 低纯硅岩溶液 + 锑粉 + 氢氧化镓粉",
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
            name = "低纯硫酸超能硅岩粉 -> 低纯硫酸超能硅岩（流体）",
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
        -- 第二梯队 (20)：氟锑酸高效闭环（碎冰直连共享大型化学反应釜输入仓，不进网）
        -- =====================================================
        {
            id = "EBF-2",
            name = "三氟化钛粉 + 氢 -> 热钛锭 + 氢氟酸",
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
            name = "C24 锑粉 + 乙醚 + 氟 + 碎冰 -> 五氟化锑溶液",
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
            name = "C1 五氟化锑 + 氢氟酸 -> 氟锑酸",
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
            name = "C1 氢 + 氟 -> 氢氟酸",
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
            name = "C1 钙粉 + 氧 -> 生石灰粉",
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
            name = "硫酸钠粉 + 氢 -> 钠粉 + 硫酸",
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
            name = "C1 钠粉 + 水 -> 氢氧化钠粉 + 氢",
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
            name = "氧化硅岩粉 + 钠粉 -> 硅岩粉 + 氧化钠粉",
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
            name = "5000K 氧化硅岩粉 + 碳粉 -> 热硅岩锭",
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
            name = "7500K 硫酸富集硅岩粉 + 锌粉 -> 热富集硅岩锭",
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
            name = "9100K 硫酸超能硅岩粉 + 镁粉 -> 热超能硅岩锭",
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
            name = "低纯硅岩溶液 + P-507 -> 硅岩-精金溶液",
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
            name = "低纯磷酸超能硅岩粉 + 硫酸 -> 高纯超能硅岩溶液",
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
            name = "富氟废液 + 生石灰粉 -> 氟石粉 + 废液",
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
            name = "硫酸三元粉 + 氢 -> 三元金属粉 + 硫酸",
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
            name = "硫酸锌粉 + 氢 -> 锌粉 + 硫酸",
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
            name = "氢氧化镓粉 + 钠粉 -> 镓粉 + 氢氧化钠粉",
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
            name = "C2 磷酸铟粉 + 钙粉 + 铟蜂窝 -> 6 铟粉 + 磷酸三钙粉",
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
            name = "磷酸三钙粉 -> 钙粉 + 磷酸盐粉",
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
            name = "C1 氧化硅岩混合物粉 + 氟锑酸 -> 低纯硅岩乳液",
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
            name = "氧化富集硅岩混合物粉 + P-507 + 硫酸 -> 高纯富集硅岩溶液",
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
            name = "氧化超能硅岩混合物粉 + 磷酸 -> 低纯磷酸超能硅岩粉",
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
