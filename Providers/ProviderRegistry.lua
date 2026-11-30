local _, PCF = ...
PCF = type(PCF) == "table" and PCF or _G.PCF or {}
_G.PCF = PCF

PCF.ProviderRegistry = {}

local providers = {}

local PREFERRED_MAP = {
    TSM = "TradeSkillMaster",
    TRADESKILLMASTER = "TradeSkillMaster",
    AUCTIONATOR = "Auctionator",
    NATIVE = "Native",
}

local EXTERNAL_PROVIDER_NAMES = {
    TradeSkillMaster = true,
    Auctionator = true,
}

local EXTERNAL_FRESH_SECONDS = 21600 -- 6 hours

function PCF.ProviderRegistry.Register(name, priority, queryFunc)
    for i = #providers, 1, -1 do
        if providers[i].name == name then
            table.remove(providers, i)
        end
    end
    table.insert(providers, { name = name, priority = priority, query = queryFunc })
    table.sort(providers, function(a, b) return a.priority < b.priority end)
end

local function CacheExternalProviderPrice(providerName, itemId, price, externalTimestamp, externalCount)
    if not EXTERNAL_PROVIDER_NAMES[providerName] or not itemId or not price or price <= 0 then
        return
    end
    if not PCF_DB or not PCF_DB.prices then
        return
    end
    if PCF_DB.settings and PCF_DB.settings.enableSniffExternalAddons == false then
        return
    end

    local now = time()
    local hasValidExternalTs = type(externalTimestamp) == "number" and externalTimestamp > 0 and externalTimestamp <= (now + 60)
    local existing = PCF_DB.prices[itemId]
    local itemTimestamp = hasValidExternalTs
        and math.floor(externalTimestamp)
        or (existing and type(existing.lastUpdated) == "number" and existing.lastUpdated > 0 and existing.lastUpdated)
        or now
    local flooredPrice = math.floor(price)
    local hasValidCount = type(externalCount) == "number" and externalCount > 0
    local resolvedCount = hasValidCount
        and math.floor(externalCount)
        or (existing and type(existing.count) == "number" and existing.count > 0 and existing.count)
        or 1

    if not existing
        or existing.minBuyout ~= flooredPrice
        or (hasValidCount and existing.count ~= resolvedCount)
        or (hasValidExternalTs and existing.lastUpdated ~= itemTimestamp)
        or (now - (existing.lastUpdated or 0)) >= 3600
    then
        if existing then
            existing.minBuyout = flooredPrice
            existing.minBid = flooredPrice
            existing.lastUpdated = itemTimestamp
            existing.count = resolvedCount
            existing.source = "PCF Sniff"
        else
            PCF_DB.prices[itemId] = {
                minBuyout = flooredPrice,
                minBid = flooredPrice,
                lastUpdated = itemTimestamp,
                count = resolvedCount,
                source = "PCF Sniff",
            }
        end

        if hasValidExternalTs and (now - itemTimestamp) <= EXTERNAL_FRESH_SECONDS then
            if PCF.MeshSync and PCF.MeshSync.MarkDirty then
                PCF.MeshSync.MarkDirty(itemId)
            end
        end
    end
end

local function IsSecret(val)
    if val == nil then return false end
    if PCF and PCF.IsSecret then
        return PCF.IsSecret(val)
    end
    if _G.issecretvalue then
        local ok, isSec = pcall(_G.issecretvalue, val)
        if ok and isSec then
            return true
        end
    end
    if _G.canaccessvalue then
        local ok, canAccess = pcall(_G.canaccessvalue, val)
        if ok and not canAccess then
            return true
        end
    end
    return false
end

local function IsNonAuctionableBindType(bindType)
    if type(bindType) ~= "number" or IsSecret(bindType) then
        return false
    end
    local itemBind = _G.Enum and _G.Enum.ItemBind
    local bindOnAcquire = (itemBind and itemBind.OnAcquire) or _G.LE_ITEM_BIND_ON_ACQUIRE or 1
    local bindQuest = (itemBind and itemBind.Quest) or _G.LE_ITEM_BIND_QUEST or 4
    if bindType == bindOnAcquire or bindType == bindQuest or bindType == 5 then
        return true
    end
    if bindType == 7 or bindType == 8 or bindType == 9 then
        return true
    end
    if itemBind then
        if (itemBind.ToBnetAccount and bindType == itemBind.ToBnetAccount)
            or (itemBind.ToWoWAccount and bindType == itemBind.ToWoWAccount)
            or (itemBind.ToBnetAccountUntilEquipped and bindType == itemBind.ToBnetAccountUntilEquipped)
        then
            return true
        end
    end
    return false
end

local function QueryBindTypeTarget(target)
    if not target or IsSecret(target) then
        return nil, false
    end

    if _G.C_Item and _G.C_Item.GetItemInfo then
        local ok, itemName, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(_G.C_Item.GetItemInfo, target)
        if ok and itemName ~= nil and not IsSecret(itemName) then
            if type(bindType) == "number" and not IsSecret(bindType) then
                return bindType, true
            end
            return nil, true
        end
    end

    if _G.GetItemInfo then
        local ok, itemName, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(_G.GetItemInfo, target)
        if ok and itemName ~= nil and not IsSecret(itemName) then
            if type(bindType) == "number" and not IsSecret(bindType) then
                return bindType, true
            end
            return nil, true
        end
    end

    return nil, false
end

local function IsBindOnPickup(itemLink, itemId)
    local bindType, found = QueryBindTypeTarget(itemId)
    if bindType == nil and itemLink and itemLink ~= itemId then
        local linkBindType, linkFound = QueryBindTypeTarget(itemLink)
        if linkBindType ~= nil then
            bindType = linkBindType
        end
        found = found or linkFound
    end

    if not found and itemId and not IsSecret(itemId) and _G.C_Item and type(_G.C_Item.RequestLoadItemDataByID) == "function" then
        pcall(_G.C_Item.RequestLoadItemDataByID, itemId)
    end

    return IsNonAuctionableBindType(bindType)
end

PCF.ProviderRegistry.IsBindOnPickup = IsBindOnPickup

local function GetVendorPrice(itemLink, itemId)
    local target = itemId or itemLink
    if not target then return nil end

    if C_Item and C_Item.GetItemInfo then
        local vendorPrice = select(11, C_Item.GetItemInfo(target))
        if vendorPrice and vendorPrice > 0 then
            return vendorPrice
        end
    end

    if GetItemInfo then
        local vendorPrice = select(11, GetItemInfo(target))
        if vendorPrice and vendorPrice > 0 then
            return vendorPrice
        end
    end

    return nil
end

PCF.ProviderRegistry.GetVendorPrice = GetVendorPrice

function PCF.ProviderRegistry.ResolveAHPrice(itemLink, itemId)
    local preferred = PCF_DB and PCF_DB.settings and PCF_DB.settings.preferredProvider
    local preferredName = preferred and PREFERRED_MAP[preferred:upper()]

    if preferredName then
        for _, provider in ipairs(providers) do
            if provider.name == preferredName then
                local price, source, timestamp, count = provider.query(itemLink, itemId)
                if price and price > 0 then
                    CacheExternalProviderPrice(provider.name, itemId, price, timestamp, count)
                    return price, source, timestamp
                end
            end
        end
    end

    for _, provider in ipairs(providers) do
        local price, source, timestamp, count = provider.query(itemLink, itemId)
        if price and price > 0 then
            CacheExternalProviderPrice(provider.name, itemId, price, timestamp, count)
            return price, source, timestamp
        end
    end

    return nil, nil, nil
end

function PCF.ProviderRegistry.ResolvePrice(itemLink, itemId)
    local ahPrice, ahSource, ahTimestamp = PCF.ProviderRegistry.ResolveAHPrice(itemLink, itemId)
    if ahPrice and ahPrice > 0 then
        return ahPrice, ahSource, ahTimestamp
    end

    -- Fallback: Vendor Sell Price (Priority 40)
    local vendorPrice = GetVendorPrice(itemLink, itemId)
    if vendorPrice and vendorPrice > 0 then
        return vendorPrice, "Vendor Base", nil
    end

    return nil, "No Data", nil
end
