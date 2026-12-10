--[[
Usage:
    local cel = mods.crew_equipment_library
    local function TickShredderCuffs() --stub end
    local itemDef = {name="Shredder Cuffs", itemType=cels.TYPE_WEAPON, renderFunction=lwui.spriteRenderFunction("items/SpikedCuffs.png"), description="Looking sharp.  Extra damage in melee.", onTick=TickShredderCuffs}
    cel.insertItemDefinition(itemDef)
See buildBlueprintFromDefinition for more optional arguments.  Item images should be 30x30 pngs, and look better with at least some transparency.
]]

if (not mods) then mods = {} end
local cel = mods.crew_equipment_library
local cels = mods.crew_equipment_library_slots
local lwl = mods.lightweight_lua
local lwst = mods.lightweight_stable_time
local lwui = mods.lightweight_user_interface
local lwcco = mods.lightweight_crew_change_observer
local lwsil = mods.lightweight_self_indexing_list
local lwce = mods.lightweight_crew_effects
local lweb = mods.lightweight_event_broadcaster

lwce.RequestInitialization()

if not lwl then
    error("Lightweight Lua was not patched, or was patched after Crew Equipment Library.  Install it properly or face undefined behavior.")
end

--[[
Can't be in lwl as it adds a tab.
--Also note that due to how I've constructed this, items may stick around after the crew using them has died, so I need to make sure the calls don't error.
crew observer breaks sometimes and there's a memory leak, possibly in effects.
--]]

--#region --------------------------------------------------DEFINES----------------------
local TAG = "LW Crew Equips"
local function NOOP() end
local updateGui
local ENHANCEMENTS_TAB_NAME = "crew_enhancements"
local LAYER_TABBED_WINDOW = "TABBED_WINDOW"
local EQUIPMENT_SUBTAB_INDEX = 1
local EQUIPMENT_ICON_SIZE = 30
local GEX_CREW_ID = "GEX_crewId"
local ERROR_RENDER_FUNCTION = lwui.spriteRenderFunction("items/CEL_ERROR.png")

--local INVENTORY_BUTTON_PREFIX = "inventory_button_"
local NO_ITEM_SELECTED_TEXT = "--- None Selected ---"

local KEY_NUM_EQUIPS = "GEX_CURRENT_EQUIPMENT_TOTAL"
local KEY_EQUIPMENT_GENERATING_INDEX = "GEX_EQUIPMENT_GENERATING_INDEX_"
local KEY_EQUIPMENT_ASSIGNMENT = "GEX_EQUIPMENT_ASSIGNMENT_"

cel.ITEM_SOLD_EVENT = "ITEM_SOLD" --Value is the sold item.
cel.ITEM_OBTAINED_EVENT = "ITEM_OBTAINED" --Value is the obtained item.
local EVENT_LIST = {cel.ITEM_SOLD_EVENT, cel.ITEM_OBTAINED_EVENT}
local mListeners = {}
for _,event in ipairs(EVENT_LIST) do
    mListeners[event] = {}
end

local PITY_ITEM_MISS_CAP = 12
local KEY_PITY_ITEM_TRACKER = "PITY_ITEM_COUNTER"
local ITEM_DESTROYED_VALUE = -2

local CREW_LINE_Y_OFFSET = 2
local CREW_LINE_HEIGHT = 30
local CREW_LINE_Y_PADDING = 6
local CREW_LINE_PADDING = 4
local CREW_ROW_PADDING = 4
local CREW_LINE_NAME_WIDTH = 90
local CREW_LINE_TEXT_SIZE = 11
local TAB_TOP = 139
local sEquipmentTabTop = TAB_TOP + EQUIPMENT_ICON_SIZE


--Do not modify these, actually maybe add a copy getter or something.
cel.mNameToItemIndexTable = {}
cel.mItemList = lwsil.SelfIndexingList:new()

local mSetupFinished = false
local mCrewChangeObserver = lwcco.createCrewChangeObserver(lwl.filterOwnshipTrueCrew)
local mEquipmentPlayerVariableInterface = lwl.CreatePlayerVariableInterface("crew_equipment_library")
local mCrewListContainer
local mEquipmentGenerationTable = {}
local mSecretIndices = {}
local mTabbedWindow = ""
local mTab = 1
local mGlobal = Hyperspace.Global.GetInstance()
--Items must be added to this list when they are created or loaded
--todo what was this local?

local mItemsSoldValue = 0
local mItemsSold = 0

local mDescriptionHeader
local mDescriptionTextBox
local mInventoryButtons = {}

local inventoryRows = 5
local inventoryColumns = 6
--#endregion

local function fireEvent(eventName, value)
    local listenerList = mListeners[eventName]
    for _,listener in ipairs(listenerList) do
        listener.callback(value)
    end
end

local function itemTryUnequipPrevious(item)
    if item.assigned_slot ~= nil and item.assigned_slot >= 0 then
        --print("added from crew ", item.assigned_slot)
        local crewmem = lwl.getCrewById(item.assigned_slot)
        if crewmem then
            item.onRemove(item, crewmem)
        else
            lwl.logError(TAG, "Could not find crewmember with id "..item.assigned_slot)
        end
    end
end

local function generateStandardVisibilityFunction(tabName, subtabIndex)
    return function()
        --print(tabName, mTab, subtabIndex, mTabbedWindow)
        --return true
        return mTab == subtabIndex and mTabbedWindow == tabName
    end
end
local tabOneStandardVisibility = generateStandardVisibilityFunction(ENHANCEMENTS_TAB_NAME, EQUIPMENT_SUBTAB_INDEX)

local function buildItemBuilder(name, itemType, renderFunction, description, onCreate, onTick, onEquip, onRemove, onPersist, onLoad, onRender, sellValue, secret)
    local generating_index = #mEquipmentGenerationTable + 1
    if cel.mNameToItemIndexTable[name] then
        error("Equipment with name "..name.." already exists!  All items must have unique names for this library to work.")
    end
    cel.mNameToItemIndexTable[name] = generating_index
    if secret then
        table.insert(mSecretIndices, generating_index)
    end
    print("Added key", name, "value", cel.mNameToItemIndexTable[name])
    return function()
        local builtItem = lwui.buildItem(name, itemType, EQUIPMENT_ICON_SIZE, EQUIPMENT_ICON_SIZE,
                tabOneStandardVisibility, renderFunction, description, onCreate, onTick, onEquip, onRemove)
        builtItem.generating_index = generating_index
        builtItem.sellValue = sellValue
        builtItem.onPersist = onPersist
        builtItem.onLoad = onLoad
        builtItem.onRender = onRender
        fireEvent(cel.ITEM_OBTAINED_EVENT, builtItem)
        local shouldAppend = false
        if builtItem.assigned_slot ~= ITEM_DESTROYED_VALUE then --Item was removed on create
            cel.mItemList:append(builtItem)
            shouldAppend = true
        end
        --print("built item, item list now has ", mItemList.length)
        return builtItem, shouldAppend
    end
end
--#region ----------------------------------API----------------------------------------------------------
cel.itemTypeDistribution = {}



---@param itemDef table
---@return function
local function buildBlueprintFromDefinition(itemDef)
    --Required
    local name = lwl.setIfNil(itemDef.name, "FORGOT NAME!")
    local itemType = lwl.setIfNil(itemDef.itemType, cels.TYPE_WEAPON)
    local renderFunction = lwl.setIfNil(itemDef.renderFunction, ERROR_RENDER_FUNCTION)
    local description = lwl.setIfNil(itemDef.description, "FORGOT DESCRIPTION!")

    if cel.itemTypeDistribution[itemType] == nil then
        cel.itemTypeDistribution[itemType] = 1
    else
        cel.itemTypeDistribution[itemType] = cel.itemTypeDistribution[itemType] + 1
    end

    --Optional
    local onCreate = lwl.setIfNil(itemDef.onCreate, NOOP)
    local onTick = lwl.setIfNil(itemDef.onTick, NOOP)
    local onEquip = lwl.setIfNil(itemDef.onEquip, NOOP)
    local onRemove = lwl.setIfNil(itemDef.onRemove, NOOP)
    local onPersist = lwl.setIfNil(itemDef.onPersist, NOOP)
    local onRender = lwl.setIfNil(itemDef.onRender, NOOP)
    local onLoad = lwl.setIfNil(itemDef.onLoad, NOOP)
    local sellValue = lwl.setIfNil(itemDef.sellValue, 5)
    local secret = lwl.setIfNil(itemDef.secret, false)
    return buildItemBuilder(name, itemType, renderFunction, description, onCreate, onTick, onEquip, onRemove, onPersist, onLoad, onRender, sellValue, secret)
end

---Required fields: name, itemType, renderFunction, description.
---Optional fields: onCreate, onTick, onEquip, onRemove, onPersist, onLoad, sellValue, secret.
---@param itemDef table
function cel.insertItemDefinition(itemDef)
    table.insert(mEquipmentGenerationTable, buildBlueprintFromDefinition(itemDef))
end

---returns the first found lwui.InventoryButton with the given name item
---@param crewId number
---@param itemName string
---@return table|nil
function cel.getCrewButtonWithItem(crewId, itemName)
    for _, crewContainer in ipairs(mCrewListContainer.objects) do
        --print("checking row ", crewContainer[GEX_CREW_ID], ", total rows", #mCrewListContainer.objects)
        if (crewContainer[GEX_CREW_ID] == crewId) then
            --print("crew found, looking for button that has", itemName)
            for _, iButton in ipairs(crewContainer.objects) do
                --print("checking for buttons ", iButton.className, "against", lwui.classNames.INVENTORY_BUTTON)
                if (iButton.className == lwui.classNames.INVENTORY_BUTTON) then
                    --print("Item is", iButton.item)
                    if (iButton.item) then
                        --print("Name is", iButton.item.name, "checking against", itemName)
                        if iButton.item.name == itemName then
                            return iButton
                        end
                    end
                end
            end
        end
    end
end

---@param crewId number
---@param itemName string
---@return boolean
function cel.crewHasItem(crewId, itemName)
    local button = cel.getCrewButtonWithItem(crewId, itemName)
    return (button ~= nil)
end

---Returns a table of all equippment currently onboard.
---Doesn't work yet.
function cel.getCurrentEquipment()

    --get equipment from all crew, then get it from the inventory.
    --Alternatively, run a traverse of the entire inventory UI and return all item class objects.
end

---Returns a list of all items equiped to this crew member.
---@param crewmem Hyperspace.CrewMember
---@return table
local function getCrewEquipment(crewmem)
    local equipment = {}
    if not mCrewListContainer then
        --print("equipment not set up yet")
        return {}
    end
    for _, crewContainer in ipairs(mCrewListContainer.objects) do
        --print("checking row ", crewContainer[GEX_CREW_ID], "against ", crewmem.extend.selfId)
        if (crewContainer[GEX_CREW_ID] == crewmem.extend.selfId) then
            --print("crew found")
            for _, iButton in ipairs(crewContainer.objects) do
                --print("checking ", iButton.className, "against", lwui.classNames.INVENTORY_BUTTON)
                if (iButton.className == lwui.classNames.INVENTORY_BUTTON) then
                    --print("item is ", iButton.item)
                    if (iButton.item ~= nil) then
                        table.insert(equipment, iButton.item)
                    end
                end
            end
        end
    end
    return equipment
end

---Call when you have values that you need to save in your item's custom onPersist()
cel.persistEquipment = function()
    local numEquipment = cel.mItemList.length
    --print("persisting ", numEquipment, " items")
    mEquipmentPlayerVariableInterface.clearAll()
    local successes = 0
    for i=1,numEquipment do
        local equipment = cel.mItemList:get(i)
        if (equipment.assigned_slot == nil) then --todo this shouldn't be possible, I should find how this is happening.
            equipment.assigned_slot = -1
        end
        if (equipment.generating_index == nil) then
            print(TAG, "ERROR: Could not persist "..equipment.name..": incomplete values. Generating index:", equipment.generating_index, "Position:", equipment.assigned_slot)
            --deleteItem(nil, equipment) breaks badly
            --print(equipment.generating_index, equipment.assigned_slot)
        else
            successes = successes + 1
            --print("persisting ", equipment.name, " genIndx ", equipment.generating_index, " slot ", equipment.assigned_slot)
            mEquipmentPlayerVariableInterface.setVariable(successes, KEY_EQUIPMENT_GENERATING_INDEX, equipment.generating_index)
            mEquipmentPlayerVariableInterface.setVariable(successes, KEY_EQUIPMENT_ASSIGNMENT, equipment.assigned_slot)
            -- Hyperspace.playerVariables[KEY_EQUIPMENT_GENERATING_INDEX..successes] = equipment.generating_index
            -- Hyperspace.playerVariables[KEY_EQUIPMENT_ASSIGNMENT..successes] = equipment.assigned_slot
            equipment.onPersist(equipment, successes)
        end
    end
    -- Hyperspace.playerVariables[KEY_NUM_EQUIPS] = successes
    --print("persisted ", successes , " out of ", numEquipment) --So it says, but it keeps adding to the number of things the PVS thinks exist.
end

---Removes the given item, blanks out the given button.
---@param button table
---@param item table
function cel.deleteItem(button, item)
    itemTryUnequipPrevious(item)
    if item._index then
        cel.mItemList:remove(item._index)
    end
    if button then
        button.item = nil
    end
    item.assigned_slot = ITEM_DESTROYED_VALUE --destroyed
    cel.persistEquipment()
end

function cel.registerListener(eventName, callback)
    table.insert(mListeners[eventName], {callback=callback})
end
--#endregion ----------------------------------END API----------------------------------------------------------
--#region ----------------------------------INVENTORY FILTER FUNCTIONS----------------------------------------------------------
local function inventoryFilterFunctionAny(item)
    return true
end

local function generateStandardFilterFunction(itemType)
   return function(item)
       --print("checking ", item.name, item.itemType, "against", itemType)
       return (item ~= nil and item.itemType == itemType)
   end
end
--#endregion ----------------------------------END INVENTORY FILTER FUNCTIONS----------------------------------------------------------
--#region ----------------------------------ITEM STORAGE FUNCTIONS----------------------------------------------------------
--returns true if the item was able to be added, and false if there was no room.  Called when loading persisted inventory items or when obtaining new ones.
--todo I could make some buttons you can buy that don't get cleared upon starting a new run.  Final battle tension.
--todo Gift of Equipment, one random item, starts unlocked.  Greater boon, two random items.

local function resetPersistedValues()
    --Hyperspace.playerVariables[KEY_NUM_EQUIPS] = 0
    mEquipmentPlayerVariableInterface.clearAll()
end

local function clearIButton(iButton)
    if iButton == nil then return end
    iButton.item = nil
end

local function resetInventory()
    resetPersistedValues()
    --Clear persisted values, remove all items from crew and inventory.
    for _, iButton in ipairs(mInventoryButtons) do
        clearIButton(iButton)
    end
    
    for _, crewContainer in ipairs(mCrewListContainer.objects) do
        for _, iButton in ipairs(crewContainer.objects) do
            if (iButton.className == lwui.classNames.INVENTORY_BUTTON) then
                clearIButton(iButton)
            end
        end
    end
    cel.mItemList = lwsil.SelfIndexingList:new()
    mCrewListContainer.objects = {} --todo this removes starting crew, find a better way to do whatever this is.
end

--The first argument is unused, but needs to be there
local function trashItem(button, item) --From scrap it came, and to scrap it can return.
    Hyperspace.ships(0):ModifyScrapCount(item.sellValue, false)
    Hyperspace.Sounds:PlaySoundMix("buy", -1, false)
    mItemsSold = mItemsSold + 1
    mItemsSoldValue = mItemsSoldValue + item.sellValue
    fireEvent(cel.ITEM_SOLD_EVENT, item)
    cel.deleteItem(button, item)
end

--Does not remove item from previous location
local function addToInventory(item)
    if not item then return true end
    local oldSlotValue = item.assigned_slot
    for _, iButton in ipairs(mInventoryButtons) do
        if (iButton.addItem(item)) then --implicitly calls buttonAddInventory
            return true
        end
    end
    trashItem(nil, item)
    return false
end

local function buttonAddInventory(button, item)
    itemTryUnequipPrevious(item)
    item.assigned_slot = -1
    cel.persistEquipment()
end

local function getCrewRow(crewId)
    for _, crewContainer in ipairs(mCrewListContainer.objects) do
        --print("checking row ", crewContainer[GEX_CREW_ID])
        if (crewContainer[GEX_CREW_ID] == crewId) then
            return crewContainer
        end
    end
end

local function getCrewNametag(crewId)
    local crewContainer = getCrewRow(crewId)
    --look for the box that should hold the name.
    return crewContainer.objects[2] --TODO change if I reorder this.  Not a great solution overall.  All things should be uniquely identifyable in O(1) time.
end

--Id of crew to check, filter function to use, if you need only empty buttons.
local function getCrewButton(crewId, item, requireEmpty)
    local crewContainer = getCrewRow(crewId)
    --print("crew found, looking for button that can hold", item.itemType)
    for _, iButton in ipairs(crewContainer.objects) do
        --print("checking for buttons ", iButton.className)
        if (iButton.className == lwui.classNames.INVENTORY_BUTTON) then
            if (iButton.allowedItemsFunction(item)) then
                if requireEmpty then
                    if not iButton.item then
                        return iButton
                    end
                else
                    return iButton
                end
            end
        end
    end
    --error("GEX Could not find crew button!")
end

local function addToCrew(item, crewId) --find the button to add it to and call that.
    --print("addtocrew")
    --needs to iterate through all crew buttons.
    local requireEmpty = true
    local button = getCrewButton(crewId, item, requireEmpty)
    if not button then return false end
    --print("addtocrew found button", crewId, item.name)
    return button.addItem(item) --todo these two are failing with nil stuff
end

local function buttonAddToCrew(button, item)
    --print("buttonaddToCrew")
    itemTryUnequipPrevious(item)
    local crewmem = lwl.getCrewById(button[GEX_CREW_ID])
    if (item.fromLoad) then --Do the unequip that should have happened when we quit the game.
        item.fromLoad = nil
        item.onRemove(item, crewmem)
    end
    item.onEquip(item, crewmem)
    item.assigned_slot = button[GEX_CREW_ID]
    if mSetupFinished then
        Hyperspace.Sounds:PlaySoundMix("upgradeSystem", -1, false)
    end
    cel.persistEquipment()
    --print("added ", item.name, " to ", crewmem:GetName())
    --print("Button now contains", button.item.name)
end

local function loadPersistedEquipment()
    local numEquipment = mEquipmentPlayerVariableInterface.getCount()  --Hyperspace.playerVariables[KEY_NUM_EQUIPS]
    --print("loading ", numEquipment, " items")
    for i=1,numEquipment do
        local generationTableIndex = mEquipmentPlayerVariableInterface.getVariable(i, KEY_EQUIPMENT_GENERATING_INDEX) --Hyperspace.playerVariables[KEY_EQUIPMENT_GENERATING_INDEX..i]
        --print("index ", generationTableIndex)
        if generationTableIndex > 0 and generationTableIndex <= #mEquipmentGenerationTable then
            local item, shouldAppend = mEquipmentGenerationTable[generationTableIndex]() --todo harden this so it doesn't crash so easily if everything isn't exactly like it expects it.
            if item and shouldAppend then
                local position = mEquipmentPlayerVariableInterface.getVariable(i, KEY_EQUIPMENT_ASSIGNMENT)--Hyperspace.playerVariables[KEY_EQUIPMENT_ASSIGNMENT..i]
                --print("custom loading", item.name, i)
                item.onLoad(item, i)
                --print("loading ", item.name, " genIndx ", item.generating_index, " slot ", position)
                if position == nil then 
                    position = ITEM_DESTROYED_VALUE
                    item.assigned_slot = ITEM_DESTROYED_VALUE
                end
                if position == -1 then
                    addToInventory(item)
                else
                    item.fromLoad = true
                    if not addToCrew(item, position) then --really ugly fallback code
                        lwl.logError(TAG, "Failed to load item "..item.name.." into position "..position..", placing in inventory.")
                        if position then
                            item.onRemove(item, lwl.getCrewById(position))
                        end
                        addToInventory(item)
                    end
                end
            end
        else
            print("Invalid index "..generationTableIndex)
        end
    end
end
--#endregion ----------------------------------END ITEM STORAGE FUNCTIONS----------------------------------------------------------

--#region ----------------------------------GUI CREATION----------------------------------------------------------



local function buildInventoryContainer()
    local verticalContainer = lwui.buildVerticalContainer(655, sEquipmentTabTop, 300, 20, tabOneStandardVisibility, NOOP,
            {}, false, true, 7)
    for i=1,inventoryRows do
        local horizContainer = lwui.buildHorizontalContainer(0, 0, 100, CREW_LINE_HEIGHT, tabOneStandardVisibility, NOOP,
            {}, true, false, 7)
        for j=1,inventoryColumns do
            local buttonNum = ((i - 1) * inventoryRows) + j
            local button = lwui.buildInventoryButton(buttonNum, 0, 0, CREW_LINE_HEIGHT, CREW_LINE_HEIGHT,
                    tabOneStandardVisibility, lwui.inventoryButtonDefault,
                    inventoryFilterFunctionAny, buttonAddInventory, NOOP)
            horizContainer.addObject(button)
            table.insert(mInventoryButtons, button)
        end
        verticalContainer.addObject(horizContainer)
    end
    return verticalContainer
end

local function buildIButton(filterFunction, renderFunction, itemTypes, crewId)
    local standardButton = lwui.buildInventoryButton("", 0, CREW_LINE_Y_OFFSET, CREW_LINE_HEIGHT, CREW_LINE_HEIGHT,
        tabOneStandardVisibility, renderFunction, filterFunction, buttonAddToCrew, NOOP)
    standardButton[GEX_CREW_ID] = crewId
    return standardButton
end

local function inventoryButtonWeaponDefault(object)
    lwui.inventoryButtonCustomColors(object, Graphics.GL_Color(40/256, 9/256, 10/256, 1), Graphics.GL_Color(8.4/100, 1/100, 3.5/100, 1))
end

local function inventoryButtonArmorDefault(object)
    lwui.inventoryButtonCustomColors(object, Graphics.GL_Color(13/256, 15/256, 40/256, 1), Graphics.GL_Color(0/100, 0/100, 0/100, 1))
end

local function inventoryButtonToolDefault(object)
    lwui.inventoryButtonCustomColors(object, Graphics.GL_Color(1.3/100, 12.8/100, 4.1/100, 1), Graphics.GL_Color(.7/100, 6.7/100, 2/100, 1))
end


local function buildSingleButton(crewmem, buttonType)
    local object
    
    local crewId = crewmem.extend.selfId
    if buttonType == cels.TYPE_NONE then
        object = lwui.buildObject(0, CREW_LINE_Y_OFFSET, CREW_LINE_HEIGHT, CREW_LINE_HEIGHT, tabOneStandardVisibility,
            lwui.inventoryButtonDefaultDisabled)
    elseif buttonType == cels.TYPE_WEAPON then
        object = buildIButton(generateStandardFilterFunction(buttonType),
            inventoryButtonWeaponDefault, buttonType, crewId)
    elseif buttonType == cels.TYPE_ARMOR then
        object = buildIButton(generateStandardFilterFunction(buttonType),
            inventoryButtonArmorDefault, buttonType, crewId)
    elseif buttonType == cels.TYPE_TOOL then
        object = buildIButton(generateStandardFilterFunction(buttonType),
            inventoryButtonToolDefault, buttonType, crewId)
    elseif buttonType == cels.TYPE_ANY then
        object = buildIButton(inventoryFilterFunctionAny, lwui.inventoryButtonFadedGayDefault, buttonType, crewId)
        object[GEX_CREW_ID] = crewId
    elseif buttonType == cels.TYPE_HALF_WIDTH_SPACER then
        object = lwui.buildObject(0, CREW_LINE_Y_OFFSET, (CREW_LINE_HEIGHT - CREW_LINE_PADDING) / 2, CREW_LINE_HEIGHT, tabOneStandardVisibility, NOOP)
    elseif buttonType == cels.TYPE_FULL_WIDTH_SPACER then
        object = lwui.buildObject(0, CREW_LINE_Y_OFFSET, CREW_LINE_HEIGHT, CREW_LINE_HEIGHT, tabOneStandardVisibility, NOOP)
    else
        error("GEX Unknown button type "..buttonType)
    end
    return object
end

local function buildCrewPortrait(crewmemLocal)
    local crewPortraitExtraOffset = -6
    local baseId = crewmemLocal:GetSpecies()
    local fallbackId = crewmemLocal.extend:GetDefinition().race
    local cached = lwl.getCrewPortraitAnim(baseId, fallbackId)
    local portrait = lwui.buildObject(0, CREW_LINE_Y_OFFSET + crewPortraitExtraOffset, CREW_LINE_HEIGHT, CREW_LINE_HEIGHT, tabOneStandardVisibility, function(self)
        if self.crewAnim then
            --print("anim: ", lwl.dumpObject(self.crewAnim))
            local mask = self.maskFunction()
            Graphics.CSurface.GL_PushStencilMode()
            Graphics.CSurface.GL_SetStencilMode(1, 1, 1)
            Graphics.CSurface.GL_ClearAll()
            Graphics.CSurface.GL_SetStencilMode(1, 1, 1)
            Graphics.CSurface.GL_PushMatrix()
            Graphics.CSurface.GL_DrawRect(mask.getPos().x, mask.getPos().y, mask.width, mask.height, Graphics.GL_Color(1, 1, 1, 1))
            Graphics.CSurface.GL_PopMatrix()
            Graphics.CSurface.GL_SetStencilMode(2, 1, 1)
            Graphics.CSurface.GL_PushMatrix()
            self.crewAnim.position = Hyperspace.Pointf(mask.getPos().x - 2, mask.getPos().y)
            self.crewAnim:SetCurrentFrame(0)
            self.crewAnim:OnRender(1, Graphics.GL_Color(1, 1, 1, 1), false) --I think full color is better than the murky thing I was doing before.
            Graphics.CSurface.GL_PopMatrix()
            Graphics.CSurface.GL_SetStencilMode(0, 1, 1)
            Graphics.CSurface.GL_PopStencilMode()
        else
            lwui.solidRectRenderFunction(Graphics.GL_Color(.8, .2, .2, .3))(self) --Red square means no crew animation found, this is currently the case for vampweed cultists.
            --todo ask arc about this.
        end
    end)

    if cached then
        portrait.crewAnim = cached.anim
    end
    
    portrait.crewAnimBaseId = baseId
    portrait.updateCrewPortrait = function(self, newCrewmem)
        if not newCrewmem then return end
        local newBaseId = newCrewmem:GetSpecies()
        if newBaseId == self.crewAnimBaseId and self.crewAnim then
            return
        end
        local newFallbackId = newCrewmem.extend:GetDefinition().race
        local newCached = lwl.getCrewPortraitAnim(newBaseId, newFallbackId)
        self.crewAnim = newCached and newCached.anim or nil
        self.crewAnimBaseId = newBaseId
    end
    return portrait
end

local function buildCrewRow(crewmem)
    local crewPortrait = buildCrewPortrait(crewmem)
    local nameText = lwui.buildFixedTextBox(0, CREW_LINE_Y_OFFSET + 6, CREW_LINE_NAME_WIDTH, CREW_LINE_HEIGHT, tabOneStandardVisibility, NOOP, CREW_LINE_TEXT_SIZE)
    nameText.setText(crewmem:GetName())
    
    local horizContainer = lwui.buildHorizontalContainer(3, CREW_LINE_Y_OFFSET, 264, CREW_LINE_HEIGHT + CREW_LINE_Y_PADDING, tabOneStandardVisibility,
        lwui.solidRectRenderFunction(Graphics.GL_Color(.24, .3, .35, .75)),
        {crewPortrait, nameText}, false, false, CREW_LINE_PADDING)
    horizContainer[GEX_CREW_ID] = crewmem.extend.selfId
    
    local slotsDefinition = cels.getCrewSlots(crewmem.extend:GetDefinition().race)
    horizContainer.addObject(buildSingleButton(crewmem, cels.TYPE_FULL_WIDTH_SPACER))
    for _,defType in ipairs(slotsDefinition) do
        horizContainer.addObject(buildSingleButton(crewmem, defType))
    end
    return horizContainer
end

local function buildCrewEquipmentScrollBar()
    return lwui.buildVerticalContainer(0, 0, 300, 20, tabOneStandardVisibility, NOOP, {}, false, true, CREW_ROW_PADDING)
end

local colorWeaponText = "996969"
local colorArmorText = "5b5e80"
local colorToolText = "75a26e"

lwui.testScrollBarSkin2 = lwui.constructScrollBarSkin(--todo remove.  Also, does this work outside this file?
        lwui.spriteRenderFunction("scrollbarStyles/traveller/scroll_up_on.png"),
        lwui.spriteRenderFunction("scrollbarStyles/traveller/scroll_down_on.png"),
        lwui.travellerScrollNubRender(),
        lwui.spriteRenderFunction("scrollbarStyles/traveller/scroll_bar.png"),
        lwui.solidRectRenderFunction(Graphics.GL_Color(.2, .8, .8, .3)),
        16)

local function constructEnhancementsLayout() --todo lwui there might be a better way to pass contents that lets people define their own stuff inside.
    --Left hand side
    --print("building crew layout")
    mCrewListContainer = buildCrewEquipmentScrollBar()
    local crewListScrollWindow = lwui.buildVerticalScrollContainer(341, sEquipmentTabTop, 290, 370, tabOneStandardVisibility, mCrewListContainer, lwui.defaultScrollBarSkin)
    lwui.addTopLevelObject(crewListScrollWindow, LAYER_TABBED_WINDOW)
    --lwui.addTopLevelObject(ib1)
    local nameHeader = lwui.buildFixedTextBox(340, TAB_TOP, 260, 26, tabOneStandardVisibility, NOOP, 16)
    local nameHeaderString = "       Name             "
    local weaponHeaderString = "[style[color:"..colorWeaponText.."]]".."Weapon ".."[[/style]]"
    local armorHeaderString = "[style[color:"..colorArmorText.."]]".."Armor ".."[[/style]]"
    local toolHeaderString = "[style[color:"..colorToolText.."]]".."Tool".."[[/style]]"
    nameHeader.setText(nameHeaderString..weaponHeaderString..armorHeaderString..toolHeaderString)
    lwui.addTopLevelObject(nameHeader, LAYER_TABBED_WINDOW)
    
    --Lower right corner
    mDescriptionHeader = lwui.buildFixedTextBox(645, 348, 225, 35, tabOneStandardVisibility, NOOP, 18)--TODO AALL FIX
    mDescriptionHeader.setText(NO_ITEM_SELECTED_TEXT)
    lwui.addTopLevelObject(mDescriptionHeader, LAYER_TABBED_WINDOW)
    --print("lwui added tabbed window")
    mDescriptionTextBox = lwui.buildDynamicHeightTextBox(0, 0, 245, 90, tabOneStandardVisibility, NOOP, 10)
    local descriptionTextScrollWindow = lwui.buildVerticalScrollContainer(643, 384, 260, 150, tabOneStandardVisibility, mDescriptionTextBox, lwui.testScrollBarSkin2)
    lwui.addTopLevelObject(descriptionTextScrollWindow, LAYER_TABBED_WINDOW)

    --Upper right corner
    --It's a bunch of inventory buttons, representing how many slots you have to hold this stuff you don't have equipped currently.
    local inventoryHeader = lwui.buildFixedTextBox(622, TAB_TOP, 220, 26, tabOneStandardVisibility, NOOP, 14)
    inventoryHeader.setText("Inventory")
    lwui.addTopLevelObject(inventoryHeader, LAYER_TABBED_WINDOW)
    lwui.addTopLevelObject(buildInventoryContainer(), LAYER_TABBED_WINDOW)
    local trashY = 70
    local trashX = 876
    local trashButton = lwui.buildInventoryButton("TrashItemButton", trashX, 280 + trashY, CREW_LINE_HEIGHT, CREW_LINE_HEIGHT,
        tabOneStandardVisibility, lwui.spriteRenderFunction("items/trash.png"), inventoryFilterFunctionAny, trashItem, NOOP)
    lwui.addTopLevelObject(trashButton, LAYER_TABBED_WINDOW)
    local trashHeader = lwui.buildFixedTextBox(trashX - 2, 252 + trashY, 60, 35, tabOneStandardVisibility, NOOP, 16)
    trashHeader.setText("Sell")
    lwui.addTopLevelObject(trashHeader, LAYER_TABBED_WINDOW)
end

--This breaks if I reorder the things in the crew row.
local function updateGuiNames()
    for _, crewContainer in ipairs(mCrewListContainer.objects) do
        local crewmem = lwl.getCrewById(crewContainer[GEX_CREW_ID])
        if not crewmem then
            goto continue
        end
        local speciesBox = crewContainer.objects[1]
        local nameBox = crewContainer.objects[2]
        if nameBox.className == lwui.classNames.FIXED_TEXT_BOX then
            nameBox.setText(crewmem:GetName())
        end
        if speciesBox.updateCrewPortrait then
            speciesBox.updateCrewPortrait(crewmem)
        end
        ::continue::
    end
end

--[[
disco core is fine, that event is just broken.  Fix the event.  that goodness, that's much easier.
Then I can get to adding more events and fixing my UI and posting screenshots of what's
]]
local function buildCrewImageRenderFunction()
    item.animation.position = Hyperspace.Pointf(spriteX, spriteY)
	item.animation:OnRender(1.0, Graphics.GL_Color(1, 1, 1, 1), false)

    --crewMember.extend:GetDefinition().animBase
    --.animSheet[2]
end

---Called when you open the gui, to update crew info in case their names changed.
---Actually, I could probably just have the row store their crew id instead and
---Yeah I should do that.  If it doesn't already.
updateGui = function ()
    updateGuiNames()
end

--[[
Number of equipment currently in use
equipment_N: gives the index of the equipment generating function array used to make this equipment.
equipment_location_N: gives -2 if no longer in use, -1 for inventory slot, or crewId if attached to a crew member.
that's it, no fancy saving or loading stuff.
--]]
--#endregion ----------------------------------END GUI CREATION----------------------------------------------------------

--#region ----------------------------------REALTIME EVENTS----------------------------------------------------------
local function tickEquipment()
    if not lwce.isInitialized() then return end
    local ownshipManager = Hyperspace.ships(0)
    if not ownshipManager then return end
    local playerCrew = lwl.getAllMemberCrewFromFactory(lwl.filterOwnshipTrueCrew)
    for _,crewmem in ipairs(playerCrew) do
        local equips = getCrewEquipment(crewmem)
        --print("ticking", crewmem:GetName(), "has ", #equips, "equipment")
        for _,item in ipairs(equips) do
            --print("ticking", crewmem:GetName(), crewmem.extend.selfId, "'s", item.name)
            if (not crewmem.bDead and crewmem.health.first > 0) then --Don't tick items on dead crew. (cloning, etc)
                item.onTick(item, crewmem)
            end
        end
    end
end

local function renderEquipment()
    if not lwce.isInitialized() then return end
    local ownshipManager = Hyperspace.ships(0)
    if not ownshipManager then return end
    local playerCrew = lwl.getAllMemberCrewFromFactory(lwl.filterOwnshipTrueCrew)
    for _,crewmem in ipairs(playerCrew) do
        local equips = getCrewEquipment(crewmem)
        --print("rendering", crewmem:GetName(), "has ", #equips, "equipment")
        for _,item in ipairs(equips) do
            --print("rendering", crewmem:GetName(), crewmem.extend.selfId, "'s", item.name)
            if not crewmem.bDead then --Don't tick items on dead crew. (cloning, etc)
                item.onRender(item, crewmem)
            end
        end
    end
end

local function onTickNoPause() --todo this isn't properly handling the crew change observer and I'm not quite sure how.
    --I should probably write up how exactly CCW works with restarting the game.
    if Hyperspace.ships.player ~= nil and Hyperspace.ships.player.iCustomizeMode == 2 and mSetupFinished then
        --print("reset setup flag")
        mSetupFinished = false
    end
    --print("stability?", Hyperspace.playerVariables.stability)
end

local function loadStuff()
    if not mSetupFinished then
        loadPersistedEquipment()
        mSetupFinished = true
    end
end

local function addCrew()
    local crewAdded = false
    local addedCrew = mCrewChangeObserver.getAddedCrew()
    for _, crewId in ipairs(addedCrew) do
        local crewmem = lwl.getCrewById(crewId)
        --print("eq crew added ", crewId, crewmem:GetName())
        mCrewListContainer.addObject(buildCrewRow(crewmem))
        crewAdded = true
    end
    
    if crewAdded then
        loadStuff()
    end
end

local function removeCrew()
    local removedCrew = mCrewChangeObserver.getRemovedCrew()
    for _, crewId in ipairs(removedCrew) do
        --print("eq crew removed id ", crewId)
        local removedLines = {}
        --remove existing row
        for _, crewContainer in ipairs(mCrewListContainer.objects) do
            --print("checking row ", crewContainer[GEX_CREW_ID])
            if (crewContainer[GEX_CREW_ID] == crewId) then
                --print("found match! ")
                --print("there were N crew ", #mCrewListContainer.objects)
                table.insert(removedLines, crewContainer)
                mCrewListContainer.objects = lwl.getNewElements(mCrewListContainer.objects, {crewContainer})--todo this is kind of experimental
                --print("there are now N crew ", #mCrewListContainer.objects)
            end
        end
        --remove all the items in removedLines
        for _, line in ipairs(removedLines) do
            for _, button in ipairs(line.objects) do
                if (button.item) then
                    if (math.random() > .7) then --maybe you saved it?  todo items that increase this.
                        addToInventory(button.item)
                    else
                        cel.deleteItem(button, button.item)
                    end
                end
            end
        end
    end
end

local function onTick()
    if (not mCrewChangeObserver.isInitialized()) then return end
    --if in hangar, unmark setup.
    --Update crew table
    addCrew()
    removeCrew()
    --print("equipment saving last seen state")
    mCrewChangeObserver.saveLastSeenState()
    --print("Last seen crew are", lwl.dumpObject(mCrewChangeObserver.lastSeenCrew))
end

lwst.registerOnTick(TAG.."equipment_tick", tickEquipment, false)
lwst.registerTrueOnTick(TAG.."equipment_render", renderEquipment, true)
lwst.registerOnTick(TAG.."main_tick", onTick, false)
lwst.registerOnTick(TAG.."setup_reset", onTickNoPause, true) --todo grab this from LWEB instead.

script.on_render_event(Defines.RenderEvents.TABBED_WINDOW, function()
-- lwl.safe_script.on_render_event(TAG.."_on_render", Defines.RenderEvents.TABBED_WINDOW, function()
end, function(tabName)
    --might need to put this in the reset category.
    --print("tab name "..tabName)
    if tabName == ENHANCEMENTS_TAB_NAME then
        --description rendering, last hovered item will persist until window refreshed.
        local buttonContents = nil
        if (lwui.mHoveredObject ~= nil) then
            buttonContents = lwui.mHoveredObject.item
        end
        if (lwui.mClickedObject ~= nil) then
            buttonContents = lwui.mClickedObject.item
        end
        if (buttonContents) then
            mDescriptionHeader.setText(buttonContents.name)
            mDescriptionTextBox.setText("Type: "..buttonContents.itemType.."\n"..buttonContents.description.."\nSell Value: "..buttonContents.sellValue.."~")
        end
        
        if not (mTabbedWindow == ENHANCEMENTS_TAB_NAME) then
            mDescriptionHeader.setText(NO_ITEM_SELECTED_TEXT)
            mDescriptionTextBox.setText("")
            updateGui()
        end
    end
    mTabbedWindow = tabName
end)
--#endregion ----------------------------------END REALTIME EVENTS----------------------------------------------------------
--#region ---------------------------------------WAYS TO GET ITEMS---------------------------------------------------------------
function gex_give_item(index)
    Hyperspace.playerVariables[KEY_PITY_ITEM_TRACKER] = 0
    local equip, shouldEquip = mEquipmentGenerationTable[index]()
    if shouldEquip then
        addToInventory(equip)
    end
    Hyperspace.Sounds:PlaySoundMix("levelup", -1, false)
    return equip
end

function gex_give_all_items()
    print("giving ", #mEquipmentGenerationTable)
   for _,equipGen in ipairs(mEquipmentGenerationTable) do
       addToInventory(equipGen())
    end
end

function gex_remove_all_items()
    if mCrewListContainer then
        resetInventory()
    end
    resetPersistedValues()
end

---@param includeSecrets boolean
---@return table|nil
function gex_give_random_item(includeSecrets)
    if #mEquipmentGenerationTable == 0 then return end
    --todo avoid the secret stuff, then I can eat my tiered up items and have them too.
    local genIndex = math.random(1, #mEquipmentGenerationTable)
    if not includeSecrets then
        while #lwl.getNewElements({genIndex}, mSecretIndices) == 0 do
            --print("Rolled a secret, rerolling", genIndex)
            genIndex = math.random(1, #mEquipmentGenerationTable)
        end
        --print("Found something that was not a secret", genIndex)
    else
        --print("Found something that could be a secret", genIndex)
    end
    
    return gex_give_item(genIndex)
end

local mGuaranteedEventTable = {}
cel.ITEM_ANY = "CEL_ANY_ITEM"

---Linear for now.
---@return boolean
local function givePityReward()
    local giveReward = false
    Hyperspace.playerVariables[KEY_PITY_ITEM_TRACKER] = Hyperspace.playerVariables[KEY_PITY_ITEM_TRACKER] + 1
    if Hyperspace.playerVariables[KEY_PITY_ITEM_TRACKER] >= PITY_ITEM_MISS_CAP then
        giveReward = true
    end
    return giveReward
end

--[[
After winning a battle, a chance to give one item.  Scales with TopScore.sector.  
--]]
script.on_internal_event(Defines.InternalEvents.PRE_CREATE_CHOICEBOX, function(event)
-- lwl.safe_script.on_internal_event(TAG.."_random_item_reward", Defines.InternalEvents.PRE_CREATE_CHOICEBOX, function(event)
    local autoItemList = mGuaranteedEventTable[event.eventName]
    if autoItemList then
        for _,itemObject in ipairs(autoItemList) do
            local itemName = itemObject.name
            local item
            local savedItemName --Some items delete themselves on creation, save the name so we don't lose it.  wait, even if the item is deleted, it should have a name...
            if itemName == cel.ITEM_ANY then
                item = gex_give_random_item(false)
            else
                item = gex_give_item(cel.mNameToItemIndexTable[itemName])
            end
            if item then
                lwl.appendEventText(event, itemObject.appendEventText)
                itemObject.friendlyName = item.name
            else
                error("Tried to create unregistered item "..itemName.."! The mod that adds it is likely not installed.")
            end
        end

        lwl.appendEventText(event, "\n")
        for _,itemObject in ipairs(autoItemList) do
            lwl.appendEventText(event, "\nObtained "..itemObject.friendlyName.."!")
        end
    else --Do the usual method of awarding items.
        local itemChance = 0
        itemChance = itemChance + (event.stuff.scrap * .005)
        itemChance = itemChance + (event.stuff.fuel * .01)
        itemChance = itemChance + (event.stuff.drones * .026)
        itemChance = itemChance + (event.stuff.missiles * .023)
        itemChance = itemChance * mGlobal:GetScoreKeeper().currentScore.sector * .25
        
        if itemChance > 0 then
            if givePityReward() or (math.random() < itemChance) then
                local equip = gex_give_random_item(false)
                if equip then
                    event.stuff.scrap = math.max(0, event.stuff.scrap - 5)
                    lwl.appendEventText(event, "\n\nUpon closer inspection, some of the scrap is actually a "..equip.name.."!")
                end
            end
        end
    end
    --print("itemChancepre", itemChance)
    --print("itemChance", itemChance)
end)
-- script.on_game_event("START_BEACON_REAL", false, function()
--         gex_remove_all_items()
--     end)
local function setupSave(newGame)
    --todo if you go in the hangar, unsetSetup.  Wait, do I actually want that?
    if newGame then
        gex_remove_all_items()
    end
end

constructEnhancementsLayout()
lweb.registerPlayerVariableInitializationListener(setupSave)
--todo fix an issue where you can't control any of your crew when you start a new run.
--#endregion
---------------------Things with Dependencies-----------------------------------

---Mark an event to always give an item.  Appends "Obtained "..item.name to the event.  If you want more than than, change the text yourself in lua or xml.
---@param itemName string "ANY" if item should be random, or the item name to specify one
---@param eventName string event.eventName of the event to give the item in
---@param appendEventText string Optional text to append to the event.
function cel.addGuaranteedItemEvent(eventName, itemName, appendEventText)
    if not mGuaranteedEventTable[eventName] then
        mGuaranteedEventTable[eventName] = {} --todo make this {item, text} with text for each item registered.
    end
    local eventText
    if appendEventText then --handle null text case
        eventText = appendEventText
    else
        eventText = ""
    end
    table.insert(mGuaranteedEventTable[eventName], {name = itemName, appendEventText = eventText})
end

--In the crew loop, each crew will check the items assigned to them and call their onTick functions, (pass themselves in?)
--It is the job of the items to do everything wrt their functionality.
--"Cursed" items that can't be unequipped

        
    --Needing to rebuild these tables a lot is why we rely on the _persisted_ values as the source of truth for equipment status.
    --We do this on opening the tab if it's not set up, so that we make sure everything checks out.


    --[[
    Function to give items disco stat values that modify crew numbers.
    This would be more interesting if there were more disco events.
    How do these things know about each other?  Crew userdata table.  This is some effort, so table for now.

    might revisit this if someone tells me what these methods do.
    local anim = crewmem.crewAnim.anims[1] --TODO I guess we can cycle through these to be fancy but ok
    --render animation somewhere
    --decent chance this fucks up the crew animation, but I want to know what it does.
    anim.position = Hyperspace.Pointf(400, 0)
    anim:OnRender(1f, Graphics.GL_Color(1, 1, 1, 1), false)
    
    Going into the hangar and back breaks things with the persist logic.  Probably because of something I'm not thinking about wrt player variables.
    
    --]]

