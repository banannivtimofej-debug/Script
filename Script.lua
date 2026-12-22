--[[
    Fisch AutoFarm Suite (self-contained, no external UI library)
    Target game: Roblox "Fisch" + seasonal events (Santa Quest / Ornament Rush)
    Loader: loadstring(game:HttpGet("<raw-url>"))()

    Menu key : RightShift
    Panic key: RightCtrl

    Verified game hooks (from public Fisch autofarm sources):
      rod.events.cast:FireServer(power, castType)        -- perfect cast = (100, 2)
      ReplicatedStorage.events.reelfinished:FireServer(100, true)
      rod.values.casted (BoolValue)                       -- true while line is cast
      PlayerGui.shakeui.safezone.button                   -- shake minigame button
      PlayerGui.reel.bar.playerbar / .fish                -- reel minigame bars
      PlayerGui.backpack.hotbar.ItemTemplate.ItemName     -- hotbar lookup
    Unverified seasonal content (Santa Quest / Ornament Rush / sell / claims) is handled
    by keyword-driven remote discovery + ProximityPrompt + GUI button heuristics.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local TeleportService = game:GetService("TeleportService")
local TweenService = game:GetService("TweenService")
local VirtualInputManager = game:GetService("VirtualInputManager")
local StarterGui = game:GetService("StarterGui")

local LocalPlayer = Players.LocalPlayer

--==============================================================================
-- CONFIG
--==============================================================================
local Config = {
    -- fishing
    AutoFish = false,
    AutoEquipRod = true,
    RodName = "",                 -- "" = best/first rod found
    AutoCast = true,
    AutoShake = true,
    AutoReel = true,
    StallRecovery = true,
    CastPower = 100,
    CastHoldTime = 1.15,          -- mouse-hold cast time (1.1-1.3s = perfect cast in Fisch)
    ReelMode = "legit",           -- legit | perfect | blatant (SafeMode forces legit)
    ReelReaction = 0.006,         -- poll interval for legit reel
    ShakeInterval = 0.09,
    RecastDelay = 1.6,
    StallTimeout = 40,
    StreakBreaker = true,
    AutoQuestRods = true,         -- equip quest rods when auto questing
    QuestRod = "Quest",
    LullabyMetronome = true,
    AutoSantaQuest = false,
    AutoOrnamentRush = false,
    EventKeywords = "ornament,santa,gift,present,quest,event,rush",
    EventNotify = true,

    -- anti-ban / humanisation
    SafeMode = true,              -- master safety: human timings, input-based cast/reel, no remote spam
    HumanBreaks = true,           -- random short breaks (like a human going AFK)
    BreakMinSec = 8,
    BreakMaxSec = 28,
    BreakEveryMin = 12,
    BreakEveryMax = 22,
    SessionBreakEveryMin = 35,    -- long AFK pause every N minutes (min)
    SessionBreakEveryMax = 60,
    SessionBreakMinSec = 60,
    SessionBreakMaxSec = 180,
    KeyMenu = "RightShift",
    KeyPanic = "RightControl",

    -- economy
    AutoSell = false,
    SellEveryCatches = 30,
    SellEveryMinutes = 0,
    GoToMerchant = true,
    WalkRange = 12,
    UseSellAnywhere = false,

    AutoClaimDaily = false,
    AutoAdvent = false,
    AutoRefreshShop = false,

    -- items
    AutoUseTotem = false,
    TotemName = "Sundial Totem",
    TotemInterval = 300,
    AutoClaimCages = false,
    BaitPriority = "",
    AutoBait = false,
    FavoriteRarities = "",
    FavoriteMutated = false,
    AppraiseEnabled = false,
    AppraiseFish = "",
    StopWhenContains = "",
    MaxAppraisals = 50,

    -- travel
    Island = "Moosewood",
    NPCName = "",
    BookmarkName = "",
    FishingZone = "",
    GlideSpeed = 90,
    AutoEvent = false,
    IslandHop = false,
    IslandHopDelay = 45,
    -- santa quest / ornament rush
    QuestAutoFish = true,
    SantaIntroAuto = true,
    OrnamentCatchTimeout = 80,
    OrnamentSpots = "Moosewood,Sunstone Island,Mushgrove Swamp,Terrapin Island,Roslit Bay,Snowcap Island,Castaway Cliffs,Grand Reef,Forsaken Shores",

    -- session / extras
    AntiIdle = true,
    FPS = 60,
    FPSCapEnabled = false,
    Disable3D = false,
    Fly = false,
    FlySpeed = 60,
    WalkSpeed = 16,
    WalkSpeedEnabled = false,

    -- webhook
    WebhookURL = "",
    SendCatches = false,
    WebhookMinRarity = "Rare",
    SendEvents = false,
}

--==============================================================================
-- STATE
--==============================================================================
local State = {
    Running = false,
    Phase = "idle",              -- idle | casting | waiting | shaking | reeling
    PhaseSince = os.clock(),
    Catches = 0,
    CatchesSinceSell = 0,
    LastSellTime = os.clock(),
    ShinyCount = 0,
    MutationCount = 0,
    BestCatch = "none",
    CurrentFish = "?",
    CurrentRarity = "-",
    CurrentRod = "none",
    LastCatchName = "",
    LastCatchRarity = "",
    LastTotemTime = 0,
    LastEventNotify = 0,
    KnownEvents = {},
    LastIslandHop = 0,
    LastAppraise = 0,
    Appraisals = 0,
    StartedAt = os.clock(),
    MouseDown = false,
    FlyEnabled = false,
    FlyLoop = 0,
    Bookmarks = {},
    EventLog = {},
    GUI = nil,
    -- anti-ban
    BreakUntil = 0,
    OnBreak = false,
    NextBreakCatch = 0,
    LastCatchAt = 0,
    SessionBreakAt = 0,
    ReelMinDur = nil,
    SellJitterFactor = 1,
    NextCastAt = 0,
    CastedTried = false,
    LastSellAttempt = 0,
    OrnamentEverDone = false,
    LastEventScan = 0,
    -- quest / ornament engines
    Quest = { step = 0, action = 1, count = 0, enters = 0, lastRun = 0, lastCatch = 0, started = false, finished = false, talkCount = 0 },
    Ornament = { phase = "idle", spotIndex = 0, spots = {}, spotSince = 0, catchesAtSpot = 0, started = 0, lastScan = 0, done = false },
    LastChat = "",
    Executor = "Unknown",
}

do
    local ok, name = pcall(function() return identifyexecutor and identifyexecutor() end)
    if ok and type(name) == "string" and name ~= "" then State.Executor = name end
end

local LogListeners = {}
local function log(msg, color)
    local line = string.format("[%s] %s", os.date("%H:%M:%S"), tostring(msg))
    table.insert(State.EventLog, 1, { text = line, color = color })
    if #State.EventLog > 200 then table.remove(State.EventLog) end
    print("[FischSuite] " .. tostring(msg))
    for _, fn in ipairs(LogListeners) do pcall(fn, line, color) end
end

local function safe(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then log("error: " .. tostring(err), Color3.fromRGB(255, 90, 90)) end
    return ok, err
end

local function notify(title, text, duration)
    pcall(function()
        StarterGui:SetCore("SendNotification", { Title = title, Text = text, Duration = duration or 4 })
    end)
end

-- HTTP request across executors (Delta: request/http_request, Synapse: syn.request, etc.)
local function httpRequest(opts)
    local candidates = {}
    if type(request) == "function" then table.insert(candidates, request) end
    if type(http_request) == "function" then table.insert(candidates, http_request) end
    if type(syn) == "table" and type(syn.request) == "function" then table.insert(candidates, syn.request) end
    if type(http) == "table" and type(http.request) == "function" then table.insert(candidates, http.request) end
    if type(fluxus) == "table" and type(fluxus.request) == "function" then table.insert(candidates, fluxus.request) end
    for _, fn in ipairs(candidates) do
        local ok = pcall(fn, opts)
        if ok then return true end
    end
    return false
end

local function webhookSend(payload)
    if Config.WebhookURL == "" then return end
    local body = HttpService:JSONEncode(payload)
    local ok = httpRequest({ Url = Config.WebhookURL, Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = body })
    if not ok then log("webhook failed (no request function or network error)", Color3.fromRGB(255, 140, 80)) end
end

-- Config persistence (works on Delta and PC executors that expose readfile/writefile)
local CONFIG_FILE = "fisch_suite_config.json"
local function saveConfig()
    if type(writefile) ~= "function" then return false end
    return pcall(function() writefile(CONFIG_FILE, HttpService:JSONEncode(Config)) end)
end
local function loadConfig()
    if type(readfile) ~= "function" or type(isfile) ~= "function" then return false end
    local ok = pcall(function()
        if not isfile(CONFIG_FILE) then return end
        local data = HttpService:JSONDecode(readfile(CONFIG_FILE))
        if type(data) == "table" then
            for k, v in pairs(data) do
                if Config[k] ~= nil and type(Config[k]) == type(v) then Config[k] = v end
            end
        end
    end)
    -- never auto-start dangerous loops from a saved file
    Config.AutoFish = false
    Config.Fly = false
    Config.WalkSpeedEnabled = false
    Config.Disable3D = false
    Config.FPSCapEnabled = false
    return ok
end

local function sendEmbed(title, desc, color)
    webhookSend({
        username = "Fisch Suite",
        embeds = { { title = title, description = desc, color = color or 0x3BA55D, timestamp = DateTime.now():ToIsoDate() } },
    })
end

--==============================================================================
-- INPUT HELPERS (executor first, VirtualInputManager fallback)
--==============================================================================
local function viewportCenter()
    local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
    return vp.X / 2, vp.Y / 2
end

local function mouseDown()
    if State.MouseDown then return end
    State.MouseDown = true
    if type(mouse1press) == "function" then
        pcall(mouse1press)
    else
        local x, y = viewportCenter()
        pcall(function() VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, 1, game) end)
    end
end

local function mouseUp()
    if not State.MouseDown then return end
    State.MouseDown = false
    if type(mouse1release) == "function" then
        pcall(mouse1release)
    else
        local x, y = viewportCenter()
        pcall(function() VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, 1, game) end)
    end
end

local function mouseClickAt(x, y)
    if type(mousemoveabs) == "function" and type(mouse1click) == "function" then
        pcall(mousemoveabs, x, y)
        pcall(mouse1click)
        return
    end
    pcall(function()
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, true, 1, game)
        VirtualInputManager:SendMouseButtonEvent(x, y, 0, false, 1, game)
    end)
end

local function pressKey(keyCode, hold)
    hold = hold or 0.08
    if type(keypress) == "function" then pcall(keypress, keyCode, hold) return end
    pcall(function()
        VirtualInputManager:SendKeyEvent(true, keyCode, false, game)
    end)
    task.wait(hold)
    pcall(function()
        VirtualInputManager:SendKeyEvent(false, keyCode, false, game)
    end)
end

-- GUI button activation that works on PC and Delta / mobile executors:
-- 1) firesignal (any executor that provides it), 2) real screen-space click at the
-- button centre via executor mouse API or VirtualInputManager, 3) raw :Fire() attempt.
local function clickButton(btn)
    if not btn then return false end
    if type(firesignal) == "function" then
        local ok = pcall(firesignal, btn.MouseButton1Click)
        if ok then return true end
        ok = pcall(firesignal, btn.Activated)
        if ok then return true end
    end
    local okPos, pos, size = pcall(function() return btn.AbsolutePosition, btn.AbsoluteSize end)
    if okPos and pos and size and pos.X == pos.X and pos.Y == pos.Y then -- NaN-safe
        local visible = true
        pcall(function() visible = btn.Visible end)
        if visible and size.X > 0 and size.Y > 0 then
            local cx, cy = pos.X + size.X / 2, pos.Y + size.Y / 2
            local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(1280, 720)
            if cx >= 0 and cy >= 0 and cx <= vp.X and cy <= vp.Y then
                mouseClickAt(cx, cy)
                return true
            end
        end
    end
    return (pcall(function() btn.MouseButton1Click:Fire() end))
end

-- ProximityPrompt trigger across executors
local function firePrompt(prompt)
    if not prompt then return false end
    local fired = false
    if type(fireproximityprompt) == "function" then
        fired = pcall(fireproximityprompt, prompt)
    end
    if not fired then
        fired = pcall(function()
            prompt.HoldDuration = 0
            prompt.RequiresLineOfSight = false
            prompt.MaxActivationDistance = math.max(prompt.MaxActivationDistance or 10, 64)
            prompt.Enabled = true
        end)
        -- no fireproximityprompt: emulate pressing E (works when the prompt is in range/looked at)
        pressKey(Enum.KeyCode.E, 0.12)
    end
    return fired
end

-- Part interaction: touch + click detector (Delta has firetouchinterest / fireclickdetector)
local function fireTouch(part)
    if not part or not part:IsA("BasePart") then return false end
    local char = LocalPlayer.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if not hrp then return false end
    if type(firetouchinterest) == "function" then
        return pcall(firetouchinterest, hrp, part, 0, 0)
    end
    return false
end

local function fireClickDetector(part, distance)
    if not part then return false end
    local cd = part:IsA("ClickDetector") and part or part:FindFirstChildWhichIsA("ClickDetector", true)
    if not cd then return false end
    if type(fireclickdetector) == "function" then
        return pcall(fireclickdetector, cd, distance or 100)
    end
    local char = LocalPlayer.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if hrp and cd.Parent and cd.Parent:IsA("BasePart") then
        pcall(function() hrp.CFrame = CFrame.new(cd.Parent.Position + Vector3.new(0, 3, 0)) end)
        pcall(function() cd.MaxActivationDistance = math.max(cd.MaxActivationDistance or 10, 64) end)
    end
    return pcall(function() cd:FireClickDetector() end)
end

-- Lognormal human reaction time: server-side entropy filters look for normal/lognormal
-- spreads in the tens of milliseconds, not flat intervals.
-- median = most likely value; relSpread = 0.35 means ~35% relative sigma.
local function humanDelay(median, relSpread)
    relSpread = relSpread or 0.35
    local u1 = math.max(1e-6, math.random())
    local u2 = math.random()
    local z = math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
    -- Box-Muller standard normal -> lognormal: median = exp(mu), sigma = relSpread
    return median * math.exp(relSpread * z)
end

--==============================================================================
-- GAME ACCESS HELPERS
--==============================================================================
local function getGui()
    return LocalPlayer:FindFirstChildOfClass("PlayerGui")
end

local function getCharacter()
    return LocalPlayer.Character
end

local function getHRP()
    local char = getCharacter()
    return char and char:FindFirstChild("HumanoidRootPart")
end

local function getHum()
    local char = getCharacter()
    return char and char:FindFirstChildOfClass("Humanoid")
end

local function getEquippedTool()
    local char = getCharacter()
    if not char then return nil end
    return char:FindFirstChildOfClass("Tool")
end

local function isRodName(name)
    return type(name) == "string" and (string.find(string.lower(name), "rod") ~= nil)
end

local function getRod()
    local equipped = getEquippedTool()
    if equipped and isRodName(equipped.Name) then return equipped end
    return nil
end

local function getBackpack()
    return LocalPlayer:FindFirstChild("Backpack")
end

local function listRods()
    local out, seen = {}, {}
    local function add(tool)
        if tool and tool:IsA("Tool") and isRodName(tool.Name) and not seen[tool] then
            seen[tool] = true
            table.insert(out, tool)
        end
    end
    local char = getCharacter()
    if char then
        for _, tool in ipairs(char:GetChildren()) do add(tool) end
    end
    local bp = getBackpack()
    if bp then
        for _, tool in ipairs(bp:GetChildren()) do add(tool) end
    end
    return out
end

local function equipTool(tool)
    local char = getCharacter()
    if not char or not tool then return false end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if not hum then return false end
    local ok = pcall(function()
        if tool.Parent == getBackpack() then
            hum:EquipTool(tool)
        end
    end)
    return ok
end

--==============================================================================
-- GAME STATE DETECTION
--==============================================================================
local function getRodValues(rod)
    rod = rod or getRod()
    if not rod then return nil end
    return rod:FindFirstChild("values")
end

local function isCasted()
    local rod = getRod()
    if not rod then return false end
    local values = getRodValues(rod)
    if values then
        local c = values:FindFirstChild("casted")
        if c and c:IsA("BoolValue") then return c.Value end
    end
    return State.Phase == "waiting" or State.Phase == "shaking" or State.Phase == "reeling"
end

local function getShakeButton()
    local pg = getGui()
    if not pg then return nil end
    local sg = pg:FindFirstChild("shakeui")
    if not sg then return nil end
    local zone = sg:FindFirstChild("safezone")
    if not zone then return nil end
    local btn = zone:FindFirstChild("button")
    if btn and (btn:IsA("GuiButton")) then return btn end
    return nil
end

local function getReelParts()
    local pg = getGui()
    if not pg then return nil end
    local reel = pg:FindFirstChild("reel")
    if not reel then return nil end
    local bar = reel:FindFirstChild("bar")
    if not bar then return nil end
    local playerbar = bar:FindFirstChild("playerbar")
    local fish = bar:FindFirstChild("fish")
    if not playerbar or not fish then return nil end
    return { reel = reel, bar = bar, playerbar = playerbar, fish = fish }
end

local function uiActive(guiObj)
    if not guiObj then return false end
    local ok, visible = pcall(function()
        return guiObj.Visible and (guiObj.AbsolutePosition.X > 0 or guiObj.AbsolutePosition.Y > 0)
    end)
    return ok and visible
end

local function scanFishFromReel(parts)
    local name, rarity = State.CurrentFish, State.CurrentRarity
    pcall(function()
        local reel = parts and parts.reel or (getGui() and getGui():FindFirstChild("reel"))
        if not reel then return end
        local label = reel:FindFirstChild("fish")
        if label and label:IsA("TextLabel") and label.Text ~= "" then
            name = label.Text
        end
        local bar = reel:FindFirstChild("bar")
        if bar then
            rarity = "-"
            for _, obj in ipairs(bar:GetDescendants()) do
                local n = string.lower(obj.Name or "")
                if string.find(n, "spark") or string.find(n, "shiny") then rarity = "Shiny" break end
                if string.find(n, "mutat") then rarity = "Mutation" break end
            end
            local fish = bar:FindFirstChild("fish")
            if rarity == "-" and fish and fish.BackgroundColor3 then
                local c = fish.BackgroundColor3
                if c.R > 0.8 and c.G < 0.3 and c.B < 0.3 then rarity = "Legendary"
                elseif c.R > 0.5 and c.G < 0.3 and c.B > 0.5 then rarity = "Mythical"
                elseif c.B > 0.6 and c.R < 0.3 then rarity = "Rare"
                elseif c.G > 0.6 and c.R < 0.4 and c.B < 0.4 then rarity = "Uncommon"
                else rarity = "Common" end
            end
        end
    end)
    return name, rarity
end

--==============================================================================
-- GUI LIBRARY (self-contained)
--==============================================================================
local Theme = {
    bg       = Color3.fromRGB(15, 17, 25),
    panel    = Color3.fromRGB(23, 26, 38),
    panel2   = Color3.fromRGB(31, 35, 50),
    panel3   = Color3.fromRGB(40, 45, 63),
    accent   = Color3.fromRGB(58, 150, 255),
    accent2  = Color3.fromRGB(130, 95, 255),
    good     = Color3.fromRGB(60, 220, 140),
    warn     = Color3.fromRGB(255, 185, 70),
    danger   = Color3.fromRGB(255, 85, 95),
    text     = Color3.fromRGB(236, 239, 247),
    muted    = Color3.fromRGB(140, 149, 172),
    stroke   = Color3.fromRGB(48, 54, 76),
}

local UI = {}
local screenGui
local window
local tabFrames = {}
local tabButtons = {}
local tabs = {}
local activeTab
local minimized = false
local tabCounter = 0
local keybindCapture = nil
local refreshCallbacks = {}
local function changed() if UI.onChange then pcall(UI.onChange) end end

local function new(class, props, children)
    local obj = Instance.new(class)
    for k, v in pairs(props or {}) do
        if k ~= "Parent" then obj[k] = v end
    end
    for _, c in ipairs(children or {}) do c.Parent = obj end
    if props and props.Parent then obj.Parent = props.Parent end
    return obj
end

local function corner(parent, radius)
    return new("UICorner", { CornerRadius = UDim.new(0, radius or 8), Parent = parent })
end

local function stroke(parent, color, thick)
    return new("UIStroke", { Color = color or Theme.stroke, Thickness = thick or 1, Parent = parent, ApplyStrokeMode = Enum.ApplyStrokeMode.Border })
end

local function padding(parent, all)
    return new("UIPadding", {
        PaddingTop = UDim.new(0, all), PaddingBottom = UDim.new(0, all),
        PaddingLeft = UDim.new(0, all), PaddingRight = UDim.new(0, all), Parent = parent,
    })
end

local function label(parent, text, size, color, bold, xAlign)
    return new("TextLabel", {
        Text = text or "", Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham,
        TextSize = size or 13, TextColor3 = color or Theme.text,
        TextXAlignment = xAlign or Enum.TextXAlignment.Left,
        BackgroundTransparency = 1, Size = UDim2.new(1, 0, 1, 0), Parent = parent,
    })
end

--== Window ====================================================================
local function resolveGuiParent()
    -- Delta / mobile executors: gethui may be missing or nil, CoreGui may be protected -> PlayerGui fallback
    local parentGui
    if type(gethui) == "function" then
        local ok, res = pcall(gethui)
        if ok and res then parentGui = res end
    end
    if not parentGui then
        local ok, res = pcall(function() return game:GetService("CoreGui") end)
        if ok and res then parentGui = res end
    end
    if not parentGui then
        local ok, res = pcall(function() return LocalPlayer:FindFirstChildOfClass("PlayerGui") end)
        if ok then parentGui = res end
    end
    return parentGui
end

local function makeWindow()
    local parentGui = resolveGuiParent()
    screenGui = new("ScreenGui", {
        Name = "FischSuiteUI", IgnoreGuiInset = true, ResetOnSpawn = false,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 9999,
    })
    -- attach to the first parent that actually accepts the ScreenGui (delta: gethui -> CoreGui -> PlayerGui)
    local attached = false
    local candidates = { parentGui }
    local pgOk, pgGui = pcall(function() return LocalPlayer:FindFirstChildOfClass("PlayerGui") end)
    if pgOk and pgGui then table.insert(candidates, pgGui) end
    for _, cand in ipairs(candidates) do
        if not attached and cand then
            attached = pcall(function() screenGui.Parent = cand end)
        end
    end
    if not attached then
        pcall(function() screenGui.Parent = LocalPlayer:FindFirstChild("PlayerGui") end)
    end

    window = new("Frame", {
        Name = "Main", Size = UDim2.new(0, 620, 0, 460), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0.5, 0, 0.5, 0),
        BackgroundColor3 = Theme.bg, BorderSizePixel = 0, Parent = screenGui,
    })
    corner(window, 14)
    stroke(window, Color3.fromRGB(62, 72, 110), 1.2)

    -- responsive scale (phones / Delta: viewport can be much smaller than 620x460)
    local uiScale = new("UIScale", { Scale = 1, Parent = window })
    local function fitToViewport()
        local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize
        if not vp or vp.X <= 0 or vp.Y <= 0 then return end
        local s = math.min(1, (vp.X - 24) / 620, (vp.Y - 24) / 460)
        s = math.max(s, 0.35)
        uiScale.Scale = s
    end
    fitToViewport()
    if workspace.CurrentCamera then
        pcall(function() workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(fitToViewport) end)
    end
    UI.uiScale = uiScale

    -- header
    local header = new("Frame", {
        Name = "Header", Size = UDim2.new(1, 0, 0, 54), BackgroundColor3 = Theme.panel,
        BorderSizePixel = 0, Parent = window,
    })
    corner(header, 14)
    new("Frame", { Size = UDim2.new(1, 0, 0, 14), Position = UDim2.new(0, 0, 1, -14), BackgroundColor3 = Theme.panel, BorderSizePixel = 0, Parent = header })
    local accentBar = new("Frame", { Size = UDim2.new(0, 4, 0, 30), Position = UDim2.new(0, 16, 0, 12), BackgroundColor3 = Theme.accent, BorderSizePixel = 0, Parent = header })
    corner(accentBar, 2)

    local title = label(header, "FISCH SUITE", 17, Theme.text, true)
    title.Size = UDim2.new(0, 200, 0, 22); title.Position = UDim2.new(0, 28, 0, 9)
    local sub = label(header, "autofarm  |  santa quest  |  ornament rush  |  webhook", 11, Theme.muted)
    sub.Size = UDim2.new(0, 400, 0, 16); sub.Position = UDim2.new(0, 28, 0, 30)

    local statusDot = new("Frame", { Size = UDim2.new(0, 8, 0, 8), Position = UDim2.new(1, -116, 0, 15), BackgroundColor3 = Theme.muted, BorderSizePixel = 0, Parent = header })
    corner(statusDot, 4)
    local startKey = string.upper(tostring(Config.KeyMenu or "RightShift"))
    local statusLabel = label(header, "IDLE  [" .. startKey .. "]", 11, Theme.muted, true, Enum.TextXAlignment.Right)
    statusLabel.Size = UDim2.new(0, 110, 0, 16); statusLabel.Position = UDim2.new(1, -132, 0, 20)

    -- hide button
    local hideBtn = new("TextButton", {
        Size = UDim2.new(0, 28, 0, 28), Position = UDim2.new(1, -42, 0, 13), BackgroundColor3 = Theme.panel2,
        Text = "-", TextColor3 = Theme.text, TextSize = 16, Font = Enum.Font.GothamBold, AutoButtonColor = false,
        BorderSizePixel = 0, Parent = header,
    })
    corner(hideBtn, 8)
    hideBtn.MouseButton1Click:Connect(function()
        minimized = true
        window.Visible = false
        if UI.toggleButton then UI.toggleButton.Visible = true end
        if UI.panicButton then UI.panicButton.Visible = true end
    end)

    --= drag =
    local dragging, dragStart, startPos
    header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true; dragStart = input.Position; startPos = window.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then dragging = false end
            end)
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            window.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)

    -- sidebar
    local sidebar = new("Frame", {
        Name = "Sidebar", Size = UDim2.new(0, 138, 1, -66), Position = UDim2.new(0, 10, 0, 58),
        BackgroundColor3 = Theme.panel, BorderSizePixel = 0, Parent = window,
    })
    corner(sidebar, 10)
    new("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = sidebar })
    new("UIPadding", { PaddingTop = UDim.new(0, 10), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = sidebar })

    -- content holder
    local content = new("Frame", {
        Name = "Content", Size = UDim2.new(1, -160, 1, -66), Position = UDim2.new(0, 150, 0, 58),
        BackgroundColor3 = Theme.panel, BorderSizePixel = 0, Parent = window, ClipsDescendants = true,
    })
    corner(content, 10)

    UI.window, UI.screenGui, UI.header, UI.content, UI.statusLabel, UI.statusDot = window, screenGui, header, content, statusLabel, statusDot

    -- floating restore button
    local toggleBtn = new("TextButton", {
        Name = "FloatingToggle", Size = UDim2.new(0, 46, 0, 46), Position = UDim2.new(0, 20, 0.5, -23),
        BackgroundColor3 = Theme.accent, Text = "FS", TextColor3 = Color3.new(1, 1, 1),
        Font = Enum.Font.GothamBold, TextSize = 15, AutoButtonColor = false, BorderSizePixel = 0,
        Visible = false, Parent = screenGui, ZIndex = 50,
    })
    corner(toggleBtn, 23)
    stroke(toggleBtn, Color3.fromRGB(150, 200, 255), 1.5)
    local fDrag, fStart, fPos, fMoved = false, nil, nil, false
    local function restoreFromFloat()
        minimized = false; window.Visible = true; toggleBtn.Visible = false
        if UI.panicButton then UI.panicButton.Visible = false end
    end
    toggleBtn.MouseButton1Click:Connect(function()
        if fMoved then fMoved = false; return end -- drag ended on the button, do not open the menu
        restoreFromFloat()
    end)
    toggleBtn.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            fDrag = true; fMoved = false; fStart = input.Position; fPos = toggleBtn.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    fDrag = false
                    if fStart and (input.Position - fStart).Magnitude < 6 then
                        restoreFromFloat()
                    end
                end
            end)
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if fDrag and fStart and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local d = input.Position - fStart
            if d.Magnitude >= 6 then fMoved = true end
            toggleBtn.Position = UDim2.new(fPos.X.Scale, fPos.X.Offset + d.X, fPos.Y.Scale, fPos.Y.Offset + d.Y)
        end
    end)
    UI.toggleButton = toggleBtn

    -- floating panic button (mobile-friendly, always visible while minimised)
    local panicBtn = new("TextButton", {
        Name = "FloatingPanic", Size = UDim2.new(0, 36, 0, 36), Position = UDim2.new(0, 20, 0.5, 30),
        BackgroundColor3 = Theme.danger, Text = "!", TextColor3 = Color3.new(1, 1, 1),
        Font = Enum.Font.GothamBold, TextSize = 18, AutoButtonColor = false, BorderSizePixel = 0,
        Visible = false, Parent = screenGui, ZIndex = 50,
    })
    corner(panicBtn, 18)
    stroke(panicBtn, Color3.fromRGB(255, 160, 160), 1.5)
    panicBtn.MouseButton1Click:Connect(function()
        if UI.onPanic then safe(UI.onPanic) end
    end)
    UI.panicButton = panicBtn

    return window
end

--== Widget builders ===========================================================
local function addRow(tabFrame, height, layoutOrder)
    local row = new("Frame", {
        Size = UDim2.new(1, -14, 0, height or 36), BackgroundTransparency = 1,
        LayoutOrder = layoutOrder or 0, Parent = tabFrame,
    })
    return row
end

local function makeTab(name)
    if tabFrames[name] then return tabs[name] end
    tabCounter = tabCounter + 1
    local btn = new("TextButton", {
        Size = UDim2.new(1, 0, 0, 34), BackgroundColor3 = Theme.panel, Text = name,
        TextColor3 = Theme.muted, Font = Enum.Font.GothamMedium, TextSize = 13,
        AutoButtonColor = false, BorderSizePixel = 0, LayoutOrder = tabCounter, Parent = UI.window:FindFirstChild("Sidebar"),
    })
    corner(btn, 8)

    local frame = new("ScrollingFrame", {
        Name = name, Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1,
        BorderSizePixel = 0, CanvasSize = UDim2.new(0, 0, 0, 0), ScrollBarThickness = 4,
        ScrollBarImageColor3 = Theme.accent, AutomaticCanvasSize = Enum.AutomaticSize.Y,
        Visible = false, Parent = UI.content, ClipsDescendants = true,
    })
    padding(frame, 10)
    new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder, Parent = frame })
    local pad = frame:FindFirstChildOfClass("UIPadding")
    pad.PaddingLeft = UDim.new(0, 12); pad.PaddingRight = UDim.new(0, 4); pad.PaddingTop = UDim.new(0, 10); pad.PaddingBottom = UDim.new(0, 20)

    local tab = { frame = frame, button = btn, order = 0, Name = name }
    tabs[name] = tab
    tabFrames[name] = frame
    tabButtons[name] = btn

    local function select()
        for n, fr in pairs(tabFrames) do fr.Visible = (n == name) end
        for n, b in pairs(tabButtons) do
            b.BackgroundColor3 = (n == name) and Theme.accent or Theme.panel
            b.TextColor3 = (n == name) and Color3.new(1, 1, 1) or Theme.muted
        end
        activeTab = tab
        UI.activeTab = tab
    end
    btn.MouseButton1Click:Connect(select)
    tab.Select = select
    return tab
end

local function nextOrder(tab)
    tab.order = tab.order + 1
    return tab.order
end

local function section(tab, title)
    local sec = new("Frame", { Size = UDim2.new(1, -14, 0, 26), BackgroundTransparency = 1, LayoutOrder = nextOrder(tab), Parent = tab.frame })
    local tile = new("Frame", { Size = UDim2.new(0, 3, 0, 14), Position = UDim2.new(0, 0, 0, 7), BackgroundColor3 = Theme.accent, BorderSizePixel = 0, Parent = sec })
    corner(tile, 2)
    local lbl = label(sec, string.upper(title), 12, Theme.accent, true)
    lbl.Position = UDim2.new(0, 10, 0, 5); lbl.Size = UDim2.new(1, -10, 0, 18)
    return tab
end

local function toggle(tab, text, key, callback)
    local row = addRow(tab.frame, 34, nextOrder(tab))
    local lbl = label(row, text, 13, Theme.text)
    lbl.Size = UDim2.new(1, -54, 1, 0)
    local switch = new("Frame", { Size = UDim2.new(0, 40, 0, 20), Position = UDim2.new(1, -40, 0.5, -10), BackgroundColor3 = Theme.panel3, BorderSizePixel = 0, Parent = row })
    corner(switch, 10)
    local knob = new("Frame", { Size = UDim2.new(0, 14, 0, 14), Position = UDim2.new(0, 3, 0.5, -7), BackgroundColor3 = Theme.text, BorderSizePixel = 0, Parent = switch })
    corner(knob, 7)
    local btn = new("TextButton", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = "", Parent = row })

    local function apply(v)
        if v then
            switch.BackgroundColor3 = Theme.accent
            knob.Position = UDim2.new(1, -17, 0.5, -7)
            knob.BackgroundColor3 = Color3.new(1, 1, 1)
        else
            switch.BackgroundColor3 = Theme.panel3
            knob.Position = UDim2.new(0, 3, 0.5, -7)
            knob.BackgroundColor3 = Theme.muted
        end
    end
    apply(Config[key] == true)
    btn.MouseButton1Click:Connect(function()
        Config[key] = not (Config[key] == true)
        apply(Config[key])
        changed()
        if callback then safe(callback, Config[key]) end
    end)
    table.insert(refreshCallbacks, function() apply(Config[key] == true) end)
    return tab
end

local function slider(tab, text, key, min, max, step, callback, suffix)
    local row = addRow(tab.frame, 46, nextOrder(tab))
    local lbl = label(row, text, 13, Theme.text)
    lbl.Size = UDim2.new(1, -90, 0, 18)
    local val = label(row, tostring(Config[key]) .. (suffix or ""), 12, Theme.accent, true, Enum.TextXAlignment.Right)
    val.Size = UDim2.new(0, 84, 0, 18); val.Position = UDim2.new(1, -84, 0, 0)
    local track = new("Frame", { Size = UDim2.new(1, 0, 0, 6), Position = UDim2.new(0, 0, 0, 26), BackgroundColor3 = Theme.panel3, BorderSizePixel = 0, Parent = row })
    corner(track, 3)
    local fill = new("Frame", { Size = UDim2.new(0, 0, 1, 0), BackgroundColor3 = Theme.accent, BorderSizePixel = 0, Parent = track })
    corner(fill, 3)
    local hit = new("TextButton", { Size = UDim2.new(1, 0, 0, 24), Position = UDim2.new(0, 0, 0, 16), BackgroundTransparency = 1, Text = "", Parent = row })

    local function apply(v)
        v = math.clamp(v, min, max)
        local frac = (max - min) > 0 and ((v - min) / (max - min)) or 0
        fill.Size = UDim2.new(frac, 0, 1, 0)
        val.Text = tostring(v) .. (suffix or "")
    end
    local function setFromX(x)
        local abs = track.AbsolutePosition.X
        local width = track.AbsoluteSize.X
        local frac = math.clamp((x - abs) / math.max(1, width), 0, 1)
        local v = min + frac * (max - min)
        if step and step > 0 then
            -- snap to the nearest step from min (min + k*step), then remove float noise (0.1 -> 0.3, not 0.30000000000000004)
            v = min + math.floor((v - min) / step + 0.5) * step
            local mult = 1
            local s = step
            while mult < 100000 and math.abs(s - math.floor(s + 0.5)) > 1e-6 do
                s = s * 10
                mult = mult * 10
            end
            v = math.floor(v * mult + 0.5) / mult
            v = math.clamp(v, min, max)
        end
        Config[key] = v
        apply(v)
        changed()
        if callback then safe(callback, v) end
    end
    apply(Config[key])
    local dragging = false
    hit.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            setFromX(input.Position.X)
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            setFromX(input.Position.X)
        end
    end)
    UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then dragging = false end
    end)
    table.insert(refreshCallbacks, function() apply(Config[key]) end)
    return tab
end

local function button(tab, text, callback, color)
    local row = addRow(tab.frame, 34, nextOrder(tab))
    local btn = new("TextButton", {
        Size = UDim2.new(1, 0, 1, 0), BackgroundColor3 = color or Theme.panel2, Text = text,
        TextColor3 = Theme.text, Font = Enum.Font.GothamMedium, TextSize = 13,
        AutoButtonColor = false, BorderSizePixel = 0, Parent = row,
    })
    corner(btn, 8); stroke(btn)
    btn.MouseEnter:Connect(function() btn.BackgroundColor3 = color or Theme.panel3 end)
    btn.MouseLeave:Connect(function() btn.BackgroundColor3 = color or Theme.panel2 end)
    btn.MouseButton1Click:Connect(function() if callback then safe(callback) end end)
    return tab
end

local function input(tab, text, key, placeholder, callback)
    local row = addRow(tab.frame, 34, nextOrder(tab))
    local lbl = label(row, text, 13, Theme.text)
    lbl.Size = UDim2.new(0, 150, 1, 0)
    local box = new("TextBox", {
        Size = UDim2.new(1, -158, 0, 26), Position = UDim2.new(0, 158, 0.5, -13),
        BackgroundColor3 = Theme.panel2, Text = tostring(Config[key] or ""), PlaceholderText = placeholder or "",
        PlaceholderColor3 = Theme.muted, TextColor3 = Theme.text, Font = Enum.Font.Gotham, TextSize = 12,
        ClearTextOnFocus = false, BorderSizePixel = 0, Parent = row,
    })
    corner(box, 6)
    box.FocusLost:Connect(function()
        local val = box.Text
        if type(Config[key]) == "number" then val = tonumber(val) or Config[key] end
        Config[key] = val
        changed()
        if callback then safe(callback, val) end
    end)
    table.insert(refreshCallbacks, function() box.Text = tostring(Config[key] or "") end)
    return tab
end

local function dropdown(tab, text, key, options, callback)
    local row = addRow(tab.frame, 34, nextOrder(tab))
    local lbl = label(row, text, 13, Theme.text)
    lbl.Size = UDim2.new(0, 150, 1, 0)
    local current = label(row, tostring(Config[key]), 12, Theme.accent, true, Enum.TextXAlignment.Right)
    current.Size = UDim2.new(0, 140, 0, 26); current.Position = UDim2.new(1, -140, 0.5, -13)
    local btn = new("TextButton", { Size = UDim2.new(0, 150, 0, 26), Position = UDim2.new(1, -150, 0.5, -13), BackgroundColor3 = Theme.panel2, Text = "", AutoButtonColor = false, BorderSizePixel = 0, Parent = row })
    corner(btn, 6); stroke(btn)
    current.Parent = btn; current.Size = UDim2.new(1, -16, 1, 0); current.Position = UDim2.new(0, 8, 0, 0)

    local list = new("Frame", {
        Size = UDim2.new(0, 190, 0, 0), Position = UDim2.new(1, -190, 1, 4), BackgroundColor3 = Theme.panel2,
        BorderSizePixel = 0, Visible = false, ZIndex = 100, Parent = row, AutomaticSize = Enum.AutomaticSize.Y,
    })
    corner(list, 8); stroke(list, Theme.accent, 1); padding(list, 4)
    new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
    local function closeList()
        list.Visible = false
        row.ZIndex = 1
    end
    for i, opt in ipairs(options) do
        local ob = new("TextButton", {
            Size = UDim2.new(1, 0, 0, 24), BackgroundColor3 = Theme.panel2, Text = opt, TextColor3 = Theme.text,
            Font = Enum.Font.Gotham, TextSize = 12, AutoButtonColor = false, BorderSizePixel = 0, LayoutOrder = i,
            ZIndex = 101, Parent = list,
        })
        ob.MouseEnter:Connect(function() ob.BackgroundColor3 = Theme.panel3 end)
        ob.MouseLeave:Connect(function() ob.BackgroundColor3 = Theme.panel2 end)
        ob.MouseButton1Click:Connect(function()
            Config[key] = opt
            current.Text = tostring(opt)
            closeList()
            changed()
            if callback then safe(callback, opt) end
        end)
    end
    btn.MouseButton1Click:Connect(function()
        if list.Visible then closeList(); return end
        -- raise this row above sibling rows (Sibling ZIndexBehaviour) and open up- or downward
        row.ZIndex = 60
        local listH = #options * 26 + 10
        local okGeo, rowPos, tabAbs, tabSize = pcall(function()
            return row.AbsolutePosition, tab.frame.AbsolutePosition, tab.frame.AbsoluteSize
        end)
        local below = true
        if okGeo and rowPos and tabAbs and tabSize then
            local rowBottom = rowPos.Y + 34
            below = (tabAbs.Y + tabSize.Y - rowBottom) >= math.min(listH, 160)
        end
        list.Position = below and UDim2.new(1, -190, 1, 4) or UDim2.new(1, -190, 0, -listH - 4)
        list.Visible = true
    end)
    table.insert(refreshCallbacks, function() current.Text = tostring(Config[key]); closeList() end)
    return tab
end

local function keybindRow(tab, text, key, callback)
    local row = addRow(tab.frame, 34, nextOrder(tab))
    local lbl = label(row, text, 13, Theme.text)
    lbl.Size = UDim2.new(0, 200, 1, 0)
    local btn = new("TextButton", {
        Size = UDim2.new(0, 110, 0, 26), Position = UDim2.new(1, -110, 0.5, -13),
        BackgroundColor3 = Theme.panel2, Text = Config[key] or "None", TextColor3 = Theme.accent,
        Font = Enum.Font.GothamBold, TextSize = 12, AutoButtonColor = false, BorderSizePixel = 0, Parent = row,
    })
    corner(btn, 6); stroke(btn)
    btn.MouseButton1Click:Connect(function()
        btn.Text = "press a key..."
        keybindCapture = { key = key, btn = btn, callback = callback }
    end)
    table.insert(refreshCallbacks, function() btn.Text = tostring(Config[key] or "None") end)
    return tab
end

local function spacer(tab, h)
    local row = addRow(tab.frame, h or 6, nextOrder(tab))
    return tab
end

local function paragraph(tab, text, color)
    local row = addRow(tab.frame, 34, nextOrder(tab))
    local lbl = new("TextLabel", {
        Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = text, TextWrapped = true,
        Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = color or Theme.muted,
        TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, Parent = row,
    })
    return tab
end

--== key capture listener ======================================================
UserInputService.InputBegan:Connect(function(input, processed)
    if keybindCapture then
        if input.UserInputType == Enum.UserInputType.Keyboard then
            if input.KeyCode == Enum.KeyCode.Escape then
                -- Escape cancels capture and restores the previous key
                keybindCapture.btn.Text = tostring(Config[keybindCapture.key] or "None")
                keybindCapture = nil
                return
            end
            local name = input.KeyCode.Name
            Config[keybindCapture.key] = name
            keybindCapture.btn.Text = name
            local cb = keybindCapture.callback
            keybindCapture = nil
            changed()
            if cb then safe(cb, name) end
        end
        return
    end
    if processed then return end
    -- fall back to defaults if a config file contains an unknown key name
    local menuName = type(Config.KeyMenu) == "string" and Config.KeyMenu or "RightShift"
    local panicName = type(Config.KeyPanic) == "string" and Config.KeyPanic or "RightControl"
    local menuKey = Enum.KeyCode[menuName] or Enum.KeyCode.RightShift
    local panicKey = Enum.KeyCode[panicName] or Enum.KeyCode.RightControl
    if input.KeyCode == menuKey then
        if not minimized then
            minimized = true; window.Visible = false
            if UI.toggleButton then UI.toggleButton.Visible = true end
            if UI.panicButton then UI.panicButton.Visible = true end
        else
            minimized = false; window.Visible = true
            if UI.toggleButton then UI.toggleButton.Visible = false end
            if UI.panicButton then UI.panicButton.Visible = false end
        end
    elseif input.KeyCode == panicKey then
        if UI.onPanic then safe(UI.onPanic) end
    end
end)

UI.new = new
UI.corner = corner
UI.stroke = stroke
UI.padding = padding
UI.label = label
UI.makeWindow = makeWindow
UI.makeTab = makeTab
UI.section = section
UI.toggle = toggle
UI.slider = slider
UI.button = button
UI.input = input
UI.dropdown = dropdown
UI.keybind = keybindRow
UI.spacer = spacer
UI.paragraph = paragraph
UI.nextOrder = nextOrder
UI.Theme = Theme
UI.tabs = tabs
UI.refreshAll = function() for _, fn in ipairs(refreshCallbacks) do pcall(fn) end end
UI.setStatus = function(text, color)
    if UI.statusLabel then UI.statusLabel.Text = text end
    if UI.statusDot then UI.statusDot.BackgroundColor3 = color or Theme.muted end
end
UI.setVisible = function(v)
    if window then window.Visible = v end
    if UI.toggleButton then UI.toggleButton.Visible = not v end
    if UI.panicButton then UI.panicButton.Visible = not v end
    minimized = not v
end

--==============================================================================
-- FISHING ENGINE
--==============================================================================
local Fishing = {}
local RarityRank = { Common = 1, Uncommon = 2, Rare = 3, Legendary = 4, Mythical = 5, Shiny = 6, Mutation = 6, ["-"] = 0 }

local originalShakeSize = nil
local reelHolding = false
local lastReelFire = 0
local lastShakeClick = 0
local castPressAt = 0
local breakNextCycle = false
local streak = 0
local reelMemoryFish, reelMemoryBar = {}, {}
local lastFishScan = 0

local function setPhase(p)
    if State.Phase ~= p then
        State.Phase = p
        State.PhaseSince = os.clock()
    end
end

-- integer random that never errors on float config values (math.random requires integers in Lua 5.3+/Luau)
local function randInt(a, b)
    a, b = math.ceil(tonumber(a) or 1), math.floor(tonumber(b) or 1)
    if b < a then b = a end
    return math.random(a, b)
end

local function releaseReelHold()
    if reelHolding then
        reelHolding = false
        mouseUp()
    end
end

local function chooseRodToEquip()
    local rods = listRods()
    if #rods == 0 then return nil end
    local want = Config.RodName
    if want ~= "" then
        for _, r in ipairs(rods) do
            if string.find(string.lower(r.Name), string.lower(want), 1, true) then return r end
        end
    end
    return rods[1]
end

local function ensureRodEquipped()
    local equipped = getRod()
    if equipped then
        State.CurrentRod = equipped.Name
        if not Config.AutoEquipRod then return equipped end
        if Config.RodName == "" then return equipped end
        if string.find(string.lower(equipped.Name), string.lower(Config.RodName), 1, true) then return equipped end
    end
    if not Config.AutoEquipRod and equipped then return equipped end
    local pick = chooseRodToEquip()
    if pick then
        equipTool(pick)
        task.wait(0.15)
        State.CurrentRod = pick.Name
        return getRod() or pick
    end
    return nil
end

local function tryRemoteCast(rod, power, perfect)
    local ok = false
    pcall(function()
        local events = rod:FindFirstChild("events")
        local cast = events and events:FindFirstChild("cast")
        if cast and cast:IsA("RemoteEvent") then
            cast:FireServer(power or 100, perfect and 2 or 1)
            ok = true
        end
    end)
    return ok
end

local function tryRemoteReel(perfect)
    pcall(function()
        local events = ReplicatedStorage:FindFirstChild("events")
        local rf = events and events:FindFirstChild("reelfinished")
        if rf and rf:IsA("RemoteEvent") then
            rf:FireServer(perfect and 100 or 50, perfect == true)
        end
    end)
end

local function doCast(rod)
    setPhase("casting")
    State.CastedTried = false
    local safe = Config.SafeMode
    -- SafeMode / break cycle: only the human mouse-hold cast, never the cast remote
    if not safe and not breakNextCycle then
        local perfect = Config.CastPower >= 100
        -- occasionally cast non-perfect even without SafeMode (pattern breaker)
        if perfect and Config.StreakBreaker and math.random() < 0.2 then perfect = false end
        if perfect and tryRemoteCast(rod, Config.CastPower, true) then
            setPhase("waiting")
            log("cast (remote perfect)", Theme.good)
            return true
        end
        local power = Config.CastPower
        if Config.StreakBreaker then power = math.random(78, 100) end
        if tryRemoteCast(rod, power, false) then
            setPhase("waiting")
            log("cast (remote)", Theme.good)
            return true
        end
    end
    -- input hold: 1.05-1.32s hold gives a perfect cast on Fisch rods (human-like)
    log("cast (input hold)", Theme.good)
    mouseDown()
    castPressAt = os.clock()
    -- lognormal hold time (median = CastHoldTime, ~12% spread) - real players vary their release
    State.castHold = math.clamp(humanDelay(Config.CastHoldTime, 0.12), 0.5, 2.2)
    return true
end

--== Shake minigame ============================================================
local function clickShakeButton(btn, forceSignal)
    local now = os.clock()
    local interval = Config.ShakeInterval
    if Config.SafeMode then interval = math.clamp(humanDelay(interval, 0.45), 0.02, 0.6) end -- lognormal click cadence
    if now - lastShakeClick < interval then return end
    lastShakeClick = now

    if (forceSignal or (not Config.SafeMode and Config.ReelMode ~= "legit")) and type(firesignal) == "function" then
        pcall(firesignal, btn.MouseButton1Click)
        return
    end
    local ap, as = btn.AbsolutePosition, btn.AbsoluteSize
    local cw = math.max(2, as.X)
    local ch = math.max(2, as.Y)
    -- human click point: biased to the centre of the safe zone with slight random offset
    local x = ap.X + cw * (0.5 + (math.random() - 0.5) * 0.22)
    local y = ap.Y + ch * (0.5 + (math.random() - 0.5) * 0.22)
    mouseClickAt(x, y)
end

local function enlargeShakeButton(btn)
    if Config.ReelMode == "legit" or Config.SafeMode then return end
    local ok = pcall(function()
        if originalShakeSize == nil and btn.Parent then
            originalShakeSize = { size = btn.Size, pos = btn.Position, anchor = btn.AnchorPoint }
        end
        btn.Size = UDim2.new(0, 2000, 0, 2000)
        btn.Position = UDim2.new(0.5, -1000, 0.5, -1000)
        btn.BackgroundTransparency = 1
    end)
end

--== Reel minigame =============================================================
local function handleReelLegit(parts)
    local playerbar, fish = parts.playerbar, parts.fish
    local pcx = playerbar.AbsolutePosition.X + playerbar.AbsoluteSize.X / 2
    local fcx = fish.AbsolutePosition.X + fish.AbsoluteSize.X / 2
    table.insert(reelMemoryFish, fcx); if #reelMemoryFish > 6 then table.remove(reelMemoryFish, 1) end
    table.insert(reelMemoryBar, pcx); if #reelMemoryBar > 6 then table.remove(reelMemoryBar, 1) end

    local vel = 0
    if #reelMemoryFish >= 2 then
        for i = 2, #reelMemoryFish do vel = vel + (reelMemoryFish[i] - reelMemoryFish[i - 1]) end
        vel = vel / (#reelMemoryFish - 1)
    end
    local predicted = fcx + vel * 2
    local diff = predicted - (pcx + (reelHolding and 6 or -3))
    local deadzone = math.clamp(math.abs(vel) * 0.5, 1, 10)
    if diff > deadzone then
        if not reelHolding then reelHolding = true; mouseDown() end
    elseif diff < -deadzone then
        if reelHolding then reelHolding = false; mouseUp() end
    end
end

local function handleReel(parts)
    local now = os.clock()
    local useLegit = Config.ReelMode == "legit" or breakNextCycle or Config.SafeMode
    if useLegit then
        handleReelLegit(parts)
        -- safety net: if the minigame hasn't ended after a while (blocked input on mobile), nudge with remote
        if now - State.PhaseSince > 14 and not State.reelNudged then
            State.reelNudged = true
            log("reel: legit input stalled, sending one remote nudge", Theme.warn)
            tryRemoteReel(true)
        end
        return
    end
    -- never finish the minigame faster than a human could (server state-machine timing check)
    if now - State.PhaseSince < (State.ReelMinDur or 1.2) then return end
    -- remote mode: one reelfinished per ~1.4s (retry only if the minigame is still open). No 40ms spam.
    local interval = Config.ReelMode == "blatant" and 0.9 or 1.4
    if now - lastReelFire >= interval then
        lastReelFire = now
        tryRemoteReel(true)
    end
end

--== Catch finalisation ========================================================
local function onCatchFinished()
    releaseReelHold()
    breakNextCycle = false -- streak-breaker legit cycle consumed
    State.CastedTried = false
    -- human pause between reeling in a fish and the next cast (applied in step, not as a blocking wait)
    State.NextCastAt = os.clock() + humanDelay(Config.RecastDelay, 0.35)
    local name, rarity = State.CurrentFish, State.CurrentRarity
    State.Catches = State.Catches + 1
    State.CatchesSinceSell = State.CatchesSinceSell + 1
    streak = streak + 1
    State.LastCatchName = name
    State.LastCatchRarity = rarity
    if rarity == "Shiny" then State.ShinyCount = State.ShinyCount + 1
    elseif rarity == "Mutation" then State.MutationCount = State.MutationCount + 1 end
    if (RarityRank[rarity] or 0) > 0 and rarity ~= "Common" then
        State.BestCatch = string.format("%s (%s)", tostring(name), tostring(rarity))
    end
    log(string.format("caught #%d: %s [%s]", State.Catches, tostring(name), tostring(rarity)), Theme.good)
    notify("Fisch Suite", string.format("Caught %s [%s]", tostring(name), tostring(rarity)), 3)

    if Config.SendCatches and (RarityRank[rarity] or 0) >= (RarityRank[Config.WebhookMinRarity] or 3) then
        sendEmbed("Catch: " .. tostring(name), string.format("Rarity: **%s**\nTotal: %d\nBest: %s", tostring(rarity), State.Catches, State.BestCatch), 0x3BA55D)
    end
    State.LastCatchAt = os.clock()
    if Config.FavoriteMutated and (rarity == "Mutation" or rarity == "Shiny") then
        task.delay(0.2, function() Fishing.favoriteCurrent() end)
    end
    if Config.FavoriteRarities ~= "" then
        for kw in string.gmatch(Config.FavoriteRarities, "[^,%s]+") do
            local lk = string.lower(kw)
            if string.find(string.lower(tostring(name)), lk, 1, true) or string.find(string.lower(tostring(rarity)), lk, 1, true) then
                task.delay(0.2, function() Fishing.favoriteCurrent() end)
                break
            end
        end
    end
    -- pattern breaker: every 15-25 scripted catches do one fully human cycle
    if Config.StreakBreaker and streak >= (State.StreakTarget or 0) then
        streak = 0
        State.StreakTarget = math.random(15, 25)
        breakNextCycle = true
        log("streak breaker: next cycle is human/legit", Theme.warn)
    elseif Config.StreakBreaker and (State.StreakTarget or 0) == 0 then
        State.StreakTarget = math.random(15, 25)
    end
    -- human micro-break every 12-22 catches (SafeMode)
    if Config.SafeMode and Config.HumanBreaks and not State.QuestFishing and not State.OrnamentFishing then
        if (State.NextBreakCatch or 0) == 0 then
            State.NextBreakCatch = State.Catches + randInt(Config.BreakEveryMin, Config.BreakEveryMax)
        end
        if State.Catches >= State.NextBreakCatch then
            State.NextBreakCatch = State.Catches + randInt(Config.BreakEveryMin, Config.BreakEveryMax)
            State.BreakUntil = os.clock() + randInt(Config.BreakMinSec, Config.BreakMaxSec)
            State.OnBreak = true
            log("human break: pausing " .. string.format("%.0fs", State.BreakUntil - os.clock()), Theme.warn)
        end
    end
    if Config.AutoSell and Config.SellEveryCatches > 0 and State.CatchesSinceSell >= Config.SellEveryCatches then
        task.spawn(function() Fishing.sellNow() end)
    end
    if Config.AppraiseEnabled and Config.AppraiseFish ~= "" then
        task.spawn(function() Fishing.appraiseCurrent() end)
    end
    State.CurrentFish = "?"; State.CurrentRarity = "-"
    reelMemoryFish, reelMemoryBar = {}, {}
    setPhase("idle")
end

--== Fishing step (called every tick from main loop) ===========================
function Fishing.step()
    if not Config.AutoFish then
        if State.Phase ~= "idle" then releaseReelHold(); setPhase("idle") end
        return 0.15
    end

    local now = os.clock()

    -- long session break: AFK pause every SessionBreakEveryMin..Max minutes (SafeMode)
    if Config.SafeMode and Config.HumanBreaks and not State.OnBreak and not (State.QuestFishing or State.OrnamentFishing) then
        if (State.SessionBreakAt or 0) == 0 then
            State.SessionBreakAt = now + randInt(Config.SessionBreakEveryMin * 60, Config.SessionBreakEveryMax * 60)
        elseif now >= State.SessionBreakAt then
            State.SessionBreakAt = now + randInt(Config.SessionBreakEveryMin * 60, Config.SessionBreakEveryMax * 60)
            State.BreakUntil = now + randInt(Config.SessionBreakMinSec, Config.SessionBreakMaxSec)
            State.OnBreak = true
            log(string.format("session break: AFK pause %.0fs", State.BreakUntil - now), Theme.warn)
        end
    end

    -- human micro-break (SafeMode)
    if State.OnBreak then
        if now < State.BreakUntil then
            releaseReelHold(); mouseUp()
            if State.Phase ~= "idle" then setPhase("idle") end
            return 0.4
        end
        State.OnBreak = false
        State.PhaseSince = now
        log("human break over, resuming", Theme.good)
    end

    local rod = ensureRodEquipped()
    if not rod then
        if Config.AutoEquipRod then State.CurrentRod = "none" end
        return 0.4
    end
    State.CurrentRod = rod.Name

    -- emergency stall recovery (never fakes a catch: just releases input and re-syncs the phase)
    if Config.StallRecovery and State.Phase ~= "idle" and now - State.PhaseSince > Config.StallTimeout then
        log("stall detected (" .. State.Phase .. "), recovering", Theme.warn)
        releaseReelHold()
        mouseUp()
        setPhase("idle")
        State.NextCastAt = math.max(State.NextCastAt or 0, now + 0.35)
        return 0.1
    end

    local reel = getReelParts()
    local reelActive = reel and uiActive(reel.bar)
    local shakeBtn = getShakeButton()
    local shakeActive = shakeBtn and uiActive(shakeBtn) and shakeBtn.AbsoluteSize.X > 1 and shakeBtn.AbsoluteSize.Y > 1
    local casted = isCasted()

    -- while reeling
    if reelActive then
        if State.Phase ~= "reeling" then
            setPhase("reeling")
            State.reelNudged = nil
            State.ReelMinDur = 0.9 + math.random() * 1.5 -- human minigame duration (anti state-machine check)
            State.CurrentFish, State.CurrentRarity = scanFishFromReel(reel)
            State.CurrentFish = State.CurrentFish or "?"
            State.CurrentRarity = State.CurrentRarity or "-"
            log("reeling: " .. tostring(State.CurrentFish) .. " [" .. tostring(State.CurrentRarity) .. "]")
        end
        if now - lastFishScan > 0.4 then
            lastFishScan = now
            local n, r = scanFishFromReel(reel)
            if n and n ~= "" then State.CurrentFish = n end
            if r and r ~= "-" then State.CurrentRarity = r end
        end
        if Config.AutoReel then handleReel(reel) end
        local reaction = Config.ReelReaction > 0 and Config.ReelReaction or 0.006
        if Config.SafeMode then reaction = math.clamp(humanDelay(reaction, 0.25), 0.002, 0.06) end
        return reaction
    end

    if State.Phase == "reeling" then
        onCatchFinished()
        return 0.05
    end

    -- shake stage
    if shakeActive then
        if State.Phase ~= "shaking" then
            -- a bite arrived while the cast mouse button was still held: release it first
            if State.MouseDown then mouseUp() end
            setPhase("shaking")
        end
        if Config.AutoShake then
            enlargeShakeButton(shakeBtn)
            -- on mobile / Delta a simulated click may not register: only after a long stall (9s) and only once,
            -- fall back to signal clicks. Normal SafeMode shake stays click-based.
            local forceSignal = false
            if Config.SafeMode and (now - State.PhaseSince > 9) and type(firesignal) == "function" then
                if not State.shakeSignalLogged then
                    State.shakeSignalLogged = true
                    log("shake: clicks seem blocked, using signal fallback", Theme.warn)
                end
                forceSignal = true
            end
            clickShakeButton(shakeBtn, forceSignal)
        end
        return math.max(0.005, Config.ShakeInterval)
    end
    State.shakeSignalLogged = nil

    -- wait for bite
    if State.Phase == "casting" then
        -- holding mouse for manual cast
        local hold = State.castHold or Config.CastHoldTime
        if now - castPressAt >= hold then
            mouseUp()
            setPhase("waiting")
            log("cast released (input)", Theme.good)
        end
        return 0.02
    end

    if State.Phase == "waiting" or State.Phase == "shaking" then
        if State.Phase == "shaking" then setPhase("waiting") end
        -- casted bool from tool values; if tool doesn't expose it, keep waiting until UI or timeout
        if casted == false and now - State.PhaseSince > 2.5 then
            setPhase("idle")
        end
        return 0.05
    end

    -- line is already in the water (e.g. after a break or a UI desync): wait for a bite instead of re-casting.
    -- tried only once so a stale rod.values.casted value can never block casting forever.
    if casted and not State.CastedTried then
        State.CastedTried = true
        setPhase("waiting")
        return 0.05
    end

    -- idle -> cast (human pause between catches)
    if Config.AutoCast then
        if now < (State.NextCastAt or 0) then return 0.1 end
        local ok = doCast(rod)
        if ok then return 0.05 end
    end
    return 0.2
end

--== Direct actions (UI buttons) ===============================================
function Fishing.sellNow(force)
    local now = os.clock()
    -- throttle automatic attempts so a missing merchant/sell button never spams clicks/travel every tick
    if not force and now - (State.LastSellAttempt or 0) < 12 then return false end
    State.LastSellAttempt = now
    local sold = false
    -- 1) sell-anywhere pass
    if Config.UseSellAnywhere then
        sold = Game.clickGuiByKeywords({ "sell anywhere", "sell all", "quick sell" })
    end
    -- 2) merchant dialog / any Sell button
    if not sold then
        sold = Game.clickGuiByKeywords({ "sell all", "sell fish", "sell" }, 2)
    end
    -- 3) proximity prompts near merchant / sell keywords
    if not sold then
        sold = Game.firePromptsByKeywords({ "sell", "merchant" }, 6)
    end
    -- 4) direct remote discovery
    if not sold then
        sold = Game.fireRemoteByKeywords({ "sell" })
    end
    if sold then
        State.CatchesSinceSell = 0
        State.LastSellTime = os.clock()
        log("sell triggered", Theme.good)
    else
        log("sell: no sell interaction found (open merchant manually once)", Theme.warn)
    end
    return sold
end

function Fishing.favoriteCurrent()
    local ok = false
    pcall(function()
        local pg = getGui()
        if not pg then return end
        for _, obj in ipairs(pg:GetDescendants()) do
            if not (UI.screenGui and obj:IsDescendantOf(UI.screenGui)) and obj:IsA("GuiButton") and obj.Visible then
                local n = string.lower(obj.Name)
                local txt = ""
                pcall(function() if obj:IsA("TextButton") then txt = string.lower(obj.Text or "") end end)
                if (string.find(n, "favorite") or string.find(n, "star") or string.find(txt, "favorite")) and obj.Active ~= false then
                    if type(firesignal) == "function" then pcall(firesignal, obj.MouseButton1Click)
                    else obj.MouseButton1Click:Fire() end
                    ok = true
                    break
                end
            end
        end
    end)
    return ok
end

function Fishing.appraiseCurrent()
    if State.Appraisals >= Config.MaxAppraisals then
        Config.AppraiseEnabled = false
        log("appraise: max attempts reached", Theme.warn)
        return
    end
    State.Appraisals = State.Appraisals + 1
    local ok = Game.clickGuiByKeywords({ "appraise", "evaluate" }, 2)
    if not ok then ok = Game.firePromptsByKeywords({ "appraise", "evaluator" }, 5) end
    if not ok then ok = Game.fireRemoteByKeywords({ "appraise" }) end
    if ok then log("appraise attempt #" .. State.Appraisals) else log("appraise: no appraise interaction found", Theme.warn) end
    task.wait(1.2)
    if Config.StopWhenContains ~= "" then
        local pg = getGui()
        if pg then
            for _, obj in ipairs(pg:GetDescendants()) do
                if not (UI.screenGui and obj:IsDescendantOf(UI.screenGui)) and obj:IsA("TextLabel") and obj.Visible and string.find(string.lower(obj.Text or ""), string.lower(Config.StopWhenContains), 1, true) then
                    Config.AppraiseEnabled = false
                    log("appraise: found '" .. Config.StopWhenContains .. "', stopping", Theme.good)
                    break
                end
            end
        end
    end
end

Fishing.reset = function()
    releaseReelHold(); mouseUp(); setPhase("idle")
end
Fishing.setPhase = setPhase
Fishing.onCatchFinished = onCatchFinished

--==============================================================================
-- GENERIC GAME INTERACTION HELPERS
--==============================================================================
Game = {}

local function containsAny(text, keywords)
    if type(text) ~= "string" then return false end
    local lower = string.lower(text)
    for _, kw in ipairs(keywords) do
        if lower:find(string.lower(kw), 1, true) then return true end
    end
    return false
end

local function kwList(str)
    local out = {}
    for part in string.gmatch(str or "", "[^,%s]+") do table.insert(out, part) end
    return out
end

-- comma/semicolon separated phrases (keeps spaces inside a keyword, e.g. "Golden Bait")
local function commaList(str)
    local out = {}
    for part in string.gmatch(tostring(str or ""), "[^,;]+") do
        local s = string.match(part, "^%s*(.-)%s*$")
        if s and s ~= "" then table.insert(out, s) end
    end
    return out
end

function Game.visibleButtons(pg)
    local out = {}
    pg = pg or getGui()
    if not pg then return out end
    local n = 0
    for _, obj in ipairs(pg:GetDescendants()) do
        n = n + 1
        if n > 8000 then break end
        -- never click our own GUI (on Delta the fallback parent is PlayerGui, so our buttons ARE in PlayerGui)
        if not (UI.screenGui and obj:IsDescendantOf(UI.screenGui)) and obj:IsA("GuiButton") and obj.Visible then
            local pos, size = obj.AbsolutePosition, obj.AbsoluteSize
            if pos and size and size.X > 1 and size.Y > 1 and pos.X > -50 and pos.Y > -50 then
                table.insert(out, obj)
            end
        end
    end
    return out
end

function Game.clickGuiByKeywords(keywords, maxHits)
    if type(keywords) == "string" then keywords = kwList(keywords) end
    maxHits = maxHits or 1
    local clicked, hits = false, 0
    for _, obj in ipairs(Game.visibleButtons()) do
        if hits >= maxHits then break end
        if obj.Active ~= false then
            local txt = ""
            pcall(function() if obj:IsA("TextButton") then txt = obj.Text or "" end end)
            if containsAny(obj.Name, keywords) or containsAny(txt, keywords) then
                if clickButton(obj) then
                    clicked = true
                    hits = hits + 1
                end
            end
        end
    end
    return clicked
end

function Game.firePromptsByKeywords(keywords, maxDist, maxHits)
    if type(keywords) == "string" then keywords = kwList(keywords) end
    maxHits = maxHits or 3
    local hrp = getHRP()
    if not hrp then return false end
    local fired, hits = false, 0
    local ok = pcall(function()
        for _, obj in ipairs(workspace:GetDescendants()) do
            if hits >= maxHits then break end
            if obj:IsA("ProximityPrompt") and obj.Enabled then
                local parentName = obj.Parent and obj.Parent.Name or ""
                local grandName = obj.Parent and obj.Parent.Parent and obj.Parent.Parent.Name or ""
                if containsAny(obj.Name, keywords) or containsAny(parentName, keywords) or containsAny(grandName, keywords) then
                    local pos = obj.Parent and obj.Parent:IsA("BasePart") and obj.Parent.Position or nil
                    if not pos and obj.Parent then
                        local p = obj.Parent:FindFirstChildWhichIsA("BasePart", true)
                        pos = p and p.Position
                    end
                    if pos and (not maxDist or (pos - hrp.Position).Magnitude <= maxDist) then
                        firePrompt(obj)
                        fired = true
                        hits = hits + 1
                    end
                end
            end
        end
    end)
    if not ok then log("prompt scan error", Theme.warn) end
    return fired
end

function Game.fireRemoteByKeywords(keywords, args)
    if type(keywords) == "string" then keywords = kwList(keywords) end
    local fired = false
    local roots = { ReplicatedStorage }
    local ev = ReplicatedStorage:FindFirstChild("events")
    if ev then table.insert(roots, 1, ev) end
    for _, root in ipairs(roots) do
        local ok = pcall(function()
            for _, obj in ipairs(root:GetDescendants()) do
                if (obj:IsA("RemoteEvent") or obj:IsA("RemoteFunction")) and containsAny(obj.Name, keywords) then
                    local names = { obj.Name, (obj.Parent and obj.Parent.Name) or "" }
                    if containsAny(table.concat(names, " "), keywords) then
                        pcall(function()
                            if obj:IsA("RemoteEvent") then
                                obj:FireServer(unpack(args or {}))
                            else
                                obj:InvokeServer(unpack(args or {}))
                            end
                        end)
                        fired = true
                    end
                end
            end
        end)
        if fired then break end
    end
    return fired
end

function Game.listPrompts(keywords)
    local out = {}
    for _, obj in ipairs(workspace:GetDescendants()) do
        if obj:IsA("ProximityPrompt") and obj.Enabled then
            local parentName = obj.Parent and obj.Parent.Name or ""
            if #keywords == 0 or containsAny(obj.Name, keywords) or containsAny(parentName, keywords) then
                table.insert(out, obj)
            end
        end
    end
    return out
end

--==============================================================================
-- TRAVEL / TELEPORT
--==============================================================================
local Locations = {
    { Name = "Moosewood", Position = Vector3.new(500, 161, 235), Cat = "Surface" },
    { Name = "Roslit Bay", Position = Vector3.new(-1720, 148, 733), Cat = "Surface" },
    { Name = "Mushgrove", Position = Vector3.new(2459, 131, -646), Cat = "Surface" },
    { Name = "Snowcap", Position = Vector3.new(2649, 156, 2402), Cat = "Surface" },
    { Name = "Terrapin", Position = Vector3.new(-223, 155, 1996), Cat = "Surface" },
    { Name = "Ancient Isle", Position = Vector3.new(5965, 259, 225), Cat = "Surface" },
    { Name = "Lost Jungle", Position = Vector3.new(-2717, 154, -2026), Cat = "Surface" },
    { Name = "Forsaken Shores", Position = Vector3.new(-2810, 211, 1539), Cat = "Surface" },
    { Name = "Sunstone", Position = Vector3.new(-930, 226, -993), Cat = "Surface" },
    { Name = "Northern Expedition", Position = Vector3.new(19939, 1212, 5277), Cat = "Surface" },
    { Name = "Boreal Pines", Position = Vector3.new(21577, 135, 4136), Cat = "Surface" },
    { Name = "Treasure Island", Position = Vector3.new(8197, 230, -17186), Cat = "Surface" },
    { Name = "Castaway Cliffs", Position = Vector3.new(549, 310, -2037), Cat = "Surface" },
    { Name = "Scoria Reach", Position = Vector3.new(-5095, 146, -1500), Cat = "Surface" },
    { Name = "Grand Reef", Position = Vector3.new(-3591, 146, 494), Cat = "Surface" },
    { Name = "Clouds", Position = Vector3.new(1495, 2601, -1727), Cat = "Surface" },
    { Name = "Everturn Forest", Position = Vector3.new(2530, 185, -2619), Cat = "Surface" },
    { Name = "The Depths", Position = Vector3.new(946, -711, 1232), Cat = "Deep" },
    { Name = "Atlantis", Position = Vector3.new(-4301, -603, 1816), Cat = "Deep" },
    { Name = "Tidefall", Position = Vector3.new(2877, -1100, -50), Cat = "Deep" },
    { Name = "Keepers Altar", Position = Vector3.new(1350, -805, -62), Cat = "Deep" },
    { Name = "Desolate Deep", Position = Vector3.new(-1658, -214, -2847), Cat = "Deep" },
    { Name = "Crystal Cove", Position = Vector3.new(1349, -596, 2331), Cat = "Deep" },
    { Name = "Mineshaft", Position = Vector3.new(-739, -864, -158), Cat = "Deep" },
    { Name = "Vertigo", Position = Vector3.new(-126, -515, 1143), Cat = "Deep" },
    { Name = "Luminescent Cavern", Position = Vector3.new(-1093, -336, -4128), Cat = "Deep" },
    { Name = "Toxic Grove", Position = Vector3.new(-2516, -276, -2354), Cat = "Deep" },
    { Name = "Living Garden", Position = Vector3.new(-2387, -316, -2769), Cat = "Deep" },
    { Name = "Forgotten Temple", Position = Vector3.new(-4862, -1792, -10114), Cat = "Special" },
    { Name = "Calm Zone", Position = Vector3.new(-4221, -11175, 3874), Cat = "Special" },
    { Name = "Abyssal Zenith", Position = Vector3.new(-13454, -11035, 197), Cat = "Special" },
    { Name = "Veil of Forsaken", Position = Vector3.new(-2528, -11220, 6943), Cat = "Special" },
    { Name = "Challenger's Deep", Position = Vector3.new(-759, -3283, -665), Cat = "Special" },
    { Name = "Cultist Lair", Position = Vector3.new(4468, -2687, -4675), Cat = "Special" },
    { Name = "Volcanic Vents", Position = Vector3.new(-3474, -2257, 3847), Cat = "Special" },
    { Name = "The Void", Position = Vector3.new(-32096, 9997, -23304), Cat = "Special" },
}

local Travel = {}

function Travel.setPosition(pos)
    local hrp = getHRP()
    if not hrp then return false end
    local ok = pcall(function() hrp.CFrame = CFrame.new(pos) end)
    return ok
end

function Travel.glideTo(pos, speed)
    local hrp = getHRP()
    if not hrp then return false end
    speed = speed or Config.GlideSpeed
    local startPos = hrp.Position
    local dist = (pos - startPos).Magnitude
    if dist < 1 then return Travel.setPosition(pos) end
    local hum = getHum()
    local duration = math.max(0.1, dist / math.max(1, speed))
    pcall(function() hrp.Anchored = true end)
    if hum then pcall(function() hum.PlatformStand = true end) end
    local t0 = os.clock()
    while os.clock() - t0 < duration do
        if not hrp.Parent then break end -- character reset mid-flight
        local a = math.clamp((os.clock() - t0) / duration, 0, 1)
        local p = startPos:Lerp(pos, a)
        pcall(function() hrp.CFrame = CFrame.new(p) end)
        RunService.Heartbeat:Wait()
    end
    pcall(function() hrp.CFrame = CFrame.new(pos) end)
    pcall(function() hrp.Anchored = false end)
    if hum then pcall(function() hum.PlatformStand = false end) end
    return true
end

function Travel.goToLocation(pos)
    if Config.GlideSpeed >= 200 then
        return Travel.setPosition(pos)
    end
    return Travel.glideTo(pos, Config.GlideSpeed)
end

function Travel.nearbyNPCs(keywords)
    local out = {}
    local hrp = getHRP()
    if not hrp then return out end
    keywords = keywords or {}
    pcall(function()
        for _, obj in ipairs(workspace:GetDescendants()) do
            if obj:IsA("Model") and obj:FindFirstChildOfClass("Humanoid") then
                local name = obj.Name
                if #keywords == 0 or containsAny(name, keywords) then
                    local head = obj:FindFirstChild("Head") or obj:FindFirstChild("HumanoidRootPart")
                    if head and head:IsA("BasePart") and head.Position.Y > -200 then
                        table.insert(out, { model = obj, name = name, pos = head.Position, dist = (head.Position - hrp.Position).Magnitude })
                    end
                end
            end
        end
    end)
    table.sort(out, function(a, b) return a.dist < b.dist end)
    return out
end

function Travel.goToIsland(name)
    for _, loc in ipairs(Locations) do
        if string.find(string.lower(loc.Name), string.lower(name), 1, true) then
            return Travel.goToLocation(loc.Position)
        end
    end
    return false
end

function Travel.islandHop()
    local list = {}
    for _, loc in ipairs(Locations) do if loc.Cat == "Surface" then table.insert(list, loc) end end
    local pick = list[math.random(1, #list)]
    log("island hop -> " .. pick.Name)
    Travel.goToLocation(pick.Position)
end

Travel.Locations = Locations

--==============================================================================
-- EVENTS: SANTA QUEST / ORNAMENT RUSH / GENERIC EVENT FARM
--==============================================================================
local Events = {}
local seenEvents = setmetatable({}, { __mode = "k" }) -- weak keys: destroyed event objects get collected

local function eventKeywords()
    return kwList(Config.EventKeywords)
end

function Events.findEventObjects(keywords)
    keywords = keywords or eventKeywords()
    local out = {}
    local char = LocalPlayer.Character
    local n = 0
    local ok = pcall(function()
        for _, obj in ipairs(workspace:GetDescendants()) do
            n = n + 1
            if n > 60000 then break end -- keep the scanner light on huge maps
            if obj:IsA("BasePart") or obj:IsA("Model") or obj:IsA("ProximityPrompt") then
                local name = obj.Name
                if name and #name > 2 and containsAny(name, keywords) then
                    if not (char and obj:IsDescendantOf(char)) and not obj:IsA("Terrain") then
                        table.insert(out, obj)
                    end
                end
            end
        end
    end)
    return out
end

local function primaryPos(obj)
    if obj:IsA("BasePart") then return obj.Position end
    if obj:IsA("ProximityPrompt") then
        local p = obj.Parent and obj.Parent:FindFirstChildWhichIsA("BasePart", true)
        return p and p.Position or nil
    end
    if obj:IsA("Model") then
        local ok, pivot = pcall(function() return obj:GetPivot().Position end)
        return ok and pivot or nil
    end
    return nil
end

function Events.scan()
    local found = Events.findEventObjects()
    if not State.EventSeeded then
        -- first pass only seeds the cache so already-present map objects don't spam notifications
        State.EventSeeded = true
        for _, obj in ipairs(found) do seenEvents[obj] = os.clock() end
        return {}, found
    end
    local hrp = getHRP()
    local newOnes = {}
    for _, obj in ipairs(found) do
        if not seenEvents[obj] then
            seenEvents[obj] = os.clock()
            local pos = primaryPos(obj)
            if pos and (not hrp or (pos - hrp.Position).Magnitude < 4000) then
                table.insert(newOnes, { name = obj.Name, pos = pos })
            end
        end
    end
    return newOnes, found
end

-- Auto collect event objects (Ornament Rush / generic)
function Events.collectLoop(obj)
    local pos = primaryPos(obj)
    if not pos then return false end
    local hrp = getHRP()
    if hrp and (hrp.Position - pos).Magnitude > math.max(6, Config.WalkRange) then
        Travel.goToLocation(pos + Vector3.new(0, 3, 0))
    end
    local done = false
    -- prompts on the object first
    for _, d in ipairs(obj:GetDescendants()) do
        if d:IsA("ProximityPrompt") and d.Enabled then
            if type(fireproximityprompt) == "function" then pcall(fireproximityprompt, d) end
            done = true
        end
    end
    if not done and obj:IsA("ProximityPrompt") and obj.Enabled then
        if type(fireproximityprompt) == "function" then pcall(fireproximityprompt, obj) end
        done = true
    end
    if not done then
        -- touch collection: nudge onto the part
        if obj:IsA("BasePart") then
            local hrp2 = getHRP()
            if hrp2 then pcall(function() hrp2.CFrame = CFrame.new(obj.Position + Vector3.new(0, 2, 0)) end) end
            done = true
        end
    end
    return done
end

function Events.ornamentRushStep()
    local best, bestDist = nil, math.huge
    local hrp = getHRP()
    if not hrp then return 0.5 end
    local ok = pcall(function()
        for _, obj in ipairs(workspace:GetDescendants()) do
            local n = obj.Name
            if (obj:IsA("BasePart") or obj:IsA("Model")) and n and string.find(string.lower(n), "ornament", 1, true) then
                local pos = primaryPos(obj)
                if pos then
                    local d = (pos - hrp.Position).Magnitude
                    if d < bestDist then best, bestDist = obj, d end
                end
            end
        end
    end)
    if best and bestDist < 8000 then
        Events.collectLoop(best)
        log("ornament rush: collecting " .. best.Name, Theme.accent)
        return 0.25
    end
    return 0.6
end

function Events.santaQuestStep()
    -- 1) ensure quest rod if configured
    if Config.AutoQuestRods and Config.QuestRod ~= "" then
        local rod = getRod()
        if not rod or not string.find(string.lower(rod.Name), string.lower(Config.QuestRod), 1, true) then
            for _, r in ipairs(listRods()) do
                if string.find(string.lower(r.Name), string.lower(Config.QuestRod), 1, true) then
                    equipTool(r); break
                end
            end
        end
    end
    -- 2) click santa/quest UI buttons and fire quest prompts/remotes
    local clicked = Game.clickGuiByKeywords({ "santa", "quest", "deliver", "gift", "accept", "complete", "turn in", "claim" }, 2)
    local prompt = Game.firePromptsByKeywords({ "santa", "quest", "gift", "deliver" }, 10)
    local remote = false
    if not clicked and not prompt then
        remote = Game.fireRemoteByKeywords({ "santa", "quest", "deliver" }, {})
    end
    -- 3) Lullaby Metronome rod ability (if UI exposes it)
    if Config.LullabyMetronome then
        Game.clickGuiByKeywords({ "lullaby", "metronome", "ability" }, 2)
    end
    if clicked or prompt or remote then
        log("santa quest: interaction triggered", Theme.accent)
    end
    return 0.8
end

--==============================================================================
-- ITEMS: TOTEM / BAIT / CAGES
--==============================================================================
local Items = {}

local function hotbarItems()
    local out = {}
    local pg = getGui()
    if not pg then return out end
    local backpack = pg:FindFirstChild("backpack")
    local hotbar = backpack and backpack:FindFirstChild("hotbar")
    if not hotbar then return out end
    local templates = {}
    for _, btn in ipairs(hotbar:GetChildren()) do
        if btn:IsA("ImageButton") and btn.Name == "ItemTemplate" then table.insert(templates, btn) end
    end
    -- child order is not guaranteed to be slot order: sort by LayoutOrder, then screen X
    table.sort(templates, function(a, b)
        if a.LayoutOrder ~= b.LayoutOrder then return a.LayoutOrder < b.LayoutOrder end
        return a.AbsolutePosition.X < b.AbsolutePosition.X
    end)
    for slot, btn in ipairs(templates) do
        local label = btn:FindFirstChild("ItemName")
        local text = (label and label:IsA("TextLabel") and label.Text) or ""
        out[slot] = { slot = slot, text = text, button = btn }
    end
    return out
end

local keyForSlot = { Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four, Enum.KeyCode.Five, Enum.KeyCode.Six, Enum.KeyCode.Seven, Enum.KeyCode.Eight, Enum.KeyCode.Nine, Enum.KeyCode.Zero }

function Items.useHotbarItem(keyword)
    if keyword == "" then return false end
    local items = hotbarItems()
    for slot = 1, 10 do
        local it = items[slot]
        if it and it.text ~= "" and string.find(string.lower(it.text), string.lower(keyword), 1, true) then
            local kc = keyForSlot[slot]
            if type(keypress) == "function" and kc then
                pressKey(kc, 0.08)
                return true
            end
            -- Delta/mobile: no keypress function -> click the hotbar slot button itself
            if clickButton(it.button) then return true end
            if kc then pressKey(kc, 0.08); return true end
        end
    end
    -- fallback: backpack tools
    local bp = getBackpack()
    if bp then
        for _, tool in ipairs(bp:GetChildren()) do
            if tool:IsA("Tool") and string.find(string.lower(tool.Name), string.lower(keyword), 1, true) then
                equipTool(tool); return true
            end
        end
    end
    return false
end

function Items.useTotem()
    local used = Items.useHotbarItem(Config.TotemName)
    if not used then
        -- maybe totem gets consumed via prompt on a totem stand
        used = Game.firePromptsByKeywords({ "totem" }, 14)
    end
    if used then State.LastTotemTime = os.clock(); log("totem used: " .. Config.TotemName) end
    return used
end

function Items.useBait()
    local ok = false
    if Config.BaitPriority ~= "" then
        for _, bait in ipairs(commaList(Config.BaitPriority)) do
            if Items.useHotbarItem(bait) then ok = true; break end
        end
    end
    if not ok then ok = Items.useHotbarItem("bait") end
    if not ok then ok = Game.clickGuiByKeywords({ "bait", "equip bait" }, 2) end
    return ok
end

function Items.claimCages()
    local ok = Game.firePromptsByKeywords({ "cage", "crab", "trap" }, 20)
    if not ok then ok = Game.clickGuiByKeywords({ "claim cage", "crab cage", "collect" }, 2) end
    if not ok then ok = Game.fireRemoteByKeywords({ "cage", "crab" }, {}) end
    return ok
end

--==============================================================================
-- EXTRAS: FLY, ANTI-IDLE, FPS CAP, 3D RENDER
--==============================================================================
local Extras = {}

function Extras.setFly(on)
    Config.Fly = on
    State.FlyEnabled = on
    local hrp = getHRP()
    if hrp then pcall(function() hrp.Anchored = false end) end
    if on then
        State.FlyLoop = (State.FlyLoop or 0) + 1
        local myLoop = State.FlyLoop
        task.spawn(function()
            while Config.Fly and State.FlyLoop == myLoop do
                local char = getCharacter(); local root = char and char:FindFirstChild("HumanoidRootPart")
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                if root and hum then
                    local cam = workspace.CurrentCamera
                    if cam then
                        local move = Vector3.zero
                        local dirs = {
                            { key = Enum.KeyCode.W, vec = cam.CFrame.LookVector },
                            { key = Enum.KeyCode.S, vec = -cam.CFrame.LookVector },
                            { key = Enum.KeyCode.A, vec = -cam.CFrame.RightVector },
                            { key = Enum.KeyCode.D, vec = cam.CFrame.RightVector },
                            { key = Enum.KeyCode.Space, vec = Vector3.new(0, 1, 0) },
                            { key = Enum.KeyCode.LeftControl, vec = Vector3.new(0, -1, 0) },
                        }
                        for _, d in ipairs(dirs) do
                            if UserInputService:IsKeyDown(d.key) then move = move + d.vec end
                        end
                        if move.Magnitude > 0 then
                            local speed = (Config.FlySpeed or 60) * (UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) and 2 or 1) * 0.5
                            pcall(function() root.CFrame = root.CFrame + move.Unit * speed * 0.03 end)
                        end
                    end
                    pcall(function() root.AssemblyLinearVelocity = Vector3.zero end)
                    pcall(function() hum.PlatformStand = true end)
                end
                task.wait(0.03)
            end
            local h = getHum(); if h then pcall(function() h.PlatformStand = false end) end
        end)
    else
        local h = getHum(); if h then pcall(function() h.PlatformStand = false end) end
    end
end

function Extras.rejoinServer()
    pcall(function()
        TeleportService:Teleport(game.PlaceId, LocalPlayer)
    end)
end

function Extras.setRendering(enabled)
    pcall(function() RunService:Set3dRenderingEnabled(enabled) end)
end

function Extras.removeAFK()
    pcall(function() LocalPlayer:SetAttribute("AFK", false) end)
    pcall(function() LocalPlayer:SetAttribute("afk", false) end)
end

-- sets the engine frame cap via the executor's setfpscap when available; returns false if unsupported
function Extras.applyFpsCap()
    if type(setfpscap) ~= "function" then return false end
    local limit = Config.FPSCapEnabled and math.clamp(tonumber(Config.FPS) or 60, 10, 240) or 9999
    local ok = pcall(setfpscap, limit)
    return ok
end

--==============================================================================
-- ALL FEATURE LOOPS
--==============================================================================
local function startLoops()
    -- main automation loop
    task.spawn(function()
        while true do
            local ok = safe(function()
                if Config.AutoFish then
                    local dt = Fishing.step()
                    task.wait(dt)
                else
                    -- keep UI responsive when fishing is off
                    if State.Phase ~= "idle" then Fishing.reset() end
                    task.wait(0.1)
                end
            end)
            if not ok then task.wait(0.3) end -- never spin on a persistent error
        end
    end)

    -- economy / items loop
    task.spawn(function()
        while true do
            local ok = safe(function()
                local now = os.clock()
                if Config.AutoSell and now - (State.LastSellAttempt or 0) > 12 then
                    local byCatches = Config.SellEveryCatches > 0 and State.CatchesSinceSell >= Config.SellEveryCatches
                    local byTime = Config.SellEveryMinutes > 0 and State.CatchesSinceSell > 0 and (now - State.LastSellTime) >= Config.SellEveryMinutes * 60
                    if byCatches or byTime then
                        if Config.GoToMerchant then
                            local npcs = Travel.nearbyNPCs({ "merchant", "shop", "seller", "trader" })
                            if npcs[1] and getHRP() and (npcs[1].pos - getHRP().Position).Magnitude > 20 then
                                Travel.goToLocation(npcs[1].pos + Vector3.new(0, 0, 4))
                            end
                        end
                        task.wait(0.4)
                        Fishing.sellNow()
                    end
                end
                if Config.AutoClaimDaily and now - (State.LastDaily or 0) > 30 then
                    State.LastDaily = now
                    if Game.clickGuiByKeywords({ "claim", "daily", "reward" }, 2) then log("daily reward claimed") end
                    Game.fireRemoteByKeywords({ "daily", "claimreward", "reward" }, {})
                end
                if Config.AutoAdvent and now - (State.LastAdvent or 0) > 30 then
                    State.LastAdvent = now
                    if Game.clickGuiByKeywords({ "advent", "calendar", "day" }, 3) then log("advent day claimed") end
                    Game.fireRemoteByKeywords({ "advent", "calendar" }, {})
                end
                if Config.AutoRefreshShop and now - (State.LastRefresh or 0) > 20 then
                    State.LastRefresh = now
                    if Game.clickGuiByKeywords({ "refresh", "reroll", "restock" }, 3) then log("shop refreshed") end
                end
                if Config.AutoClaimCages and now - (State.LastCage or 0) > 8 then
                    State.LastCage = now
                    if Items.claimCages() then log("crab cage claimed", Theme.good) end
                end
                if Config.AutoBait and now - (State.LastBait or 0) > 15 then
                    State.LastBait = now
                    Items.useBait()
                end
                if Config.AutoUseTotem and now - State.LastTotemTime >= Config.TotemInterval then
                    Items.useTotem()
                end
            end)
            if not ok then task.wait(0.3) end
            task.wait(0.5)
        end
    end)

    -- events loop: detection, auto santa quest, auto ornament rush, auto event
    task.spawn(function()
        while true do
            local ok = safe(function()
                local newOnes = {}
                local scanNow = os.clock()
                if scanNow - (State.LastEventScan or 0) > 2 then -- workspace scan is heavy: at most once per 2s
                    State.LastEventScan = scanNow
                    newOnes = Events.scan()
                end
                if #newOnes > 0 then
                    for _, e in ipairs(newOnes) do
                        log("event object detected: " .. e.name, Theme.accent)
                        if Config.SendEvents then sendEmbed("Event detected", "**" .. e.name .. "** appeared in the server.", 0x9B59B6) end
                    end
                    if Config.EventNotify and os.clock() - State.LastEventNotify > 10 then
                        State.LastEventNotify = os.clock()
                        notify("Event", newOnes[1].name .. " detected", 4)
                    end
                end
                if Config.AutoSantaQuest then Events.santaQuestStep() end
                if Config.AutoOrnamentRush then Events.ornamentRushStep() end
                if Config.AutoEvent and #newOnes > 0 then
                    local pos = newOnes[1].pos
                    if pos then
                        Travel.goToLocation(pos + Vector3.new(0, 3, 0))
                        Game.firePromptsByKeywords(kwList(Config.EventKeywords), 15)
                    end
                end
                if Config.IslandHop and os.clock() - State.LastIslandHop > Config.IslandHopDelay then
                    State.LastIslandHop = os.clock()
                    Travel.islandHop()
                end
            end)
            if not ok then task.wait(0.3) end
            task.wait(Config.AutoOrnamentRush and 0.25 or 1)
        end
    end)

    -- extras loop: anti-idle, walk speed, fps, afk tag
    task.spawn(function()
        local lastIdle = os.clock()
        local lastTag = 0
        while true do
            local ok = safe(function()
                if Config.AntiIdle and os.clock() - lastIdle > 55 then
                    lastIdle = os.clock()
                    pressKey(Enum.KeyCode.Period, 0.05)
                end
                if Config.AntiIdle and os.clock() - lastTag > 5 then
                    lastTag = os.clock()
                    Extras.removeAFK()
                end
                local hum = getHum()
                if hum then
                    if Config.WalkSpeedEnabled then hum.WalkSpeed = Config.WalkSpeed
                    elseif not Config.WalkSpeedEnabled and State.LastWalkSpeedSet then hum.WalkSpeed = 16; State.LastWalkSpeedSet = false end
                    if Config.WalkSpeedEnabled then State.LastWalkSpeedSet = true end
                end
            end)
            if not ok then task.wait(0.3) end
            task.wait(1)
        end
    end)

    -- fps cap loop: applies setfpscap only when the toggle/value changes (no per-frame work)
    task.spawn(function()
        local lastApplied = nil
        while true do
            local ok = safe(function()
                local want = Config.FPSCapEnabled and ("on:" .. tostring(Config.FPS)) or "off"
                if want ~= lastApplied then
                    lastApplied = want
                    local applied = Extras.applyFpsCap()
                    if Config.FPSCapEnabled then
                        if applied then
                            log("FPS cap set to " .. tostring(Config.FPS), Theme.good)
                        elseif not State.FpsCapWarned then
                            State.FpsCapWarned = true
                            log("FPS cap: this executor has no setfpscap(), toggle has no effect", Theme.warn)
                        end
                    elseif applied then
                        log("FPS cap removed")
                    end
                end
            end)
            if not ok then task.wait(0.3) end
            task.wait(1)
        end
    end)
end

--==============================================================================
-- STATUS REFRESH LOOP
--==============================================================================
local function startStatusLoop()
    task.spawn(function()
        while true do
            pcall(function()
                local phase = State.Phase
                local running = Config.AutoFish
                local keyName = string.upper(tostring(Config.KeyMenu or "RightShift"))
                local label, color
                if State.OnBreak then
                    label = string.format("BREAK %.0fs", math.max(0, (State.BreakUntil or 0) - os.clock()))
                    color = Theme.warn
                elseif running then
                    label = "RUNNING  " .. string.upper(phase)
                    color = Theme.good
                else
                    label = "IDLE"
                    color = Theme.muted
                end
                local tags = {}
                if Config.AutoSantaQuest then table.insert(tags, "Q") end
                if Config.AutoOrnamentRush then table.insert(tags, "O") end
                if #tags > 0 then label = label .. " [" .. table.concat(tags, "/") .. "]" end
                UI.setStatus(label .. "  [" .. keyName .. "]", color)
                if UI.updateStatusLabels then UI.updateStatusLabels() end
            end)
            task.wait(0.35)
        end
    end)
end

--==============================================================================
-- SANTA QUEST (14 quests) + ORNAMENT RUSH engines
-- Workspace / GUI / prompt / remote keyword discovery, human-paced execution
--==============================================================================
local Santa = {}
local Ornament = {}

local function parseKw(x)
    if type(x) == "table" then return x end
    local out = {}
    for part in string.gmatch(tostring(x or ""), "[^,]+") do
        local s = string.match(part, "^%s*(.-)%s*$")
        if s and s ~= "" then table.insert(out, s) end
    end
    return out
end

--== throttled workspace scan ==================================================
local Scan = { at = 0, prompts = {}, named = {} }

local function promptPos(p)
    local parent = p.Parent
    if not parent then return nil end
    if parent:IsA("BasePart") then return parent.Position end
    local part = parent:FindFirstChildWhichIsA("BasePart", true)
    if part then return part.Position end
    if parent:IsA("Model") then
        local ok, pivot = pcall(function() return parent:GetPivot().Position end)
        if ok then return pivot end
    end
    return nil
end

local function refreshScan(force)
    local now = os.clock()
    if not force and now - Scan.at < 1.2 then return end
    Scan.at = now
    local prompts, named = {}, {}
    local char = LocalPlayer.Character
    local queue = { { workspace, 0 } }
    local head, count = 1, 0
    while head <= #queue and count < 45000 do
        local node = queue[head]; head = head + 1
        local ok, kids = pcall(function() return node[1]:GetChildren() end)
        if ok then
            for _, ch in ipairs(kids) do
                count = count + 1
                if not (char and ch:IsDescendantOf(char)) then
                    local cls = ch.ClassName
                    if cls == "ProximityPrompt" then
                        if ch.Enabled then table.insert(prompts, ch) end
                    elseif cls == "Model" or cls == "BasePart" or cls == "MeshPart" or cls == "UnionOperation" or cls == "Part" then
                        if #ch.Name >= 2 then table.insert(named, ch) end
                    end
                    -- parts must be expanded too: ProximityPrompts/ClickDetectors live inside them
                    if node[2] < 7 and (cls == "Model" or cls == "Folder" or cls == "Workspace" or cls == "Configuration"
                        or string.find(cls, "Part", 1, true) or cls == "UnionOperation" or cls == "Seat"
                        or cls == "VehicleSeat" or cls == "Accessory" or cls == "Tool" or cls == "ClickDetector") then
                        table.insert(queue, { ch, node[2] + 1 })
                    end
                end
            end
        end
    end
    Scan.prompts, Scan.named = prompts, named
end

local function objPos(obj)
    if not obj then return nil end
    if obj:IsA("BasePart") then return obj.Position end
    if obj:IsA("Model") then
        local ok, pivot = pcall(function() return obj:GetPivot().Position end)
        if ok then return pivot end
        local part = obj:FindFirstChildWhichIsA("BasePart", true)
        return part and part.Position or nil
    end
    if obj:IsA("ProximityPrompt") then return promptPos(obj) end
    return nil
end

-- all matching objects sorted by keyword priority, then distance
local function findAll(keywords, filter)
    refreshScan()
    keywords = parseKw(keywords)
    local hrp = getHRP()
    local out = {}
    for _, obj in ipairs(Scan.named) do
        if not filter or filter(obj) then
            local lname = string.lower(obj.Name)
            for i, kw in ipairs(keywords) do
                if string.find(lname, string.lower(kw), 1, true) then
                    local pos = objPos(obj)
                    if pos then
                        local d = hrp and (pos - hrp.Position).Magnitude or 0
                        table.insert(out, { obj = obj, pos = pos, dist = d, pri = i })
                    end
                    break
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.pri ~= b.pri then return a.pri < b.pri end
        return a.dist < b.dist
    end)
    return out
end

local function findNamed(keywords, filter)
    local list = findAll(keywords, filter)
    return list[1] and list[1].obj or nil, list[1] and list[1].pos or nil
end

local function isNPC(obj)
    return obj:IsA("Model") and obj:FindFirstChildOfClass("Humanoid") ~= nil
end

local function findNPC(keywords)
    local list = findAll(keywords, isNPC)
    return list[1] and list[1].obj or nil, list[1] and list[1].pos or nil
end

local function findAllPrompts(keywords, maxDist)
    refreshScan()
    keywords = parseKw(keywords)
    local hrp = getHRP()
    local out = {}
    for _, p in ipairs(Scan.prompts) do
        if p.Enabled then
            local par = p.Parent
            local gp = par and par.Parent
            local hay = string.lower((p.Name or "") .. " " .. (par and par.Name or "") .. " " .. (gp and gp.Name or ""))
            for i, kw in ipairs(keywords) do
                if string.find(hay, string.lower(kw), 1, true) then
                    local pos = promptPos(p)
                    local d = (pos and hrp) and (pos - hrp.Position).Magnitude or 99999
                    if not maxDist or d <= maxDist then
                        table.insert(out, { prompt = p, pos = pos, dist = d, pri = i })
                    end
                    break
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.pri ~= b.pri then return a.pri < b.pri end
        return a.dist < b.dist
    end)
    return out
end

local function findPrompt(keywords, maxDist)
    local list = findAllPrompts(keywords, maxDist)
    return list[1] and list[1].prompt or nil, list[1] and list[1].pos or nil
end

--== movement / interaction ====================================================
local function gotoPos(pos, spread)
    if not pos then return false end
    local hrp = getHRP()
    if not hrp then return false end
    spread = spread or 5
    local target = pos + Vector3.new((math.random() - 0.5) * spread, 4, (math.random() - 0.5) * spread)
    local d = (target - hrp.Position).Magnitude
    if d < 6 then return true end
    if d <= 220 and Config.GlideSpeed < 200 then
        return Travel.glideTo(target, Config.GlideSpeed)
    end
    return Travel.setPosition(target)
end

local function interactObj(obj)
    if not obj then return false end
    if obj:IsA("ProximityPrompt") then return firePrompt(obj) end
    local did = false
    if obj:IsA("Model") or obj:IsA("BasePart") then
        for _, d in ipairs(obj:GetDescendants()) do
            if d:IsA("ProximityPrompt") and d.Enabled and not did then
                firePrompt(d)
                did = true
            end
        end
        if not did then
            local cd = obj:FindFirstChildWhichIsA("ClickDetector", true)
            if cd then
                fireClickDetector(cd)
                did = true
            end
        end
        if not did then
            local part = obj:IsA("BasePart") and obj or obj:FindFirstChildWhichIsA("BasePart", true)
            if part then
                local hrp = getHRP()
                if hrp then
                    pcall(function() hrp.CFrame = CFrame.new(part.Position + Vector3.new(0, 3, 0)) end)
                    fireTouch(part)
                    did = true
                end
            end
        end
    end
    return did
end

--== GUI text reader (excludes our own window) =================================
local guiTextCache, guiTextAt = "", 0
local function guiText(force)
    local now = os.clock()
    if not force and now - guiTextAt < 0.7 then return guiTextCache end
    local out = {}
    local pg = getGui()
    if not pg then return "" end
    local n = 0
    for _, obj in ipairs(pg:GetDescendants()) do
        n = n + 1
        if n > 7000 then break end
        if UI.screenGui and obj:IsDescendantOf(UI.screenGui) then
            -- skip our own labels
        else
            local cls = obj.ClassName
            if cls == "TextLabel" or cls == "TextButton" or cls == "TextBox" then
                if obj.Visible then
                    local t = obj.Text
                    if t and #t > 1 then table.insert(out, t) end
                end
            end
        end
    end
    guiTextCache = string.lower(table.concat(out, "\n"))
    -- normalise curly apostrophes so "Santa's Wishkeeper" matches "santa's wishkeeper"
    guiTextCache = string.gsub(guiTextCache, "\226\128\153", "'")
    guiTextCache = string.gsub(guiTextCache, "\226\128\152", "'")
    guiTextAt = now
    return guiTextCache
end

--== chat hook =================================================================
pcall(function()
    local TCS = game:GetService("TextChatService")
    if TCS and TCS.MessageReceived then
        TCS.MessageReceived:Connect(function(msg)
            local ok, txt = pcall(function() return msg.Text end)
            if ok and type(txt) == "string" then
                State.LastChat = string.lower(txt)
                State.ChatLog = State.ChatLog or {}
                table.insert(State.ChatLog, State.LastChat)
                if #State.ChatLog > 60 then table.remove(State.ChatLog, 1) end
            end
        end)
    end
end)

local function chatHas(keywords)
    local log = State.ChatLog or {}
    local last = State.LastChat or ""
    for _, kw in ipairs(parseKw(keywords)) do
        local lk = string.lower(kw)
        if string.find(last, lk, 1, true) then return true end
        for i = #log, math.max(1, #log - 12), -1 do
            if string.find(log[i], lk, 1, true) then return true end
        end
    end
    return false
end

--== generic action executor ===================================================
local function questSanta()
    -- NPC called Santa (exact-ish), not "Santa's Factory"
    local npc, pos = findNPC({ "santa" })
    if npc then return npc, pos end
    return findNamed({ "santa claus", "santa npc", "secret santa" })
end

local function beginQuestFishing(q)
    if q.fishStart ~= nil then return end
    -- optional quest-rod swap (same behaviour the legacy step had)
    if Config.AutoQuestRods and Config.QuestRod ~= "" then
        local cur = getRod()
        local matches = false
        if cur then matches = string.find(string.lower(cur.Name), string.lower(Config.QuestRod), 1, true) ~= nil end
        if not matches then
            for _, r in ipairs(listRods()) do
                if string.find(string.lower(r.Name), string.lower(Config.QuestRod), 1, true) then
                    equipTool(r)
                    break
                end
            end
        end
    end
    q.fishStart = State.Catches
    q.fishStartAt = os.clock()
    State.QuestFishing = true
    if Config.QuestAutoFish and not Config.AutoFish then
        Config.AutoFish = true
        pcall(UI.refreshAll)
    end
end

local function doAction(def, act, q)
    local now = os.clock()
    local kind = act.kind

    -- optional travel area before looking for targets
    if act.area then
        local all = findAll(act.area)
        local npcFound = (kind == "talk") and findNPC(act.kw)
        local targetFound = findAll(act.kw)[1]
        if not npcFound and not targetFound and all[1] then
            if now - (q.lastAreaGo or 0) > 4 then
                q.lastAreaGo = now
                gotoPos(all[1].pos, 10)
            end
            return "working"
        end
    end

    if kind == "go" then
        local obj, pos = findNamed(act.kw)
        if not obj then return act.optional and "skip" or "working" end
        gotoPos(pos, 6)
        return "done"
    elseif kind == "talk" then
        -- dialogue pacing: never re-fire a prompt / advance dialogue faster than ~1s (human reading/clicking pace)
        if now - (q.lastTalkFire or 0) < 1.0 then return "throttle" end
        local npc, pos = findNPC(act.kw)
        if not npc then npc, pos = findNamed(act.kw) end
        local did = false
        if npc then
            gotoPos(pos, 5)
            -- fire each prompt at most once per talk tick (no duplicate prompt spam)
            local fired = nil
            local p = findPrompt(act.kw, 70)
            if p then firePrompt(p); fired = p; did = true end
            local np = nil
            if npc:IsA("Model") then np = npc:FindFirstChildWhichIsA("ProximityPrompt", true) end
            if np and np.Enabled and np ~= fired then
                firePrompt(np); fired = np; did = true
            end
            if not fired and interactObj(npc) then did = true end
            local pk = findPrompt({ "talk", "interact", "speak", "converse" }, 22)
            if pk and pk ~= fired then firePrompt(pk); did = true end
        end
        -- advance dialogue / pick option
        local guiKw = act.gui or { "continue", "next", "yes", "ok", "talk", "turn in", "complete", "finish", "accept", "claim", "give", "deliver" }
        if Game.clickGuiByKeywords(guiKw, 1) then did = true end
        if not did then return "working" end
        q.lastTalkFire = now
        return "done"
    elseif kind == "prompt" then
        local p, pos = findPrompt(act.kw, act.maxDist or 90)
        local did = false
        if p then
            gotoPos(pos, 3)
            task.wait(0.12)
            firePrompt(p); did = true
        end
        if not did and Game.clickGuiByKeywords(act.kw, 1) then did = true end
        if not did then return "working" end
        return "done"
    elseif kind == "interact" then
        local list = findAll(act.kw)
        local chosen
        q.used = q.used or {}
        for _, it in ipairs(list) do
            if not q.used[it.obj] and it.dist < (act.maxDist or 900) then chosen = it; break end
        end
        if not chosen then
            -- also try prompts whose parent isn't in named list
            local plist = findAllPrompts(act.kw, act.maxDist or 900)
            for _, it in ipairs(plist) do
                if not q.used[it.prompt] then
                    chosen = { obj = it.prompt, pos = it.pos, dist = it.dist }
                    break
                end
            end
        end
        if not chosen then
            q.misses = q.misses or 0
            if q.misses > 12 and next(q.used) then
                q.used = {} -- objects likely respawned; retry
            end
            return "working"
        end
        gotoPos(chosen.pos, 3)
        local did = interactObj(chosen.obj)
        if did then
            q.used[chosen.obj] = true
            return "done"
        end
        return "working"
    elseif kind == "gui" then
        if Game.clickGuiByKeywords(act.kw, 1) then return "done" end
        return "working"
    elseif kind == "fish" then
        beginQuestFishing(q)
        State.QuestFishing = true
        if (State.Catches - (q.fishStart or State.Catches)) >= (act.n or 1) then
            State.QuestFishing = nil
            return "done"
        end
        return "working"
    elseif kind == "fishitem" then
        beginQuestFishing(q)
        State.QuestFishing = true
        local item = string.lower(parseKw(act.item)[1] or "")
        -- only catches made after this action started count
        local fresh = (State.LastCatchAt or 0) >= (q.fishStartAt or 0)
        local caught = item ~= "" and fresh and string.find(string.lower(State.LastCatchName or ""), item, 1, true) ~= nil
        if not caught and item ~= "" and fresh and now - (State.LastCatchAt or 0) < 4 then
            local t = guiText()
            caught = string.find(t, item, 1, true) ~= nil and string.find(t, "caught", 1, true) ~= nil
        end
        if caught then
            State.QuestFishing = nil
            return "done"
        end
        if (State.Catches - (q.fishStart or State.Catches)) >= (act.n or 30) then
            State.QuestFishing = nil
            return act.optional and "skip" or "done"
        end
        return "working"
    elseif kind == "equiprod" then
        local kw = parseKw(act.kw)
        local cur = getRod()
        if cur then
            for _, k in ipairs(kw) do
                if string.find(string.lower(cur.Name), string.lower(k), 1, true) then return "done" end
            end
        end
        for _, r in ipairs(listRods()) do
            for _, k in ipairs(kw) do
                if string.find(string.lower(r.Name), string.lower(k), 1, true) then
                    equipTool(r)
                    return "done"
                end
            end
        end
        return "working"
    elseif kind == "buy" then
        -- open shop by NPC / prompt, then click the item and confirm
        local itemKw = parseKw(act.item)
        if Game.clickGuiByKeywords(itemKw, 1) then
            task.wait(0.2)
            Game.clickGuiByKeywords({ "buy", "purchase", "confirm", "yes", "exchange" }, 1)
            return "done"
        end
        local npc, pos = findNPC(act.npc or { "merchant", "trader", "shopkeeper", "shop", "vendor", "seller", "baker", "gingerbread" })
        if npc then
            gotoPos(pos, 5)
            local p = findPrompt({ "shop", "merchant", "buy", "trade", "talk", "interact" }, 30)
            if p then firePrompt(p); return "working" end
            interactObj(npc)
            return "working"
        end
        local p, ppos = findPrompt(act.npc or { "shop", "merchant", "buy", "trade" }, 30)
        if p then gotoPos(ppos, 3); firePrompt(p) end
        return "working"
    elseif kind == "train" then
        local p, pos = findPrompt({ "northstar", "train", "board", "ride", "depart", "travel", "go to" }, 90)
        if p then gotoPos(pos, 3); task.wait(0.1); firePrompt(p); return "done" end
        local st = findNamed({ "northstar express", "train station", "northstar station", "train", "station" })
        if st then gotoPos(objPos(st), 6); return "working" end
        if Game.clickGuiByKeywords({ "board", "ride", "train", "depart", "travel", "go" }, 1) then return "done" end
        return "working"
    elseif kind == "ornament" then
        if State.Ornament.done or State.OrnamentEverDone then
            State.QuestWantsOrnament = false
            return "done"
        end
        if not Config.AutoOrnamentRush then
            Config.AutoOrnamentRush = true
            pcall(UI.refreshAll)
        end
        State.QuestWantsOrnament = true
        return "working"
    elseif kind == "wait" then
        if not q.waitUntil then q.waitUntil = now + (act.t or 1) end
        if now >= q.waitUntil then q.waitUntil = nil; return "done" end
        return "working"
    end
    return "done"
end

local function describeAction(act)
    if act.label then return act.label end
    local kw = act.kw or act.item or act.kind
    if type(kw) == "table" then kw = table.concat(kw, "/") end
    return tostring(act.kind) .. " [" .. tostring(kw) .. "]"
end

--== quest definitions (data-driven) ===========================================
local SANTA_GUI = { "continue", "next", "yes", "ok", "turn in", "complete", "finish", "accept", "claim", "give", "deliver", "here", "show" }
local SANTA = { "santa" }

local IntroDef = {
    name = "Intro: Northstar Express -> Factory -> Santa",
    actions = {
        { kind = "go", kw = { "sprocket", "northstar express", "northstar station", "train station", "station" }, optional = true, tries = 25, label = "go to Moosewood train station" },
        { kind = "talk", kw = { "sprocket" }, gui = { "continue", "next", "yes", "ok", "northstar", "train", "board", "travel" }, optional = true, tries = 30, n = 2, label = "talk to Sprocket" },
        { kind = "prompt", kw = { "northstar", "express", "train", "board", "ride", "depart" }, optional = true, tries = 30, maxDist = 120, label = "board Northstar Express" },
        { kind = "wait", t = 5, label = "train ride" },
        { kind = "go", kw = { "santa's factory", "santas factory", "factory", "north pole" }, optional = true, tries = 20, label = "go to Santa's Factory" },
        { kind = "talk", kw = { "carbonmeister", "carbon" }, gui = { "continue", "next", "yes", "ok", "enter", "factory", "north" }, optional = true, tries = 30, label = "talk to CarbonMeister" },
        { kind = "prompt", kw = { "enter factory", "factory door", "enter", "door" }, optional = true, tries = 20, maxDist = 80, label = "enter the factory" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, optional = true, tries = 40, n = 2, label = "talk to Santa" },
        { kind = "wait", t = 1 },
    },
}

local StepDefs = {
    { id = 1, keys = { "minor issues", "minor issue", "неполад" }, name = "Minor Issues",
      actions = {
        { kind = "interact", kw = { "stuck present", "present pile", "gift pile", "present", "gift", "conveyor" }, n = 3, label = "fix 3 stuck presents on conveyor" },
        { kind = "interact", kw = { "broken vent", "vent", "valve", "pipe" }, n = 3, label = "fix 3 broken vents" },
        { kind = "interact", kw = { "snow pile", "snowpile", "snow", "snowdrift", "drift" }, n = 3, label = "clear 3 snow piles" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 2, label = "return to Santa" },
      } },
    { id = 2, keys = { "large living", "foreign object" }, name = "Large Living Foreign Object",
      actions = {
        { kind = "interact", kw = { "camera" }, n = 1, label = "pick up CarbonMeister's camera" },
        { kind = "gui", kw = { "go live", "start stream", "stream", "live", "broadcast" }, label = "start the stream" },
        { kind = "gui", kw = { "continue", "next", "reply", "respond", "message", "chat", "send", "click" }, n = 10, label = "click through stream chat" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, label = "talk to Santa" },
      } },
    { id = 3, keys = { "fischmas spirit i" }, name = "Fischmas Spirit I",
      actions = {
        { kind = "gui", kw = { "cosmetic", "cosmetics", "wardrobe", "outfit", "accessor", "hat" }, optional = true, tries = 4, label = "open cosmetics" },
        { kind = "gui", kw = { "fischmas", "festive", "holiday", "jingle", "santa hat", "reindeer", "snow" }, optional = true, tries = 6, label = "wear a festive cosmetic" },
        { kind = "fish", n = 6, label = "catch a Fischmas fish" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 2, label = "talk to Santa in festive cosmetic" },
      } },
    { id = 4, keys = { "fischmas spirit ii" }, name = "Fischmas Spirit II",
      actions = {
        { kind = "go", kw = { "snowfall village", "snowfall" }, optional = true, label = "go to Snowfall Village" },
        { kind = "interact", kw = { "sugar cookie", "molasses", "cookie", "bakery", "mocha", "cafe", "present shop", "present" }, n = 8, area = { "snowfall village", "snowfall" }, label = "gather cookies / mocha / presents" },
        { kind = "fish", n = 8, label = "fish for Fischmas fish" },
        { kind = "talk", kw = SANTA, gui = { "cookie", "mocha", "present", "gift", "give", "deliver", "turn in", "complete", "continue", "next", "yes" }, n = 6, label = "hand items to Santa" },
      } },
    { id = 5, keys = { "fischmas spirit iii" }, name = "Fischmas Spirit III",
      actions = {
        { kind = "go", kw = { "snowfall village", "snowfall" }, optional = true, label = "go to Snowfall Village" },
        { kind = "interact", kw = { "big tree", "ornament", "oarfishnament", "tree", "hang" }, n = 10, area = { "snowfall village", "snowfall", "tree" }, label = "hang 10 Oarfishnaments" },
        { kind = "buy", item = { "holiday relic", "relic" }, npc = { "merchant", "trader", "shop", "vendor", "seller" }, n = 1, label = "buy Holiday Relic" },
        { kind = "equiprod", kw = { "fischmas", "holiday", "festive", "christmas", "northstar", "ribbon", "wish", "santa" }, n = 1, label = "equip a Fischmas rod" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 3, label = "show rod & relic to Santa" },
      } },
    { id = 6, keys = { "fischmas spirit iv" }, name = "Fischmas Spirit IV",
      actions = {
        { kind = "train", label = "take the train to Tinsel Timberlands" },
        { kind = "go", kw = { "tinsel timberlands", "tinsel" }, optional = true, label = "go to Tinsel Timberlands" },
        { kind = "fish", n = 50, label = "catch 50 fish in Tinsel Timberlands" },
        { kind = "talk", kw = { "librarian" }, gui = { "gift", "present", "give", "deliver", "continue", "next" }, n = 2, label = "give gift to Librarian" },
        { kind = "talk", kw = { "toymaker", "toy maker" }, gui = { "gift", "present", "give", "deliver", "continue", "next" }, n = 2, label = "give gift to Toymaker" },
        { kind = "talk", kw = { "baker" }, gui = { "gift", "present", "give", "deliver", "continue", "next" }, n = 2, label = "give gift to Baker" },
        { kind = "buy", item = { "ribboned relic", "ribboned" }, npc = { "merchant", "trader", "shop", "vendor", "seller" }, n = 1, label = "buy Ribboned Relic" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 3, label = "show Ribboned Relic to Santa" },
      } },
    { id = 7, keys = { "fischmas spirit v" }, name = "Fischmas Spirit V",
      actions = {
        { kind = "fishitem", item = { "northstar shark" }, n = 40, optional = true, label = "catch Northstar Shark" },
        { kind = "fish", n = 30, label = "catch more Fischmas fish (10 Shiny)" },
        { kind = "buy", item = { "northstar relic", "relic" }, npc = { "merchant", "trader", "shop", "vendor", "seller" }, n = 1, label = "buy Northstar Relic" },
        { kind = "ornament", label = "catch Santa's Ornament in Ornament Rush" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 3, label = "show everything to Santa" },
      } },
    { id = 8, keys = { "gift chute", "down the gift" }, name = "Down the Gift Chute",
      actions = {
        { kind = "interact", kw = { "gift chute", "chute", "conveyor end", "slide", "jump" }, n = 1, area = { "santa's factory", "factory" }, label = "jump into the gift chute" },
        { kind = "wait", t = 3 },
        { kind = "fishitem", item = { "krampus", "kraken" }, n = 20, optional = true, label = "catch Krampus Kraken" },
        { kind = "interact", kw = { "box", "conveyor", "cardboard", "climb", "exit" }, n = 3, label = "climb out via boxes" },
      } },
    { id = 9, keys = { "special delivery" }, name = "Special Delivery",
      actions = {
        { kind = "talk", kw = { "cargo elf", "cargo" }, gui = { "continue", "next", "yes", "ok", "delivery", "cargo" }, n = 3, label = "question Cargo Elf" },
        { kind = "talk", kw = SANTA, gui = { "sleigh", "magic", "continue", "next", "yes", "ok", "deliver", "gingerbread" }, n = 3, label = "talk to Santa about his sleigh" },
        { kind = "prompt", kw = { "sleigh", "gingerbread", "ride", "travel", "go" }, optional = true, label = "ride sleigh to Gingerbread Town" },
        { kind = "wait", t = 2 },
      } },
    { id = 10, keys = { "small problem" }, name = "A Small Problem",
      actions = {
        { kind = "talk", kw = { "gingerbread man", "gingerbread", "resident", "villager", "candy" }, gui = { "continue", "next", "yes", "ok", "talk", "hello" }, n = 5, area = { "gingerbread town", "gingerbread" }, label = "question Gingerbread Town residents" },
        { kind = "fish", n = 12, label = "catch Ginger Snappers / Cinnamon Cod" },
        { kind = "talk", kw = { "gingerbread man", "gingerbread" }, gui = { "peppermint", "ginger snapper", "cinnamon cod", "give", "deliver", "turn in", "complete", "show", "continue", "next", "yes" }, n = 6, label = "trade with Gingerbread Man" },
      } },
    { id = 11, keys = { "some assembly" }, name = "Some Assembly Required",
      actions = {
        { kind = "interact", kw = { "red present", "big present", "big red present", "present", "porch" }, n = 1, area = { "gingerbread", "gingerbread town" }, label = "open the big red present" },
        { kind = "talk", kw = { "station elf", "elf" }, gui = { "magical elf hat", "hat", "continue", "next", "yes", "ok", "take" }, n = 2, label = "get Magical Elf Hat from Station Elf" },
        { kind = "train", label = "return by train to the North Pole" },
        { kind = "wait", t = 2 },
      } },
    { id = 12, keys = { "saving fischmas", "tradition" }, name = "Saving Fischmas & Tradition",
      actions = {
        { kind = "interact", kw = { "material", "wood", "plank", "old workshop", "workshop", "santa's workshop" }, n = 6, area = { "old workshop", "workshop", "factory" }, label = "collect workshop materials" },
        { kind = "go", kw = { "snowfall village", "snowfall" }, optional = true, label = "go to Snowfall Village" },
        { kind = "interact", kw = { "chimney" }, n = 3, area = { "snowfall village", "snowfall", "house" }, label = "drop presents in chimneys" },
        { kind = "interact", kw = { "milk", "cookie", "fireplace", "fire place" }, n = 6, area = { "snowfall village", "snowfall", "house" }, label = "eat milk & cookies at fireplaces" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 2, label = "talk to Santa" },
      } },
    { id = 13, keys = { "hollyfrost", "chasing the" }, name = "Chasing the Hollyfrost Serpent",
      actions = {
        { kind = "prompt", kw = { "northstar castle", "castle", "ticket", "board", "depart" }, optional = true, label = "travel to Northstar Castle" },
        { kind = "go", kw = { "northstar castle", "northstar", "winter village" }, optional = true, label = "go to Northstar Castle / Winter Village" },
        { kind = "equiprod", kw = { "fischmas", "holiday", "festive", "christmas", "northstar", "ribbon", "wish", "santa" }, n = 1, label = "equip a long Fischmas rod" },
        { kind = "fishitem", item = { "hollyfrost" }, n = 40, optional = true, label = "hook & catch Hollyfrost Serpent" },
        { kind = "fish", n = 15, label = "fish along the present trail" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 3, label = "show Hollyfrost Serpent to Santa" },
      } },
    { id = 14, keys = { "santa's wishkeeper", "wishkeeper", "wish ticket", "a fischmas wish", "final wish" }, name = "Final rewards & old workshops",
      actions = {
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 4, label = "claim final rewards from Santa" },
        { kind = "interact", kw = { "old workshop", "workshop", "visit", "door" }, n = 2, area = { "northstar castle", "winter village", "castle", "village" }, label = "visit old workshops" },
        { kind = "talk", kw = SANTA, gui = SANTA_GUI, n = 2, label = "claim Wish Ticket" },
      } },
}

local StepById = {}
for _, d in ipairs(StepDefs) do StepById[d.id] = d end
Santa.StepById = StepById
Santa.StepDefs = StepDefs

local function detectStep(text)
    for i = #StepDefs, 1, -1 do
        local d = StepDefs[i]
        for _, k in ipairs(d.keys) do
            if string.find(text, k, 1, true) then return d.id end
        end
    end
    return nil
end

local function clearActionState(q)
    q.count = 0; q.used = {}; q.fishStart = nil; q.fishStartAt = nil; q.misses = 0
    q.waitUntil = nil; q.lastAreaGo = nil; q.actionKey = nil; q.actionAt = nil
end

local function isLongAction(kind)
    return kind == "fish" or kind == "fishitem" or kind == "ornament" or kind == "wait"
end

local function runDef(def, q, now)
    if q.action > #def.actions then return "finished" end
    if now - (q.lastRun or 0) < 0.22 then return "working" end
    q.lastRun = now
    local act = def.actions[q.action]
    local short = isLongAction(act.kind)
    -- stuck-action guard: a missing NPC / prompt / button must never freeze the whole quest
    local actionKey = (def.name or "") .. "#" .. tostring(q.action)
    if q.actionKey ~= actionKey then
        q.actionKey = actionKey
        q.actionAt = now
    elseif not short and now - (q.actionAt or now) > 180 then
        log("Santa Quest [" .. def.name .. "]: action stuck 3 min, skipped - " .. describeAction(act), Theme.warn)
        q.action = q.action + 1
        clearActionState(q)
        return "skip"
    end
    local ok, status = pcall(doAction, def, act, q)
    if not ok then
        log("quest action error: " .. tostring(status), Theme.warn)
        return "working"
    end
    if not short then task.wait(0.06 + math.random() * 0.1) end
    if status == "done" then
        q.count = q.count + 1
        -- for fish/fishitem/ornament/wait, act.n is the in-action target (catches etc.), not a repeat count
        local req = short and 1 or (act.n or 1)
        if q.count >= req then
            q.action = q.action + 1
            clearActionState(q)
        end
        return "done"
    elseif status == "skip" then
        q.action = q.action + 1
        clearActionState(q)
        return "skip"
    elseif status == "throttle" then
        return "working" -- deliberate human pacing wait, not a failed attempt
    end
    if act.kind ~= "wait" then q.misses = (q.misses or 0) + 1 end
    if act.optional and q.misses > (act.tries or 10) then
        log("Santa Quest [" .. def.name .. "]: optional action skipped - " .. describeAction(act), Theme.warn)
        q.action = q.action + 1
        clearActionState(q)
        return "skip"
    end
    if q.misses == 1 or q.misses % 12 == 0 then
        log("Santa Quest [" .. def.name .. "] action " .. q.action .. ": " .. describeAction(act), Theme.warn)
    end
    return "working"
end

function Santa.step()
    if not Config.AutoSantaQuest then return 0.5 end
    local q = State.Quest
    local now = os.clock()
    if now - (q.lastTick or 0) < 0.18 then return 0.2 end
    q.lastTick = now
    refreshScan()
    if not q.started then
        q.started = true
        q.startedAt = now
        log("Santa Quest engine started (auto)", Theme.accent)
    end

    -- quest tracker detection (authoritative, only moves forward)
    local text = guiText()
    local detected = detectStep(text)
    if detected and detected > (q.step or 0) then
        q.step = detected
        q.action = 1
        clearActionState(q)
        q.finishedAt = nil
        State.QuestFishing = nil
        log("Santa Quest: step " .. detected .. "/14 - " .. StepById[detected].name, Theme.accent)
        if Config.SendEvents or Config.SendCatches then
            sendEmbed("Santa Quest", "Step " .. detected .. ": **" .. StepById[detected].name .. "**", 0xE74C3C)
        end
    end

    if q.step == 0 then
        if Config.SantaIntroAuto then
            local r = runDef(IntroDef, q, now)
            if r == "finished" then
                log("Santa Quest: intro done -> Minor Issues", Theme.accent)
                q.step = 1
                q.action = 1
                clearActionState(q)
                q.finishedAt = nil
            end
        end
        return 0.3
    end

    local def = StepById[q.step]
    if not def then return 0.5 end
    local r = runDef(def, q, now)
    if r == "finished" then
        State.QuestFishing = nil
        q.finishedAt = q.finishedAt or now
        -- actions exhausted: wait for the tracker to advance; keep nudging Santa / quest UI
        if now - (q.lastDone or 0) > 2.5 then
            q.lastDone = now
            local npc, pos = questSanta()
            if npc then gotoPos(pos, 5) end
            local p = findPrompt({ "talk", "santa", "complete", "turn in" }, 40)
            if p then firePrompt(p) end
            Game.clickGuiByKeywords(SANTA_GUI, 1)
            log("Santa Quest [" .. def.name .. "]: actions done, waiting for quest update (talking to Santa)", Theme.warn)
        end
        -- tracker title not recognised / step stuck: advance after 35s so the run can never deadlock
        if now - q.finishedAt > 35 then
            q.finishedAt = nil
            q.action = 1
            clearActionState(q)
            if q.step < 14 then
                q.step = q.step + 1
                log("Santa Quest: advancing to step " .. q.step .. "/14 - " .. StepById[q.step].name, Theme.accent)
            end
        end
    else
        q.finishedAt = nil
    end
    return 0.3
end

--== ORNAMENT RUSH =============================================================
local function islandPosByName(name)
    local lname = string.lower(name)
    for _, loc in ipairs(Travel.Locations) do
        local ln = string.lower(loc.Name)
        -- "Sunstone Island" must match location "Sunstone", "Mushgrove Swamp" -> "Mushgrove"
        if ln == lname or string.find(ln, lname, 1, true) or string.find(lname, ln, 1, true) then return loc.Position end
    end
    return nil
end

local function findSantaSleigh()
    local npc, pos = findNPC({ "santa" })
    if npc then return npc, pos end
    return findNamed({ "santa's sleigh", "santa sleigh", "northstar sleigh", "sleigh" })
end

-- includeColor=false: only clearly named ornament/rush glow markers (safe trigger check)
-- includeColor=true: also collect warm orange/red particle glows (used once the rush is confirmed)
local function findGlowSpots(includeColor)
    local namedSpots, colorSpots = {}, {}
    local char = LocalPlayer.Character
    local n = 0
    pcall(function()
        for _, obj in ipairs(workspace:GetDescendants()) do
            n = n + 1
            if n > 35000 then break end
            local cls = obj.ClassName
            if cls == "ParticleEmitter" or cls == "Sparkles" or cls == "Beam" or cls == "PointLight" or cls == "Trail" or cls == "Attachment" then
                local parent = obj.Parent
                if parent and parent:IsA("BasePart") and not (char and parent:IsDescendantOf(char)) then
                    local nm = string.lower((obj.Name or "") .. " " .. (parent.Name or ""))
                    local pos = parent.Position
                    if pos and pos.Y > -600 then
                        -- strict match: generic "santa"/"fischmas" decorations exist all year at the North Pole and
                        -- must NOT trigger a hunt on their own
                        if string.find(nm, "ornament") or string.find(nm, "rush spot") or string.find(nm, "rush_spot") or string.find(nm, "ornament rush") then
                            table.insert(namedSpots, pos)
                        elseif includeColor then
                            local c
                            pcall(function()
                                if cls == "Sparkles" then c = obj.SparkleColor
                                elseif cls == "PointLight" or cls == "Beam" or cls == "Trail" then c = obj.Color
                                elseif cls == "ParticleEmitter" then c = obj.Color end
                            end)
                            local match = false
                            if typeof(c) == "ColorSequence" then
                                local k = c.Keypoints[1].Value
                                match = (k.R > 0.85 and k.G > 0.35 and k.G < 0.85 and k.B < 0.75)
                            elseif typeof(c) == "Color3" then
                                match = (c.R > 0.85 and c.G > 0.35 and c.G < 0.85 and c.B < 0.75)
                            end
                            if match then table.insert(colorSpots, pos) end
                        end
                    end
                end
            elseif cls == "Model" or cls == "BasePart" or cls == "MeshPart" then
                local nm = string.lower(obj.Name)
                if string.find(nm, "ornament") or string.find(nm, "rush spot") or string.find(nm, "santa's ornament") then
                    local pos = objPos(obj)
                    if pos then table.insert(namedSpots, pos) end
                end
            end
        end
    end)
    local out = {}
    local function add(pos)
        for _, p in ipairs(out) do
            if (p - pos).Magnitude < 55 then return end
        end
        if #out < 24 then table.insert(out, pos) end
    end
    for _, p in ipairs(namedSpots) do add(p) end
    for _, p in ipairs(colorSpots) do add(p) end
    return out
end

local function ornamentCaught()
    local name = string.lower(State.LastCatchName or "")
    if string.find(name, "ornament", 1, true) then return true end
    if State.LastCatchAt and os.clock() - State.LastCatchAt < 8 then
        local t = guiText()
        if string.find(t, "ornament", 1, true) or string.find(t, "украшен", 1, true) then return true end
    end
    return false
end

local function ornamentSpotList(glow)
    local list = {}
    glow = glow or findGlowSpots()
    for _, p in ipairs(glow) do table.insert(list, { pos = p, name = "glow", kind = "glow" }) end
    -- only fall back to island water guesses when no glow markers are visible
    if #list == 0 then
        for _, name in ipairs(parseKw(Config.OrnamentSpots)) do
            local pos = islandPosByName(name)
            if pos then
                local ang = math.random() * math.pi * 2
                local r = 60 + math.random() * 50
                table.insert(list, {
                    pos = pos + Vector3.new(math.cos(ang) * r, -4, math.sin(ang) * r),
                    name = name, kind = "island",
                })
            end
        end
    end
    return list
end

local function rushAnnounced()
    if chatHas({ "ornament rush", "rush has started", "santa swerved", "santa has arrived" }) then return true end
    local t = guiText()
    if string.find(t, "ornament rush", 1, true) then return true end
    if string.find(t, "ornaments found", 1, true) or string.find(t, "ornaments recovered", 1, true) then return true end
    return false
end

function Ornament.step()
    if not Config.AutoOrnamentRush then return 0.5 end
    local st = State.Ornament
    local now = os.clock()
    if now - (st.lastStep or 0) < 0.28 then return 0.2 end
    st.lastStep = now
    refreshScan()
    if not st.started or st.started == 0 then
        st.started = now
        log("Ornament Rush engine armed - waiting for the event to start", Theme.accent)
    end

    --== idle: wait for rush evidence, then talk to Santa ==
    if st.phase == "idle" or st.phase == "done" then
        State.OrnamentFishing = nil
        if st.done then
            if now - (st.doneAt or 0) < 45 then return 1 end
            st.done = false
        end
        local glow = findGlowSpots(false)
        local announced = rushAnnounced()
        if #glow == 0 and not announced then return 1.5 end -- no rush active on this server
        if #glow == 0 then glow = findGlowSpots(true) end -- rush confirmed: allow color-based glow markers
        local spots = ornamentSpotList(glow)
        local npc, pos = findSantaSleigh()
        st.spots = spots
        st.spotIndex = 1
        st.atSpot = false
        st.caught = false
        st.huntStart = now
        st.turninAt = nil
        st.giftAt = nil
        st.lastFire = nil
        if npc then
            log("Ornament Rush started - talking to Santa at his sleigh", Theme.accent)
            gotoPos(pos, 5)
            local p = findPrompt({ "santa", "talk", "start", "ornament", "rush", "interact" }, 60)
            if p then firePrompt(p) end
            interactObj(npc)
            Game.clickGuiByKeywords({ "ornament", "rush", "start", "yes", "continue", "ok" }, 1)
        elseif #spots > 0 then
            log("Ornament Rush started - fishing glowing spots", Theme.accent)
        else
            return 1.5
        end
        if Config.SendEvents then
            sendEmbed("Ornament Rush", "Event detected - hunting Santa's Ornament.", 0xF39C12)
        end
        st.phase = "hunting"
        st.spotSince = now
        return 1.2
    end

    --== hunting: fish at glowing spots until Santa's Ornament is caught ==
    if st.phase == "hunting" then
        State.OrnamentFishing = true
        if not Config.AutoFish then
            Config.AutoFish = true
            pcall(UI.refreshAll)
        end
        if not st.caught and State.LastCatchAt and State.LastCatchAt >= (st.huntStart or 0) and ornamentCaught() then
            st.caught = true
            State.OrnamentEverDone = true -- satisfies the Santa Quest "ornament" action even if turn-in is interrupted
            st.phase = "turnin"
            st.turninAt = now
            st.atSanta = false
            st.giftAt = nil
            st.lastFire = nil
            State.OrnamentFishing = nil
            log("Ornament Rush: Santa's Ornament caught! Returning to Santa", Theme.good)
            if Config.SendEvents or Config.SendCatches then
                sendEmbed("Ornament Rush", "Caught **Santa's Ornament** - returning to Santa for the personal gift.", 0xF39C12)
            end
            return 0.2
        end
        -- ~10 minute event timer
        if now - (st.huntStart or now) > 570 then
            st.phase = "idle"
            st.atSpot = false
            State.OrnamentFishing = nil
            log("Ornament Rush: event window elapsed, back to waiting", Theme.warn)
            return 1
        end
        local spots = st.spots or {}
        if #spots == 0 then
            spots = ornamentSpotList(findGlowSpots(true))
            st.spots = spots
            if #spots == 0 then
                -- no glow markers and no rush evidence for 20s: the event is not active, stop holding QuestFishing
                if now - (st.huntStart or now) > 20 and not rushAnnounced() then
                    st.phase = "idle"
                    st.atSpot = false
                    State.OrnamentFishing = nil
                    return 0.8
                end
                return 1.5
            end
        end
        st.spotIndex = st.spotIndex or 1
        if st.spotIndex < 1 or st.spotIndex > #spots then st.spotIndex = 1 end
        local spot = spots[st.spotIndex]
        if st.atSpot ~= st.spotIndex then
            st.atSpot = st.spotIndex
            st.spotSince = now
            st.catchesAtSpot = State.Catches
            gotoPos(spot.pos, 8)
            log("Ornament Rush: fishing at " .. spot.name .. " (" .. st.spotIndex .. "/" .. #spots .. ")", Theme.accent)
            return 0.6
        end
        local caughtN = State.Catches - (st.catchesAtSpot or State.Catches)
        local elapsed = now - (st.spotSince or now)
        local needCatch = spot.kind == "glow" and 22 or 16
        local timeout = spot.kind == "glow" and Config.OrnamentCatchTimeout or 55
        if caughtN >= needCatch or elapsed > timeout then
            st.spotIndex = st.spotIndex + 1
            st.atSpot = false
            if st.spotIndex > #spots then
                st.spotIndex = 1
                local glow2 = findGlowSpots(true)
                if #glow2 > 0 then
                    st.spots = ornamentSpotList(glow2)
                elseif not rushAnnounced() then
                    st.phase = "idle" -- event is over
                    State.OrnamentFishing = nil
                    return 0.5
                end
            end
            log("Ornament Rush: moving to next spot", Theme.accent)
            return 0.3
        end
        return 0.8
    end

    --== turnin: talk to Santa to hand in the ornament ==
    if st.phase == "turnin" then
        local npc, pos = findSantaSleigh()
        if not npc then
            if now - (st.turninAt or now) > 20 then
                st.phase = "hunting"
                st.caught = false
                st.huntStart = now - 1
                st.turninAt = nil
                st.atSpot = false
                log("Ornament Rush: Santa not found for turn-in, resuming hunt", Theme.warn)
                return 0.8
            end
            return 0.8
        end
        local hrp = getHRP()
        -- pos can be nil while the sleigh model is still streaming in: never do vector math on nil
        if not hrp or not pos or (hrp.Position - pos).Magnitude > 20 then
            if hrp and pos then st.atSanta = true end
            if pos then gotoPos(pos, 6) end
            return 0.5
        end
        -- prompt fires are throttled (~1.2s) so Santa's prompt/interact is not spammed every tick; GUI clicks still run
        if now - (st.lastFire or 0) >= 1.2 then
            st.lastFire = now
            local p = findPrompt({ "santa", "talk", "ornament", "gift", "collect", "claim", "interact" }, 60)
            if p then firePrompt(p) end
            interactObj(npc)
        end
        if Game.clickGuiByKeywords({ "ornament", "collect", "claim", "gift", "continue", "next", "yes", "ok" }, 1) then
            st.giftAt = st.giftAt or now
        end
        if not st.giftAt then st.giftAt = now end
        if now - st.giftAt > 4 then
            st.phase = "gift"
            st.giftStart = now
            st.giftCatches = State.Catches
            st.giftAt = nil
            st.lastFire = nil
            log("Ornament Rush: fishing out the personal gift near Santa", Theme.good)
        end
        return 0.6
    end

    --== gift: fish out the personal reward from the water near Santa ==
    if st.phase == "gift" then
        State.OrnamentFishing = true
        local elapsed = now - (st.giftStart or now)
        local caughtN = State.Catches - (st.giftCatches or State.Catches)
        if elapsed > 40 or caughtN >= 3 then
            st.phase = "idle"
            st.done = true
            st.doneAt = now
            st.atSpot = false
            st.atSanta = false
            st.giftAt = nil
            st.caught = false
            State.OrnamentFishing = nil
            if State.QuestWantsOrnament then State.QuestWantsOrnament = false end
            log("Ornament Rush: personal gift phase finished", Theme.good)
            if Config.SendEvents or Config.SendCatches then
                sendEmbed("Ornament Rush", "Run complete - gift fished, rewards collected.", 0x2ECC71)
            end
        end
        return 0.8
    end

    return 0.8
end

Ornament.reset = function()
    State.Ornament = { phase = "idle", spotIndex = 0, spots = {}, spotSince = 0, catchesAtSpot = 0, started = 0, lastScan = 0, done = false }
    State.OrnamentFishing = nil
    State.OrnamentEverDone = false
    State.QuestWantsOrnament = false
end

function Santa.reset()
    State.Quest = { step = 0, action = 1, count = 0, enters = 0, lastRun = 0, lastCatch = 0, started = false, finished = false, talkCount = 0 }
    State.QuestFishing = nil
    State.QuestWantsOrnament = false
end

-- replace the legacy heuristic steps with the real engines
Events.santaQuestStep = function() return Santa.step() end
Events.ornamentRushStep = function() return Ornament.step() end

-- dedicated loops (fast pacing independent of the event scanner loop)
task.spawn(function()
    while true do
        local ok = safe(function()
            if Config.AutoSantaQuest then Santa.step()
            elseif State.QuestFishing then State.QuestFishing = nil end
        end)
        if not ok then task.wait(0.3) end
        task.wait(0.2)
    end
end)

task.spawn(function()
    while true do
        local ok = safe(function()
            if Config.AutoOrnamentRush then Ornament.step()
            elseif State.OrnamentFishing then State.OrnamentFishing = nil end
        end)
        if not ok then task.wait(0.3) end
        task.wait(0.35)
    end
end)

--==============================================================================
-- BUILD THE USER INTERFACE
--==============================================================================
Config.Island = Config.Island or "Moosewood"
Config.NPCName = Config.NPCName or ""
Config.BookmarkName = Config.BookmarkName or ""
Config.FishingZone = Config.FishingZone or ""

local statusLabels = {}

local function addStatus(tab, getter, height)
    local row = UI.new("Frame", {
        Size = UDim2.new(1, -14, 0, height or 22), BackgroundTransparency = 1, LayoutOrder = UI.nextOrder(tab), Parent = tab.frame,
    })
    local lbl = UI.label(row, "", 12, Theme.muted)
    lbl.TextWrapped = true
    table.insert(statusLabels, { label = lbl, getter = getter })
    return tab
end

local function toggle3D(v)
    Config.Disable3D = v
    Extras.setRendering(not v)
    if v then log("3D rendering disabled", Theme.warn) else log("3D rendering restored") end
end

local function panicStop()
    Config.AutoFish = false
    Config.AutoSell = false
    Config.AutoSantaQuest = false
    Config.AutoOrnamentRush = false
    Config.AutoEvent = false
    Config.IslandHop = false
    Config.AutoClaimCages = false
    Config.AutoBait = false
    Config.AutoUseTotem = false
    Config.AppraiseEnabled = false
    Config.Fly = false
    Config.Disable3D = false
    Config.FPSCapEnabled = false
    Config.WalkSpeedEnabled = false
    State.OnBreak = false
    State.BreakUntil = 0
    State.QuestFishing = nil
    State.OrnamentFishing = nil
    State.QuestWantsOrnament = false
    State.Ornament.phase = "idle"
    State.Ornament.done = false
    State.Ornament.atSpot = false
    State.Ornament.atSanta = false
    State.Ornament.caught = false
    pcall(Fishing.reset)
    pcall(function() mouseUp() end)
    pcall(function() Extras.setRendering(true) end)
    pcall(function() local h = getHum(); if h then h.WalkSpeed = 16; h.PlatformStand = false end end)
    pcall(UI.refreshAll)
    pcall(function() UI.setStatus("PANIC STOPPED", Theme.danger) end)
    log("PANIC: all automation stopped", Theme.danger)
    notify("Fisch Suite", "PANIC - everything stopped", 4)
end
UI.onPanic = panicStop

local function buildUI()
    UI.makeWindow()
    local names = { "Fishing", "Events", "Economy", "Items", "Travel", "Extras", "Console" }
    for _, n in ipairs(names) do UI.makeTab(n) end

    --== FISHING ===============================================================
    local t = UI.makeTab("Fishing")
    UI.paragraph(t, "Auto fishing core. 'legit' plays the minigame with the mouse (recommended), 'perfect' sends the reelfinished remote with a human-length delay, 'blatant' retries it faster. SafeMode always forces legit input.", Theme.muted)
    UI.toggle(t, "Auto Fish (master)", "AutoFish", function(v) if v then log("AutoFish ON", Theme.good) else log("AutoFish OFF", Theme.warn) end end)
    UI.toggle(t, "Auto Equip Rod", "AutoEquipRod")
    UI.input(t, "Rod name (empty = any)", "RodName", "e.g. Training Rod")
    UI.toggle(t, "Auto Cast", "AutoCast")
    UI.toggle(t, "Auto Shake", "AutoShake")
    UI.toggle(t, "Auto Reel", "AutoReel")
    UI.toggle(t, "Stall Recovery", "StallRecovery")
    UI.dropdown(t, "Reel Mode", "ReelMode", { "legit", "perfect", "blatant" }, function(v) log("reel mode: " .. v) end)
    UI.toggle(t, "Streak Breaker (random human cycle)", "StreakBreaker")
    UI.slider(t, "Cast Power", "CastPower", 10, 100, 5, nil, "%")
    UI.slider(t, "Cast Hold Time", "CastHoldTime", 0.2, 2.0, 0.05, nil, "s")
    UI.slider(t, "Reel Reaction", "ReelReaction", 0.001, 0.05, 0.001, nil, "s")
    UI.slider(t, "Shake Interval", "ShakeInterval", 0.005, 0.3, 0.005, nil, "s")
    UI.slider(t, "Recast Delay", "RecastDelay", 0.2, 5, 0.1, nil, "s")
    UI.slider(t, "Stall Timeout", "StallTimeout", 5, 120, 1, nil, "s")
    UI.toggle(t, "Auto Quest Rods", "AutoQuestRods")
    UI.input(t, "Quest rod keyword", "QuestRod", "Quest")
    UI.toggle(t, "Lullaby Metronome ability", "LullabyMetronome")
    UI.section(t, "Anti-Ban / Humanisation")
    UI.paragraph(t, "SafeMode makes inputs human-like: mouse-hold casts, legit reel, click-based shake, lognormal timing (reaction/cast/recast) and AFK breaks. Best-effort only - no script can guarantee zero bans.", Theme.muted)
    UI.toggle(t, "Safe Mode (humanised inputs + timings)", "SafeMode")
    UI.toggle(t, "Human Breaks (micro + session AFK)", "HumanBreaks")
    UI.slider(t, "Micro Break Min", "BreakMinSec", 3, 60, 1, nil, "s")
    UI.slider(t, "Micro Break Max", "BreakMaxSec", 5, 120, 1, nil, "s")
    UI.slider(t, "Micro Break Every Min", "BreakEveryMin", 14, 120, 1, nil, "c")
    UI.slider(t, "Micro Break Every Max", "BreakEveryMax", 15, 150, 1, nil, "c")
    UI.slider(t, "Session Break Every Min", "SessionBreakEveryMin", 15, 180, 1, nil, " min")
    UI.slider(t, "Session Break Every Max", "SessionBreakEveryMax", 20, 240, 1, nil, " min")
    UI.slider(t, "Session Break Min", "SessionBreakMinSec", 30, 600, 10, nil, "s")
    UI.slider(t, "Session Break Max", "SessionBreakMaxSec", 40, 900, 10, nil, "s")
    UI.section(t, "Live status")
    addStatus(t, function()
        return string.format("Phase: %s   |   Rod: %s", string.upper(State.Phase), tostring(State.CurrentRod))
    end)
    addStatus(t, function()
        return string.format("Catches: %d   |   Shiny: %d   |   Mutated: %d", State.Catches, State.ShinyCount, State.MutationCount)
    end)
    addStatus(t, function()
        return string.format("Current fish: %s [%s]", tostring(State.CurrentFish), tostring(State.CurrentRarity))
    end)
    addStatus(t, function()
        return string.format("Best catch: %s", tostring(State.BestCatch))
    end)
    addStatus(t, function()
        local up = os.clock() - State.StartedAt
        return string.format("Uptime: %02d:%02d:%02d   |   Since sell: %d", math.floor(up / 3600), math.floor((up % 3600) / 60), math.floor(up % 60), State.CatchesSinceSell)
    end)

    --== EVENTS ================================================================
    t = UI.makeTab("Events")
    UI.paragraph(t, "Seasonal automation. Santa Quest + Ornament Rush use keyword scanning of workspace/GUI/prompts/remotes, so they adapt when the event structure changes.", Theme.muted)
    UI.toggle(t, "Auto Santa Quest", "AutoSantaQuest", function(v) log("Auto Santa Quest: " .. tostring(v)) end)
    UI.toggle(t, "Auto Intro (Sprocket -> Factory -> Santa)", "SantaIntroAuto")
    UI.toggle(t, "Let Santa Quest use Auto Fish for fishing tasks", "QuestAutoFish")
    UI.toggle(t, "Auto Ornament Rush", "AutoOrnamentRush", function(v) log("Auto Ornament Rush: " .. tostring(v)) end)
    UI.slider(t, "Ornament catch timeout per spot", "OrnamentCatchTimeout", 20, 180, 5, nil, "s")
    UI.input(t, "Ornament islands (comma sep., fallback)", "OrnamentSpots", "Moosewood,Sunstone Island,Roslit Bay")
    UI.toggle(t, "Auto Event (travel + interact)", "AutoEvent")
    UI.toggle(t, "Notify On Event", "EventNotify")
    UI.toggle(t, "Send Events To Webhook", "SendEvents")
    UI.input(t, "Event keywords (comma sep.)", "EventKeywords", "ornament,santa,gift,present,quest")
    UI.toggle(t, "Island Hop (auto server/island farm)", "IslandHop")
    UI.slider(t, "Island Hop Delay", "IslandHopDelay", 10, 300, 5, nil, "s")
    UI.button(t, "Run Santa Quest Step Now", function()
        Config.AutoSantaQuest = true
        pcall(UI.refreshAll)
        Events.santaQuestStep()
        log("santa step executed")
    end)
    UI.button(t, "Run Ornament Collect Now", function()
        Config.AutoOrnamentRush = true
        pcall(UI.refreshAll)
        Events.ornamentRushStep()
        log("ornament step executed")
    end)
    UI.button(t, "Reset Santa Quest Progress (step 0)", function()
        Santa.reset()
        log("santa quest progress reset")
    end)
    UI.button(t, "Reset Ornament Rush Engine", function()
        Ornament.reset()
        log("ornament rush engine reset")
    end)
    UI.section(t, "How the engines work")
    UI.paragraph(t, "Santa Quest (14 steps) reads the visible quest tracker text, walks/talks/uses prompts, and for fishing steps switches to Auto Fish on the quest water. Ornament Rush only starts when a rush is announced/detected, fishes glowing spots (or nearby water as fallback) until Santa's Ornament is caught, then returns to Santa for the gift.", Theme.muted)
    UI.button(t, "Scan Event Objects", function()
        local found = Events.findEventObjects()
        log(string.format("event scan: %d matching objects", #found))
        for i = 1, math.min(5, #found) do log("  • " .. found[i].Name) end
    end)

    --== ECONOMY ===============================================================
    t = UI.makeTab("Economy")
    UI.toggle(t, "Auto Sell", "AutoSell")
    UI.slider(t, "Sell Every N Catches", "SellEveryCatches", 1, 200, 1)
    UI.slider(t, "Sell Every N Minutes (0 = off)", "SellEveryMinutes", 0, 60, 1, nil, " min")
    UI.toggle(t, "Go To Merchant", "GoToMerchant")
    UI.slider(t, "Walk Range", "WalkRange", 4, 40, 1)
    UI.toggle(t, "Use Sell Anywhere Pass", "UseSellAnywhere")
    UI.button(t, "Sell Now", function() task.spawn(function() Fishing.sellNow(true) end) end, Theme.accent)
    UI.section(t, "Rewards & Shop")
    UI.toggle(t, "Auto Claim Daily Reward", "AutoClaimDaily")
    UI.toggle(t, "Claim Advent Days", "AutoAdvent")
    UI.toggle(t, "Auto Refresh Shop", "AutoRefreshShop")
    UI.button(t, "Open Purchase Window", function()
        if Game.clickGuiByKeywords({ "shop", "store", "purchase", "buy" }, 2) then log("shop window opened") else log("shop button not found", Theme.warn) end
    end)
    UI.button(t, "Refresh Items", function()
        if Game.clickGuiByKeywords({ "refresh", "reroll", "restock" }, 3) then log("items refreshed") else log("refresh button not found", Theme.warn) end
    end)
    UI.button(t, "Claim Daily / Advent Now", function()
        local a = Game.clickGuiByKeywords({ "claim", "daily", "reward", "advent", "calendar" }, 3)
        local b = Game.fireRemoteByKeywords({ "daily", "advent", "claim" }, {})
        log((a or b) and "claim triggered" or "nothing to claim", (a or b) and Theme.good or Theme.warn)
    end)

    --== ITEMS =================================================================
    t = UI.makeTab("Items")
    UI.dropdown(t, "Totem", "TotemName", { "Sundial Totem", "Meteor Totem", "Smokescreen Totem", "Windset Totem", "Tempest Totem", "Eclipse Totem", "Avalanche Totem", "Aurora Totem", "Starfall Totem", "Blue Moon Totem", "Blizzard Totem", "Frost Moon Totem", "Poseidon's Wrath Totem", "Zeus's Storm Totem", "Clear Cast Totem" })
    UI.toggle(t, "Auto Use Totem", "AutoUseTotem")
    UI.slider(t, "Totem Interval", "TotemInterval", 30, 900, 10, nil, "s")
    UI.button(t, "Use Totem Now", function()
        if Items.useTotem() then notify("Totem", Config.TotemName .. " used", 3) else log("totem not found in hotbar/backpack", Theme.warn) end
    end)
    UI.section(t, "Crab Cages & Bait")
    UI.toggle(t, "Auto Claim Crab Cages", "AutoClaimCages")
    UI.button(t, "Claim Crab Cages Now", function() if Items.claimCages() then log("crab cages claimed", Theme.good) else log("no crab cages found", Theme.warn) end end)
    UI.input(t, "Bait priority (comma sep.)", "BaitPriority", "e.g. Golden Bait, Bug Bait")
    UI.toggle(t, "Auto Bait", "AutoBait")
    UI.button(t, "Equip Best Bait Now", function() if Items.useBait() then log("bait equipped", Theme.good) else log("no bait found", Theme.warn) end end)
    UI.section(t, "Favorite & Appraise")
    UI.input(t, "Favorite rarities (comma sep.)", "FavoriteRarities", "e.g. Legendary,Mythical")
    UI.toggle(t, "Favorite Mutated/Shiny", "FavoriteMutated")
    UI.toggle(t, "Appraise (experimental)", "AppraiseEnabled")
    UI.input(t, "Fish to appraise", "AppraiseFish", "fish name keyword")
    UI.input(t, "Stop When Contains", "StopWhenContains", "e.g. Giant")
    UI.slider(t, "Max Appraisals", "MaxAppraisals", 1, 500, 1)
    UI.button(t, "Appraise Now", function() task.spawn(function() Fishing.appraiseCurrent() end) end)

    --== TRAVEL ===============================================================
    t = UI.makeTab("Travel")
    local locNames = {}
    for _, loc in ipairs(Travel.Locations) do table.insert(locNames, loc.Name) end
    UI.dropdown(t, "Island", "Island", locNames)
    UI.button(t, "Go To Island", function()
        if Travel.goToIsland(Config.Island) then log("travelling to " .. Config.Island) else log("island not found", Theme.warn) end
    end, Theme.accent)
    UI.slider(t, "Glide Speed (>=200 = blink)", "GlideSpeed", 20, 300, 5)
    UI.section(t, "NPC & Fishing Zone")
    UI.input(t, "NPC name keyword", "NPCName", "e.g. Merchant, Santa")
    UI.button(t, "Scan NPCs", function()
        local npcs = Travel.nearbyNPCs(Config.NPCName ~= "" and kwList(Config.NPCName) or {})
        log(string.format("NPC scan: %d found", #npcs))
        for i = 1, math.min(6, #npcs) do log(string.format("  • %s  (%.0f studs)", npcs[i].name, npcs[i].dist)) end
    end)
    UI.button(t, "Go To NPC", function()
        local npcs = Travel.nearbyNPCs(Config.NPCName ~= "" and kwList(Config.NPCName) or {})
        if npcs[1] then log("going to NPC: " .. npcs[1].name); Travel.goToLocation(npcs[1].pos + Vector3.new(0, 0, 4)) else log("no NPC found", Theme.warn) end
    end)
    UI.section(t, "Bookmarks")
    UI.input(t, "Bookmark name", "BookmarkName", "my spot")
    UI.button(t, "Save Current Position", function()
        local hrp = getHRP()
        if hrp and Config.BookmarkName ~= "" then
            State.Bookmarks[Config.BookmarkName] = hrp.Position
            log("bookmark saved: " .. Config.BookmarkName)
        end
    end)
    UI.button(t, "Go To Bookmark", function()
        local pos = State.Bookmarks[Config.BookmarkName]
        if pos then Travel.goToLocation(pos) else log("bookmark not found", Theme.warn) end
    end)
    UI.input(t, "Fishing zone (bookmark name)", "FishingZone", "my spot")
    UI.button(t, "Go To Fishing Zone", function()
        local pos = State.Bookmarks[Config.FishingZone]
        if pos then Travel.goToLocation(pos) else log("no such bookmark: " .. tostring(Config.FishingZone), Theme.warn) end
    end)

    --== EXTRAS ===============================================================
    t = UI.makeTab("Extras")
    UI.toggle(t, "Anti Idle (removes [AFK])", "AntiIdle")
    UI.button(t, "Rejoin Server", Extras.rejoinServer)
    UI.button(t, "PANIC STOP (" .. string.upper(tostring(Config.KeyPanic or "RightControl")) .. ")", panicStop, Theme.danger)
    UI.toggle(t, "FPS Cap", "FPSCapEnabled")
    UI.slider(t, "FPS Limit", "FPS", 15, 240, 5)
    UI.toggle(t, "Disable 3D Rendering", "Disable3D", toggle3D)
    UI.section(t, "Movement")
    UI.toggle(t, "Fly (WASD + Space/Ctrl, Shift x2)", "Fly", function(v) Extras.setFly(v) end)
    UI.slider(t, "Fly Speed", "FlySpeed", 10, 300, 5)
    UI.toggle(t, "Custom Walk Speed", "WalkSpeedEnabled")
    UI.slider(t, "Walk Speed", "WalkSpeed", 16, 200, 1)
    UI.section(t, "Discord Webhook")
    UI.input(t, "Webhook URL", "WebhookURL", "https://discord.com/api/webhooks/...")
    UI.toggle(t, "Send Catches", "SendCatches")
    UI.dropdown(t, "Min rarity to send", "WebhookMinRarity", { "Uncommon", "Rare", "Legendary", "Mythical", "Shiny", "Mutation" })
    UI.toggle(t, "Send Events", "SendEvents")
    UI.button(t, "Test Webhook", function()
        if Config.WebhookURL == "" then log("set webhook URL first", Theme.warn) else sendEmbed("Fisch Suite", "Webhook test OK", 0x3BA7FF); log("test embed sent") end
    end)
    UI.section(t, "Session")
    UI.button(t, "Reset Stats", function()
        State.Catches, State.ShinyCount, State.MutationCount, State.CatchesSinceSell = 0, 0, 0, 0
        State.BestCatch = "none"; State.StartedAt = os.clock(); State.Appraisals = 0
        log("stats reset")
    end)
    UI.section(t, "Keybinds")
    UI.keybind(t, "Menu toggle key", "KeyMenu", function(name) log("menu key: " .. name) end)
    UI.keybind(t, "PANIC stop key", "KeyPanic", function(name) log("panic key: " .. name) end)
    UI.section(t, "Config & Info")
    UI.button(t, "Save Config", function()
        if saveConfig() then log("config saved to " .. CONFIG_FILE, Theme.good) else log("save failed (executor has no writefile)", Theme.warn) end
    end)
    UI.button(t, "Load Config", function()
        if loadConfig() then
            pcall(UI.refreshAll)
            pcall(function() Extras.setRendering(true) end) -- loadConfig force-disables 3D-off
            log("config loaded from " .. CONFIG_FILE, Theme.good)
        else
            log("load failed (no file / no readfile)", Theme.warn)
        end
    end)
    addStatus(t, function()
        return string.format("Executor: %s   |   Config file: %s", tostring(State.Executor or "Unknown"), CONFIG_FILE)
    end)
    addStatus(t, function()
        return string.format("SafeMode: %s   |   Breaks: %s   |   Session break at %.0fs", tostring(Config.SafeMode), tostring(Config.HumanBreaks), math.max(0, (State.SessionBreakAt or 0) - os.clock()))
    end)

    --== CONSOLE ==============================================================
    t = UI.makeTab("Console")
    local conRow = UI.new("Frame", { Size = UDim2.new(1, -14, 0, 320), BackgroundColor3 = Theme.panel2, BorderSizePixel = 0, LayoutOrder = UI.nextOrder(t), Parent = t.frame })
    UI.corner(conRow, 8)
    local conScroll = UI.new("ScrollingFrame", { Size = UDim2.new(1, -8, 1, -8), Position = UDim2.new(0, 4, 0, 4), BackgroundTransparency = 1, BorderSizePixel = 0, CanvasSize = UDim2.new(0, 0, 0, 0), ScrollBarThickness = 3, ScrollBarImageColor3 = Theme.accent, Parent = conRow })
    conScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
    UI.new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder, Parent = conScroll })
    local logIndex = 0
    local lines = {}
    local function pushLine(line, color)
        logIndex = logIndex + 1
        local lbl = UI.new("TextLabel", {
            Size = UDim2.new(1, -6, 0, 16), BackgroundTransparency = 1, Text = line, Font = Enum.Font.Code,
            TextSize = 11, TextColor3 = color or Theme.muted, TextXAlignment = Enum.TextXAlignment.Left,
            LayoutOrder = logIndex, Parent = conScroll,
        })
        table.insert(lines, lbl)
        while #lines > 200 do
            local old = table.remove(lines, 1)
            if old then old:Destroy() end
        end
    end
    for i = #State.EventLog, 1, -1 do pushLine(State.EventLog[i].text, State.EventLog[i].color) end
    table.insert(LogListeners, pushLine)
    UI.button(t, "Clear Console", function()
        for _, c in ipairs(lines) do pcall(function() c:Destroy() end) end
        lines = {}
        for _, c in ipairs(conScroll:GetChildren()) do if c:IsA("TextLabel") then c:Destroy() end end
        logIndex = 0
        State.EventLog = {}
    end)

    local fishingTab = UI.tabs["Fishing"]
    if fishingTab then fishingTab.Select() end

    UI.updateStatusLabels = function()
        for _, s in ipairs(statusLabels) do pcall(function() s.label.Text = s.getter() end) end
    end
end

--==============================================================================
-- START
--==============================================================================
-- persist config edits (debounced so dragging a slider doesn't spam writefile)
local saveScheduled = false
UI.onChange = function()
    if saveScheduled then return end
    saveScheduled = true
    task.delay(1.5, function()
        saveScheduled = false
        pcall(saveConfig)
    end)
end

pcall(loadConfig)
buildUI()
startLoops()
startStatusLoop()

log(string.format("Fisch Suite loaded on %s. %s = menu, %s = PANIC. SafeMode=%s.", tostring(State.Executor), tostring(Config.KeyMenu), tostring(Config.KeyPanic), tostring(Config.SafeMode)), Theme.good)
notify("Fisch Suite", "Loaded. Menu: " .. tostring(Config.KeyMenu) .. ", panic: " .. tostring(Config.KeyPanic), 5)
