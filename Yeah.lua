local Config = {
	AutoRejoinBoulders = false,
	RemotesFolder = "Remotes",
	KeybindMenu = "RightControl",
}

if getgenv().UniverseLoaded then
	if getgenv().UniverseUnload then
		pcall(getgenv().UniverseUnload)
	end
end
getgenv().UniverseLoaded = true

local Services = {
	Players = game:GetService("Players"),
	CoreGui = game:GetService("CoreGui"),
	RunService = game:GetService("RunService"),
	Workspace = game:GetService("Workspace"),
	ReplicatedStorage = game:GetService("ReplicatedStorage"),
	UserInputService = game:GetService("UserInputService"),
	TeleportService = game:GetService("TeleportService"),
	VirtualUser = game:GetService("VirtualUser"),
}

local LocalPlayer = Services.Players.LocalPlayer
local State = {
	rootPart = nil,
	boulderScale = 0.6,
	afkRunning = true,
	streamMark = 0,
	streamSpot = nil,
}
local Storage = { afkConns = {}, promptRestores = {}, promptCache = setmetatable({}, { __mode = "k" }) }
local Connections = {}

-- Anti AFK
do
	local function silenceIdle()
		local ok, list = pcall(function() return getconnections(LocalPlayer.Idled) end)
		if not ok or type(list) ~= "table" then return end
		for _, connection in ipairs(list) do pcall(function() connection:Disable() end) end
	end
	local function nudge()
		pcall(function()
			Services.VirtualUser:CaptureController()
			Services.VirtualUser:ClickButton2(Vector3.new())
		end)
	end
	silenceIdle()
	Storage.afkConns[#Storage.afkConns + 1] = LocalPlayer.Idled:Connect(nudge)
	task.spawn(function()
		while State.afkRunning do
			task.wait(60)
			if not State.afkRunning or not LocalPlayer.Parent then break end
			silenceIdle()
			nudge()
		end
	end)
end

local function resolveGuiRoot()
	local ok, hidden = pcall(function() return gethui() end)
	if ok and typeof(hidden) == "Instance" then return hidden end
	return LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui", 10) or Services.CoreGui
end
local GuiRoot = resolveGuiRoot()

for _, container in ipairs({ GuiRoot, Services.CoreGui }) do
	pcall(function()
		local existing = container:FindFirstChild("UniverseMountainEsp")
		if existing then existing:Destroy() end
	end)
end

local function findRemote(name)
	local folder = Services.ReplicatedStorage:FindFirstChild(Config.RemotesFolder) or Services.ReplicatedStorage:WaitForChild(Config.RemotesFolder, 10)
	if not folder then return nil end
	return folder:FindFirstChild(name) or folder:WaitForChild(name, 5)
end

local Remotes = { DigRequest = findRemote("DigRequest") }

-- UI Library Init
local repo = "https://raw.githubusercontent.com/deividcomsono/Obsidian/main/"
local Library = loadstring(game:HttpGet(repo .. "Library.lua"))()
local SaveManager = loadstring(game:HttpGet(repo .. "addons/SaveManager.lua"))()
local ThemeManager = loadstring(game:HttpGet(repo .. "addons/ThemeManager.lua"))()

Library.ForceCheckbox = false
Library.ShowToggleFrameInKeybinds = true

local Window = Library:CreateWindow({
	Title = "Mine a Mountain - Boulder & Crystal Lite",
	Footer = "Mine a Mountain | Lite Edition",
	AutoShow = true,
	NotifySide = "Right",
	ShowCustomCursor = false,
})

local Tabs = {
	boulders = Window:AddTab("Farming", "mountain"),
	SettingsTab = Window:AddTab("Settings", "sliders-horizontal")
}
local EspHolder = Instance.new("Folder")
EspHolder.Name = "UniverseMountainEsp"
EspHolder.Parent = GuiRoot

-- Core Helpers
local function reportError(context, err) warn(string.format("[BoulderBot] %s: %s", context, tostring(err))) end
local function formatDistance(studs)
	studs = tonumber(studs) or 0
	if studs >= 1000 then return string.format("%.1fkm", studs / 1000) end
	return string.format("%dm", math.floor(studs + 0.5))
end
local function getAttr(inst, name)
	if not inst then return nil end
	local ok, value = pcall(inst.GetAttribute, inst, name)
	return ok and value or nil
end

-- Crystal Data Helpers
local TIER_NAMES = { "Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic" }
local function isCrystal(inst)
	if not inst or not inst:IsA("BasePart") then return false end
	return getAttr(inst, "Value") ~= nil or getAttr(inst, "CrystalName") ~= nil or inst.Name:find("Crystal", 1, true) ~= nil
end
local function crystalRarity(inst)
	local name = getAttr(inst, "TierName")
	if type(name) == "string" and name ~= "" then return name end
	local tier = tonumber(getAttr(inst, "Tier")) or 0
	return TIER_NAMES[tier] or "Unknown"
end

local function bindCharacter(character)
	if not character then State.rootPart = nil return end
	State.rootPart = character:FindFirstChild("HumanoidRootPart")
end
bindCharacter(LocalPlayer.Character)
Connections.characterConn = LocalPlayer.CharacterAdded:Connect(function(character)
	State.rootPart = nil
	local waiter
	waiter = character.ChildAdded:Connect(function(child)
		if child.Name == "HumanoidRootPart" then
			State.rootPart = child
			waiter:Disconnect()
		end
	end)
	bindCharacter(character)
end)
local function getRoot()
	if State.rootPart and State.rootPart.Parent then return State.rootPart end
	bindCharacter(LocalPlayer.Character)
	return State.rootPart
end

local function requestStream(position)
	if typeof(position) ~= "Vector3" then return end
	local now = os.clock()
	if State.streamSpot and now - State.streamMark < 0.3 and (State.streamSpot - position).Magnitude < 32 then return end
	State.streamMark = now; State.streamSpot = position
	task.spawn(function() pcall(function() LocalPlayer:RequestStreamAroundAsync(position, 1) end) end)
end

local function fireRemote(remote, ...)
	if not remote or typeof(remote) ~= "Instance" then return false end
	local args = table.pack(...)
	return pcall(function()
		if remote:IsA("RemoteEvent") then remote:FireServer(table.unpack(args, 1, args.n))
		elseif remote:IsA("BindableEvent") then remote:Fire(table.unpack(args, 1, args.n))
		elseif remote:IsA("RemoteFunction") then remote:InvokeServer(table.unpack(args, 1, args.n)) end
	end)
end

local function schedule(delay, fn)
	task.delay(delay, function() pcall(fn) end)
end

local function firePrompt(prompt)
	if not Storage.promptRestores[prompt] then
		Storage.promptRestores[prompt] = { hold = prompt.HoldDuration, sight = prompt.RequiresLineOfSight, enabled = prompt.Enabled, range = prompt.MaxActivationDistance }
	end
	pcall(function() prompt.HoldDuration = 0; prompt.RequiresLineOfSight = false; prompt.Enabled = true; prompt.MaxActivationDistance = 1000 end)
	local fired = false
	if typeof(fireproximityprompt) == "function" then
		fired = pcall(fireproximityprompt, prompt, 1)
		if not fired then fired = pcall(fireproximityprompt, prompt) end
	end
	if not fired then fired = pcall(function() prompt:InputHoldBegin(); prompt:InputHoldEnd() end) end
	schedule(0.2, function()
		local saved = Storage.promptRestores[prompt]
		if not saved then return end
		Storage.promptRestores[prompt] = nil
		if prompt.Parent then
			prompt.HoldDuration = saved.hold; prompt.RequiresLineOfSight = saved.sight; prompt.Enabled = saved.enabled; prompt.MaxActivationDistance = saved.range
		end
	end)
	return fired
end

local function crystalPrompt(inst)
	local cached = Storage.promptCache[inst]
	if cached and cached.Parent then return cached end
	local ok, prompt = pcall(inst.FindFirstChildOfClass, inst, "ProximityPrompt")
	if not (ok and prompt) then ok, prompt = pcall(inst.FindFirstChildWhichIsA, inst, "ProximityPrompt", true) end
	if ok and prompt then Storage.promptCache[inst] = prompt return prompt end
	return nil
end

-- Movement System (Glide & Noclip Only)
local Move = {}
do
	local GLIDE_SPEED = 350
	local AIM_RATE = 9
	local SNAP_GAP = 0.35
	local STREAM_GAP = 0.5
	local attachment, mover, aligner, cursor, facing, goalFrame, aimSpot, glideConn
	local streamClock = 0
	local running = false
	local collisions = {}
	local noclipConn

	local function humanoidOf()
		local character = LocalPlayer.Character
		return character and character:FindFirstChildOfClass("Humanoid")
	end

	local function detach()
		if mover then pcall(function() mover:Destroy() end) mover = nil end
		if aligner then pcall(function() aligner:Destroy() end) aligner = nil end
		if attachment then pcall(function() attachment:Destroy() end) attachment = nil end
	end

	local function attach(root)
		detach()
		local ok = pcall(function()
			local point = Instance.new("Attachment", root)
			local position = Instance.new("AlignPosition", root)
			position.Mode = Enum.PositionAlignmentMode.OneAttachment
			position.Attachment0 = point
			position.RigidityEnabled = false; position.ApplyAtCenterOfMass = true
			position.ReactionForceEnabled = false; position.MaxForce = 1e7
			position.MaxVelocity = math.huge; position.Responsiveness = 200
			position.Position = root.Position
			
			local orientation = Instance.new("AlignOrientation", root)
			orientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
			orientation.Attachment0 = point
			orientation.RigidityEnabled = false; orientation.ReactionTorqueEnabled = false
			orientation.MaxTorque = 1e7; orientation.MaxAngularVelocity = math.huge
			orientation.Responsiveness = 200; orientation.CFrame = root.CFrame.Rotation

			attachment = point; mover = position; aligner = orientation
		end)
		if not ok then detach() end
		return ok
	end

	local function glideStep(deltaTime)
		if not goalFrame then return end
		local root = getRoot()
		if not root then return end
		if not mover or mover.Parent ~= root or not aligner or aligner.Parent ~= root then
			if not attach(root) then return end
			cursor = root.Position; facing = root.CFrame.Rotation
		end
		local humanoid = humanoidOf()
		if humanoid and not humanoid.PlatformStand then pcall(function() humanoid.PlatformStand = true end) end

		cursor = cursor or root.Position; facing = facing or root.CFrame.Rotation
		local delta = goalFrame.Position - cursor
		local span = GLIDE_SPEED * deltaTime

		if delta.Magnitude <= math.max(span, SNAP_GAP) then cursor = goalFrame.Position
		else cursor += delta.Unit * span end

		streamClock += deltaTime
		if streamClock >= STREAM_GAP then streamClock = 0; requestStream(goalFrame.Position) end

		local look = goalFrame.Rotation
		if aimSpot and (aimSpot - cursor).Magnitude > 0.1 then look = CFrame.lookAt(cursor, aimSpot).Rotation end
		facing = facing:Lerp(look, 1 - math.exp(-AIM_RATE * deltaTime))
		mover.Position = cursor; aligner.CFrame = facing
	end

	function Move.glide(goal, aim)
		if typeof(goal) ~= "CFrame" then return false end
		goalFrame = goal; aimSpot = typeof(aim) == "Vector3" and aim or nil
		if not running then
			running = true
			local root = getRoot()
			if root then cursor = root.Position; facing = root.CFrame.Rotation; attach(root) end
		end
		if not glideConn then
			glideConn = Services.RunService.Heartbeat:Connect(function(dt)
				if running then pcall(glideStep, dt) end
			end)
		end
		return true
	end

	function Move.glideStop()
		running = false; goalFrame = nil; aimSpot = nil
		if glideConn then glideConn:Disconnect(); glideConn = nil end
		detach()
		local root = getRoot()
		if root then pcall(function() root.AssemblyLinearVelocity = Vector3.zero; root.AssemblyAngularVelocity = Vector3.zero end) end
		local humanoid = humanoidOf()
		if humanoid then pcall(function() humanoid.PlatformStand = false; humanoid:ChangeState(Enum.HumanoidStateType.GettingUp) end) end
	end

	function Move.setNoclip(value)
		if value then
			if not noclipConn then
				noclipConn = Services.RunService.Heartbeat:Connect(function()
					local char = LocalPlayer.Character
					if not char then return end
					for _, part in ipairs(char:GetDescendants()) do
						if part:IsA("BasePart") and part.CanCollide then
							collisions[part] = true; part.CanCollide = false
						end
					end
				end)
			end
		else
			if noclipConn then noclipConn:Disconnect(); noclipConn = nil end
			for part, state in pairs(collisions) do
				if part.Parent then pcall(function() part.CanCollide = state end) end
			end
			table.clear(collisions)
		end
	end
end

-- Mountain & Rune/Crystal Grabber Module
local Mountain = {}
do
	local BOULDER_INFO = {
		Mossite = { rarity = "Common", pickaxe = "Titanium Spike", crystals = "8-11", runes = "Luck / Haste", color = Color3.fromRGB(150, 220, 120) },
		Voltite = { rarity = "Uncommon", pickaxe = "Celestial Apex", crystals = "10-14", runes = "Storm / Weight", color = Color3.fromRGB(110, 190, 240) },
		Gildrite = { rarity = "Rare", pickaxe = "Eclipse Fang", crystals = "11-15", runes = "Fortune / Detonation", color = Color3.fromRGB(255, 200, 60) },
		Rimeveil = { rarity = "Epic", pickaxe = "Voidreign", crystals = "13-18", runes = "Preservation / Warmth", color = Color3.fromRGB(170, 100, 255) },
		Nocturnite = { rarity = "Legendary", pickaxe = "The Terminus", crystals = "16-22", runes = "Excavator / Colossus", color = Color3.fromRGB(255, 80, 180) },
	}

	local boulderEsp, autoGrabRunes = false, false
	local autoGrabCrystals = false
	local selectedCrystalRarities = {}
	
	local boulderCache, grabbed = {}, {}
	local boulderClock, runeGrabClock, crystalGrabClock = 0, 0, 0
	local scanParams = OverlapParams.new()
	scanParams.FilterType = Enum.RaycastFilterType.Exclude

	local function anchorPart(inst)
		if not inst then return nil end
		if inst:IsA("BasePart") then return inst end
		if inst:IsA("Model") then return inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart") end
		return nil
	end

	local function newLabel(name, parent, order, total, color)
		local label = Instance.new("TextLabel")
		label.Name = name; label.BackgroundTransparency = 1
		label.Size = UDim2.new(1, 0, 1 / total, 0); label.Position = UDim2.new(0, 0, order / total, 0)
		label.Font = Enum.Font.GothamBold; label.TextScaled = true
		label.TextStrokeTransparency = 0; label.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
		label.TextColor3 = color; label.Parent = parent
		local constraint = Instance.new("UITextSizeConstraint", label)
		return label, constraint
	end

	local function createCard(anchor, offset, colors)
		local billboard = Instance.new("BillboardGui")
		billboard.Name = "UniverseMountainEsp"; billboard.Adornee = anchor; billboard.AlwaysOnTop = true
		billboard.Size = UDim2.fromOffset(300 * State.boulderScale, 78 * State.boulderScale)
		billboard.StudsOffsetWorldSpace = offset; billboard.Parent = EspHolder
		local labels, constraints = {}, {}
		for index, color in ipairs(colors) do
			local label, constraint = newLabel("Line" .. index, billboard, index - 1, #colors, color)
			labels[index] = label; constraints[index] = constraint
		end
		return { gui = billboard, labels = labels, constraints = constraints, text = {} }
	end

	local function scaleCard(entry)
		entry.gui.Size = UDim2.fromOffset(300 * State.boulderScale, 78 * State.boulderScale)
		local size = math.max(6, math.floor(16 * State.boulderScale + 0.5))
		for _, constraint in ipairs(entry.constraints) do constraint.MaxTextSize = size end
	end

	local function setLine(entry, index, text)
		if entry.text[index] == text then return end
		entry.text[index] = text; entry.labels[index].Text = text
	end

	local function boulderRoots()
		local roots = {}
		local dec = Services.Workspace:FindFirstChild("MountainDecorations")
		if dec and dec:FindFirstChild("Boulders") then roots[#roots + 1] = dec.Boulders end
		if Services.Workspace:FindFirstChild("BoulderTest") then roots[#roots + 1] = Services.Workspace.BoulderTest end
		return roots
	end

	local function boulderKind(inst)
		for kind in pairs(BOULDER_INFO) do
			if inst.Name:find(kind, 1, true) then return kind end
		end
		return nil
	end

	local function syncBoulders()
		local root = getRoot()
		local origin = root and root.Position or nil
		local seen = {}
		for _, container in ipairs(boulderRoots()) do
			for _, model in ipairs(container:GetChildren()) do
				local kind = boulderKind(model)
				if kind then
					local anchor = anchorPart(model)
					if anchor then
						seen[model] = true
						local info = BOULDER_INFO[kind]
						local entry = boulderCache[model]
						if entry and not entry.gui.Parent then boulderCache[model] = nil; entry = nil end
						if not entry then
							entry = createCard(anchor, Vector3.new(0, 7, 0), { info.color, Color3.fromRGB(255, 255, 255), Color3.fromRGB(60, 255, 90) })
							boulderCache[model] = entry
						end
						if entry.gui.Adornee ~= anchor then entry.gui.Adornee = anchor end
						scaleCard(entry)
						setLine(entry, 1, string.format("[%s] %s", info.rarity, kind))
						setLine(entry, 2, string.format("%s  \u{2022}  %s crystals", info.pickaxe, info.crystals))
						setLine(entry, 3, string.format("%s  \u{2022}  %s", info.runes, origin and formatDistance((anchor.Position - origin).Magnitude) or "--"))
					end
				end
			end
		end
		for model, entry in pairs(boulderCache) do
			if not seen[model] then if entry.gui then entry.gui:Destroy() end boulderCache[model] = nil end
		end
	end

	local function isRune(inst)
		if not inst then return false end
		return getAttr(inst, "RuneId") ~= nil or getAttr(inst, "IsRune") == true or inst.Name:find(" Rune", 1, true) ~= nil
	end

	local function grabRunes(radius)
		local root = getRoot()
		if not root then return end
		local now = os.clock()
		for prompt, stamp in pairs(grabbed) do if now - stamp > 5 or not prompt.Parent then grabbed[prompt] = nil end end
		
		scanParams.FilterDescendantsInstances = { LocalPlayer.Character or LocalPlayer }
		local ok, parts = pcall(function() return Services.Workspace:GetPartBoundsInRadius(root.Position, radius, scanParams) end)
		if not ok or not parts then return end

		local fired = 0
		for _, part in ipairs(parts) do
			local owner = isRune(part) and part or (isRune(part.Parent) and part.Parent or nil)
			if owner and fired < 4 then
				local prompt = crystalPrompt(owner) or crystalPrompt(part)
				if prompt and prompt.Parent and not grabbed[prompt] then
					grabbed[prompt] = now
					if firePrompt(prompt) then fired += 1 end
				end
			end
		end
	end
	
	local function grabCrystals(radius)
		local root = getRoot()
		if not root then return end
		local now = os.clock()
		
		scanParams.FilterDescendantsInstances = { LocalPlayer.Character or LocalPlayer }
		local ok, parts = pcall(function() return Services.Workspace:GetPartBoundsInRadius(root.Position, radius, scanParams) end)
		if not ok or not parts then return end

		local fired = 0
		for _, part in ipairs(parts) do
			if fired >= 3 then break end
			if isCrystal(part) and getAttr(part, "Collected") ~= true then
				local rarity = crystalRarity(part)
				if selectedCrystalRarities[rarity] then
					local prompt = crystalPrompt(part)
					if prompt and prompt.Parent and not grabbed[prompt] then
						grabbed[prompt] = now
						if firePrompt(prompt) then fired += 1 end
					end
				end
			end
		end
	end

	function Mountain.setBoulderEsp(value) boulderEsp = value; if not value then for _,e in pairs(boulderCache) do e.gui:Destroy() end boulderCache = {} end end
	function Mountain.applyScale() for _, entry in pairs(boulderCache) do scaleCard(entry) end end
	function Mountain.setAutoGrabRunes(value) autoGrabRunes = value; if not value and not autoGrabCrystals then table.clear(grabbed) end end
	function Mountain.setAutoGrabCrystals(value) autoGrabCrystals = value; if not value and not autoGrabRunes then table.clear(grabbed) end end
	function Mountain.setCrystalRarities(valTable)
		table.clear(selectedCrystalRarities)
		if type(valTable) == "table" then
			for k, v in pairs(valTable) do
				if v then selectedCrystalRarities[k] = true end
			end
		end
	end
	function Mountain.grabNear(radius) pcall(grabRunes, radius) end

	Connections.mountainConn = Services.RunService.Heartbeat:Connect(function(dt)
		if boulderEsp then boulderClock += dt; if boulderClock >= 0.4 then boulderClock = 0; pcall(syncBoulders) end end
		if autoGrabRunes then runeGrabClock += dt; if runeGrabClock >= 0.15 then runeGrabClock = 0; pcall(grabRunes, 25) end end
		if autoGrabCrystals then crystalGrabClock += dt; if crystalGrabClock >= 0.15 then crystalGrabClock = 0; pcall(grabCrystals, 25) end end
	end)
end

-- Boulder Auto Farm Module
local Farm = {}
do
	local FARM_KINDS = { "Mossite", "Voltite", "Gildrite", "Rimeveil", "Nocturnite" }
	local SCAN_SPOTS = {
		CFrame.new(-12.71, 459.09, 818.84, 0.99, -0.005, -0.11, 0.0006, 0.99, -0.038, 0.11, 0.037, 0.99),
		CFrame.new(13.05, 318.45, -488.07, -0.99, 0.0008, -0.004, -0.0004, 0.95, 0.29, 0.004, 0.29, -0.95),
		CFrame.new(74.39, 610.78, 210.83, -0.94, -0.27, 0.16, 0, 0.51, 0.85, -0.31, 0.81, -0.48),
	}
	local AIM_ANGLES = { 0, 35, -35, 70, -70, 110, -110, 145, -145, 180 }
	
	local active = false
	local targets = {}
	local customDigActive = false
	local customDigDelay = 0.02
	local customDigMultiplier = 8 -- Default Hit Multiplier (x8)
	local phase = "idle"
	local target, anchor, heldPick, spotFrame, lockedCenter, spotCenter, hpMark, lastPos
	local swingClock, equipClock, waitUntil, blindClock, lostClock, dryClock, stuckClock, centerClock, spotClock, lastDamageClock = 0,0,0,0,0,0,0,0,0,0
	local scanIndex, aimTurn, probeIndex, dryRounds, scanRetries = 0,0,0,0,0
	local scanned, pendingFinish = false, false
	local blacklistedBoulders = {}
	local statusText = "Idle"
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude; rayParams.IgnoreWater = true

	local function isPickaxe(tool)
		if not tool or not tool:IsA("Tool") then return false end
		return getAttr(tool, "IsPickaxe") == true or getAttr(tool, "DigPower") ~= nil
	end

	local function equipPick()
		local char = LocalPlayer.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if not hum then return nil end
		local choice = char:FindFirstChildOfClass("Tool")
		if choice and isPickaxe(choice) then return choice end
		
		local bp = LocalPlayer:FindFirstChildOfClass("Backpack")
		if bp then
			for _, tool in ipairs(bp:GetChildren()) do
				if isPickaxe(tool) then pcall(function() hum:EquipTool(tool) end) return tool end
			end
		end
		return nil
	end

	local function usablePart(item)
		if not item:IsA("BasePart") or not item.Anchored or item.Transparency >= 0.9 then return false end
		return not string.find(string.lower(item.Name), "vfx") and not string.find(string.lower(item.Name), "particle")
	end

	local function partList(model)
		local list = {}
		if model:IsA("BasePart") then return {model} end
		for _, item in ipairs(model:GetDescendants()) do
			if item:IsA("BasePart") and usablePart(item) then list[#list + 1] = item end
		end
		return list
	end

	local function visibleAnchor(model)
		local root = getRoot()
		if not root or not model then return nil end
		local origin = root.Position
		local pick, pickDistance
		for _, part in ipairs(partList(model)) do
			local dist = (part.Position - origin).Magnitude
			if not pick or dist < pickDistance then pick = part; pickDistance = dist end
		end
		return pick
	end

	local function boulderHealth(model)
		local hp = getAttr(model, "HP") or getAttr(model, "Health") or getAttr(model, "CurrentHealth")
		return tonumber(hp)
	end

	local function swingGap(tool)
		if customDigActive then return customDigDelay end
		
		local pick = tool or heldPick
		if pick then
			for _, key in ipairs({"SwingCooldown", "DigCooldown", "Cooldown", "SwingSpeed"}) do
				local val = tonumber(getAttr(pick, key))
				if val and val > 0 then return math.clamp(val, 0.02, 0.5) end
			end
		end
		return 0.04
	end

	local function pickTarget()
		local root = getRoot()
		if not root then return nil end
		local now = os.clock()
		for b, expire in pairs(blacklistedBoulders) do
			if now > expire or not b.Parent then blacklistedBoulders[b] = nil end
		end
		local best, bestAnchor, bestScore

		local dec = Services.Workspace:FindFirstChild("MountainDecorations")
		local roots = { dec and dec:FindFirstChild("Boulders") }
		if Services.Workspace:FindFirstChild("BoulderTest") then roots[#roots+1] = Services.Workspace.BoulderTest end

		for _, container in ipairs(roots) do
			if container then
				for _, child in ipairs(container:GetChildren()) do
					if not blacklistedBoulders[child] then
						local kind
						for _, k in ipairs(FARM_KINDS) do if child.Name:find(k, 1, true) then kind = k break end end
						if kind and targets[kind] then
							local part = visibleAnchor(child)
							if part then
								local dist = (part.Position - root.Position).Magnitude
								local hp = boulderHealth(child) or 0
								if hp >= 0 then
									local score = dist
									if not best or score < bestScore then best = child; bestAnchor = part; bestScore = score end
								end
							end
						end
					end
				end
			end
		end
		return best, bestAnchor
	end

	local function approach(part, center, skipTurn)
		local root = getRoot()
		if not root or not center then return nil end
		local away = (root.Position - center)
		away = Vector3.new(away.X, 0, away.Z).Unit
		local reach = 10
		for _, angle in ipairs(AIM_ANGLES) do
			local dir = (CFrame.fromAxisAngle(Vector3.yAxis, math.rad(angle)) * away).Unit
			local candidate = center + dir * reach + Vector3.new(0, 5, 0)
			if skipTurn <= 0 then return CFrame.new(candidate, center) end
			skipTurn -= 1
		end
		return CFrame.new(center + away * reach + Vector3.new(0, 5, 0), center)
	end

	local function step(deltaTime)
		local root = getRoot()
		if not root then statusText = "Waiting for character" return end
		local now = os.clock()

		if phase == "scan" then
			if not scanned then
				if scanIndex == 0 then scanIndex = 1; waitUntil = now + 1.4 end
				if scanIndex <= #SCAN_SPOTS then
					Move.glide(SCAN_SPOTS[scanIndex])
					statusText = string.format("Scanning %d/%d", scanIndex, #SCAN_SPOTS)
					if now >= waitUntil then scanIndex += 1; waitUntil = now + 1.4 end
					return
				end
				scanned = true
			end
			local model, anc = pickTarget()
			if not model then
				scanRetries += 1
				if scanRetries <= 3 then statusText = "Waiting for boulders..."; waitUntil = now + 1.5; return end
				scanRetries = 0; phase = "loot"; waitUntil = now + 2.5; statusText = "Final rune sweep"; return
			end
			scanRetries = 0; target = model; anchor = anc; spotFrame = nil; lockedCenter = nil; aimTurn = 0; phase = "mine"
			return
		end

		if phase == "mine" then
			if not target or not target.Parent or (boulderHealth(target) or 1) <= 0 then phase = "loot"; waitUntil = now + 2.5 return end
			anchor = visibleAnchor(target) or anchor
			local center = anchor and anchor.Position or (target:IsA("Model") and target:GetPivot().Position)
			if not center then phase = "loot"; waitUntil = now + 2.5 return end

			if not spotFrame or (root.Position - spotFrame.Position).Magnitude > 4 then
				spotFrame = approach(anchor, center, aimTurn)
			end
			if spotFrame then Move.setNoclip(true); Move.glide(spotFrame, center) end
			
			equipClock += deltaTime
			if not heldPick or heldPick.Parent ~= LocalPlayer.Character or equipClock > 0.5 then
				equipClock = 0; heldPick = equipPick()
			end
			if not heldPick then statusText = "Equipping pickaxe..." return end

			swingClock += deltaTime
			local gap = swingGap()
			
			-- Pengecekan Multi-Hit / Burst Bypass
			if gap <= 0 or swingClock >= gap then
				swingClock = 0
				pcall(function() 
					local hitCount = customDigActive and customDigMultiplier or 1
					for i = 1, hitCount do
						fireRemote(Remotes.DigRequest, heldPick.Name, center) 
					end
				end)
			end
			statusText = string.format("Mining Boulder  %.0f hp", boulderHealth(target) or 0)
			return
		end

		if phase == "loot" then
			Mountain.grabNear(90)
			if now < waitUntil then statusText = "Looting runes..."; return end
			target = nil; anchor = nil; phase = "reset"; waitUntil = now + 1.5
			return
		end

		if phase == "reset" then
			if now < waitUntil then return end
			if Config.AutoRejoinBoulders then
				statusText = "Restarting server"
				Library:Notify("No boulders left - rejoining", 3)
				active = false; Move.glideStop(); Move.setNoclip(false)
				pcall(function() Services.TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, LocalPlayer) end)
				task.wait(1)
				pcall(function() Services.TeleportService:Teleport(game.PlaceId, LocalPlayer) end)
			else
				statusText = "Re-scanning mountain..."
				Library:Notify("No boulders left - re-scanning", 3)
				scanned = false; scanIndex = 0; phase = "scan"
			end
		end
	end

	local function setActive(value)
		if not value then
			active = false; Move.glideStop(); Move.setNoclip(false)
			statusText = "Idle"
			return
		end
		-- Delay fix for SaveManager
		task.delay(0.5, function()
			if active and not next(targets) then
				Library:Notify("Pick at least one boulder", 2)
				local e = Library.Toggles.AutoFarmBoulders
				if e then e:SetValue(false) end
			end
		end)
		active = true; phase = "scan"; scanned = false; scanIndex = 0; spotFrame = nil
		statusText = "Starting"; Move.setNoclip(true); Mountain.setAutoGrabRunes(true)
	end

	local FarmBox = Tabs.boulders:AddRightGroupbox("Boulder Farm", "bot")
	FarmBox:AddDropdown("FarmTargets", { Text = "Targets", Values = FARM_KINDS, Multi = true, AllowNull = true,
		Callback = function(val) table.clear(targets); if type(val) == "table" then for k,v in pairs(val) do if v then targets[k]=true end end end end })
	FarmBox:AddToggle("AutoFarmBoulders", { Text = "Auto Farm", Default = false, Callback = setActive })
	FarmBox:AddToggle("AutoRejoinBoulders", { Text = "Auto Rejoin On Finish", Default = Config.AutoRejoinBoulders, Callback = function(v) Config.AutoRejoinBoulders = v end })
	
	FarmBox:AddDivider()
	FarmBox:AddToggle("FastDig", { Text = "Enable Fast Dig & Bypass", Default = false, Callback = function(v) customDigActive = v end })
	FarmBox:AddSlider("DigDelay", { Text = "Dig Delay (Sec)", Default = 0.02, Min = 0, Max = 0.5, Rounding = 2, Callback = function(v) customDigDelay = v end })
	FarmBox:AddSlider("DigMultiplier", { Text = "Hit Multiplier (Bypass)", Default = 8, Min = 1, Max = 20, Rounding = 0, Callback = function(v) customDigMultiplier = v end })
	
	FarmBox:AddDivider()
	local StatusLabel = FarmBox:AddLabel("Idle", true)
	local labelClock = 0

	Connections.farmConn = Services.RunService.Heartbeat:Connect(function(dt)
		if active then pcall(step, dt) end
		labelClock += dt; if labelClock >= 0.25 then labelClock = 0; StatusLabel:SetText(statusText) end
	end)
end

-- Boulder ESP UI Setup
local BoulderBox = Tabs.boulders:AddLeftGroupbox("Boulder ESP", "mountain")
BoulderBox:AddToggle("BoulderEsp", { Text = "Boulder ESP", Default = false, Callback = Mountain.setBoulderEsp })
BoulderBox:AddSlider("BoulderEspSize", { Text = "Boulder Size", Default = 60, Min = 40, Max = 250, Rounding = 0, Suffix = "%", Callback = function(v) State.boulderScale = v/100; Mountain.applyScale() end })
BoulderBox:AddToggle("AutoRunePickup", { Text = "Auto Grab Runes", Default = false, Callback = Mountain.setAutoGrabRunes })

-- Crystal Pickup UI Setup
local CrystalPickupBox = Tabs.boulders:AddLeftGroupbox("Crystal Pickup", "gem")
CrystalPickupBox:AddDropdown("PickRarities", {
	Text = "Target Rarities",
	Values = TIER_NAMES,
	Multi = true,
	AllowNull = true,
	Callback = Mountain.setCrystalRarities
})
CrystalPickupBox:AddToggle("AutoPickRarity", {
	Text = "Auto Pick Crystals",
	Default = false,
	Callback = Mountain.setAutoGrabCrystals
})

-- Settings / Configuration
SaveManager:SetLibrary(Library)
SaveManager:IgnoreThemeSettings()
SaveManager:SetFolder("Universe")
ThemeManager:SetLibrary(Library)
ThemeManager:SetFolder("Universe")

local ConfigGroupbox = Tabs.SettingsTab:AddLeftGroupbox("Configuration", "folder-cog")
ConfigGroupbox:AddInput("SaveManager_ConfigName", { Text = "Config name", Placeholder = "My Config" })
ConfigGroupbox:AddButton("Create config", function()
	local name = Library.Options.SaveManager_ConfigName.Value
	if name:gsub(" ", "") == "" then Library:Notify("Invalid config name", 2) return end
	SaveManager:Save(name)
	Library.Options.SaveManager_ConfigList:SetValues(SaveManager:RefreshConfigList())
end)
ConfigGroupbox:AddDropdown("SaveManager_ConfigList", { Text = "Config list", Values = SaveManager:RefreshConfigList(), AllowNull = true })
ConfigGroupbox:AddButton("Load config", function() SaveManager:Load(Library.Options.SaveManager_ConfigList.Value) end)
ConfigGroupbox:AddButton("Overwrite config", function() SaveManager:Save(Library.Options.SaveManager_ConfigList.Value) end)

local MenuGroup = Tabs.SettingsTab:AddRightGroupbox("Menu", "wrench")
MenuGroup:AddLabel("Menu bind"):AddKeyPicker("MenuKeybind", { Default = Config.KeybindMenu, NoUI = true, Text = "Menu keybind" })
MenuGroup:AddButton("Unload", function() Library:Unload() end)

SaveManager:SetIgnoreIndexes({ "SaveManager_ConfigList", "SaveManager_ConfigName", "MenuKeybind" })
Library.ToggleKeybind = Library.Options.MenuKeybind
ThemeManager:ApplyToTab(Tabs.SettingsTab)
SaveManager:LoadAutoloadConfig()

local function cleanupAll()
	State.afkRunning = false
	if Library.Toggles.AutoFarmBoulders then Library.Toggles.AutoFarmBoulders:SetValue(false) end
	Mountain.setBoulderEsp(false)
	for _, connection in pairs(Connections) do if connection then connection:Disconnect() end end
	for _, connection in ipairs(Storage.afkConns) do if connection then connection:Disconnect() end end
	if EspHolder then EspHolder:Destroy() end
	getgenv().UniverseLoaded = false
	getgenv().UniverseUnload = nil
end
getgenv().UniverseUnload = cleanupAll
Library:OnUnload(cleanupAll)
