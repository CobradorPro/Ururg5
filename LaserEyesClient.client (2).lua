--!strict
-- Laser Eyes - client controller
-- Place this LocalScript in StarterPlayer > StarterPlayerScripts.
-- Replicated damage is validated by LaserEyesServer.server.lua.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Lighting = game:GetService("Lighting")

local PLAYER = Players.LocalPlayer
local CAMERA = workspace.CurrentCamera

local CONFIG = {
	TOOL_NAME = "Laser Eyes",
	TOOL_ICON = "rbxassetid://6031075938",
	REMOTE_NAME = "LaserEyesRemote",
	MAX_RANGE = 1200,
	AUTO_EQUIP = true,
	NETWORK_RATE = 1 / 20,
	IMPACT_RATE = 1 / 30,
	CHARGE_TIME = 0.34,
	TRAIL_INTERVAL = 1 / 28,
	TRAIL_LIFETIME = 0.95,
	TRAIL_POOL_SIZE = 28,
	BURN_INTERVAL = 0.16,
	BURN_LIFETIME = 8,
	BURN_POOL_SIZE = 20,
	FIRE_SOUND = "rbxassetid://9118828562",
	IMPACT_SOUND = "rbxassetid://138186576",
	CHARGE_SOUND = "rbxassetid://9114221327",
	HUM_SOUND = "rbxassetid://9120620976",
	CORE_COLOR = Color3.fromRGB(255, 250, 240),
	INNER_COLOR = Color3.fromRGB(255, 48, 28),
	LASER_COLOR = Color3.fromRGB(255, 8, 4),
	DARK_RED = Color3.fromRGB(105, 0, 0),
	ORANGE_COLOR = Color3.fromRGB(255, 92, 12),
	INTENSITY_RAMP_TIME = 4.5,
}

local character: Model? = nil
local head: BasePart? = nil
local neck: Motor6D? = nil
local tool: Tool? = nil
local remote: RemoteEvent? = nil
local firing = false
local charging = false
local equipped = false
local chargeToken = 0
local chargeStartedAt = 0
local firingStartedAt = 0
local impactWasActive = false
local eyeAlpha = 0
local fireAlpha = 0
local neckOffset = CFrame.identity
local baseFov = 70
local pointerPosition = Vector2.zero
local activeTouches: {[InputObject]: number} = {}
local touchSerial = 0
local lastNetworkSend = 0
local lastImpactBurst = 0
local lastTrailTime = 0
local lastBurnTime = 0
local lastTrailPosition: Vector3? = nil
local lastBurnPosition: Vector3? = nil
local renderConnection: RBXScriptConnection? = nil
local characterConnections: {RBXScriptConnection} = {}

local effectFolder: Folder? = nil
local impactPart: BasePart? = nil
local impactLight: PointLight? = nil
local impactGlow: BasePart? = nil
local bloom: BloomEffect? = nil
local fireSound: Sound? = nil
local impactSound: Sound? = nil
local chargeSound: Sound? = nil
local humSound: Sound? = nil

local impactEmitters: {[string]: ParticleEmitter} = {}
local beamLights: {{part: BasePart, light: PointLight, sparks: ParticleEmitter}} = {}
local mobileDevice = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

type ArcNode = {
	part0: BasePart,
	part1: BasePart,
	beam: Beam,
	phase: number,
	speed: number,
}
local arcNodes: {ArcNode} = {}

type EyeRig = {
	origin: Attachment,
	endpointPart: BasePart,
	endpoint: Attachment,
	core: Beam,
	inner: Beam,
	glow: Beam,
	outerRed: Beam,
	outerOrange: Beam,
	haze: Beam,
	energy: Beam,
	eyePart: BasePart,
	light: PointLight,
	aura: ParticleEmitter,
	sparks: ParticleEmitter,
	heat: ParticleEmitter,
}

local eyeRigs: {EyeRig} = {}

type TrailSegment = {
	part0: BasePart,
	part1: BasePart,
	beam: Beam,
	born: number,
	active: boolean,
}

local trailPool: {TrailSegment} = {}
local trailCursor = 0

type BurnMark = {
	part: BasePart,
	light: PointLight,
	born: number,
	active: boolean,
}

local burnPool: {BurnMark} = {}
local burnCursor = 0

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = true

local function expLerp(current: number, target: number, speed: number, dt: number): number
	return current + (target - current) * (1 - math.exp(-speed * dt))
end

local function disconnectAll(list: {RBXScriptConnection})
	for _, connection in list do
		connection:Disconnect()
	end
	table.clear(list)
end

local function makeHiddenPart(name: string, parent: Instance): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = Vector3.new(0.05, 0.05, 0.05)
	part.Transparency = 1
	part.Anchored = true
	part.CanCollide = false
	part.CanTouch = false
	part.CanQuery = false
	part.CastShadow = false
	part.Parent = parent
	return part
end

local function makeBeam(origin: Attachment, endpoint: Attachment, name: string, width: number, color: Color3, transparency: number, brightness: number): Beam
	local beam = Instance.new("Beam")
	beam.Name = name
	beam.Attachment0 = origin
	beam.Attachment1 = endpoint
	beam.FaceCamera = true
	beam.Width0 = width
	beam.Width1 = width * 0.86
	beam.LightEmission = 1
	beam.LightInfluence = 0
	beam.Brightness = brightness
	beam.Color = ColorSequence.new(color)
	beam.Transparency = NumberSequence.new(transparency)
	beam.Segments = 1
	beam.Enabled = false
	beam.Parent = origin
	return beam
end

local function makeParticle(parent: Instance, name: string, texture: string): ParticleEmitter
	local emitter = Instance.new("ParticleEmitter")
	emitter.Name = name
	emitter.Texture = texture
	emitter.Enabled = false
	emitter.LightInfluence = 0
	emitter.Parent = parent
	return emitter
end

local function createEyeRig(parentHead: BasePart, name: string, xSign: number): EyeRig
	local position = Vector3.new(parentHead.Size.X * 0.16 * xSign, parentHead.Size.Y * 0.12, -parentHead.Size.Z * 0.505)

	local origin = Instance.new("Attachment")
	origin.Name = name
	origin.Position = position
	origin.Parent = parentHead

	local eyePart = Instance.new("Part")
	eyePart.Name = name .. "Glow"
	eyePart.Shape = Enum.PartType.Ball
	eyePart.Size = Vector3.new(0.13, 0.10, 0.055)
	eyePart.Material = Enum.Material.Neon
	eyePart.Color = CONFIG.LASER_COLOR
	eyePart.Transparency = 1
	eyePart.Massless = true
	eyePart.CanCollide = false
	eyePart.CanTouch = false
	eyePart.CanQuery = false
	eyePart.CastShadow = false
	eyePart.CFrame = parentHead.CFrame * CFrame.new(position)
	eyePart.Parent = effectFolder

	local weld = Instance.new("WeldConstraint")
	weld.Part0 = parentHead
	weld.Part1 = eyePart
	weld.Parent = eyePart

	local light = Instance.new("PointLight")
	light.Name = "EyeLight"
	light.Color = CONFIG.LASER_COLOR
	light.Brightness = 0
	light.Range = 7
	light.Shadows = false
	light.Parent = eyePart

	local aura = makeParticle(eyePart, "EnergyAura", "rbxasset://textures/particles/sparkles_main.dds")
	aura.Color = ColorSequence.new(CONFIG.CORE_COLOR, CONFIG.LASER_COLOR)
	aura.Lifetime = NumberRange.new(0.18, 0.38)
	aura.Speed = NumberRange.new(0.04, 0.24)
	aura.Rate = mobileDevice and 10 or 18
	aura.SpreadAngle = Vector2.new(180, 180)
	aura.LightEmission = 1
	aura.Drag = 4
	aura.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.055), NumberSequenceKeypoint.new(1, 0)})
	aura.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.18), NumberSequenceKeypoint.new(1, 1)})

	local eyeSparks = makeParticle(eyePart, "EyeSparks", "rbxasset://textures/particles/sparkles_main.dds")
	eyeSparks.Color = ColorSequence.new(CONFIG.CORE_COLOR, CONFIG.ORANGE_COLOR)
	eyeSparks.Lifetime = NumberRange.new(0.08, 0.22)
	eyeSparks.Speed = NumberRange.new(0.35, 1.2)
	eyeSparks.Rate = mobileDevice and 5 or 10
	eyeSparks.SpreadAngle = Vector2.new(180, 180)
	eyeSparks.LightEmission = 1
	eyeSparks.Drag = 5
	eyeSparks.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.035), NumberSequenceKeypoint.new(1, 0)})

	local heat = makeParticle(eyePart, "EyeHeatShimmer", "rbxasset://textures/particles/smoke_main.dds")
	heat.Color = ColorSequence.new(Color3.fromRGB(255, 75, 30), Color3.fromRGB(90, 0, 0))
	heat.Lifetime = NumberRange.new(0.22, 0.42)
	heat.Speed = NumberRange.new(0.08, 0.28)
	heat.Rate = mobileDevice and 3 or 7
	heat.SpreadAngle = Vector2.new(28, 28)
	heat.LightEmission = 0.35
	heat.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.09), NumberSequenceKeypoint.new(1, 0.20)})
	heat.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.88), NumberSequenceKeypoint.new(1, 1)})

	local endpointPart = makeHiddenPart(name .. "Endpoint", effectFolder :: Folder)
	local endpoint = Instance.new("Attachment")
	endpoint.Parent = endpointPart

	local haze = makeBeam(origin, endpoint, "HeatHaze", 0.30, CONFIG.DARK_RED, 0.91, 1)
	haze.Texture = "rbxasset://textures/particles/smoke_main.dds"
	haze.TextureLength = 3.5
	haze.TextureSpeed = -1.8

	local outerRed = makeBeam(origin, endpoint, "OuterRedGlow", 0.24, CONFIG.DARK_RED, 0.86, 2)
	local outerOrange = makeBeam(origin, endpoint, "OuterOrangeGlow", 0.185, CONFIG.ORANGE_COLOR, 0.79, 3.5)
	local glow = makeBeam(origin, endpoint, "LaserBloom", 0.145, CONFIG.LASER_COLOR, 0.67, 5)
	local inner = makeBeam(origin, endpoint, "LaserInner", 0.065, CONFIG.INNER_COLOR, 0.18, 9)
	local core = makeBeam(origin, endpoint, "LaserCore", 0.022, CONFIG.CORE_COLOR, 0, 18)
	local energy = makeBeam(origin, endpoint, "EnergyFlow", 0.035, CONFIG.CORE_COLOR, 0.34, 12)
	energy.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	energy.TextureLength = 2.2
	energy.TextureSpeed = 11

	return {
		origin = origin,
		endpointPart = endpointPart,
		endpoint = endpoint,
		core = core,
		inner = inner,
		glow = glow,
		outerRed = outerRed,
		outerOrange = outerOrange,
		haze = haze,
		energy = energy,
		eyePart = eyePart,
		light = light,
		aura = aura,
		sparks = eyeSparks,
		heat = heat,
	}
end

local function makeImpactEmitter(name: string, texture: string): ParticleEmitter
	local emitter = makeParticle(impactPart :: BasePart, name, texture)
	emitter.EmissionDirection = Enum.NormalId.Front
	emitter.LightEmission = 1
	emitter.Drag = 3
	impactEmitters[name] = emitter
	return emitter
end

local function buildImpactEffects()
	impactPart = Instance.new("Part")
	impactPart.Name = "LaserImpact"
	impactPart.Shape = Enum.PartType.Ball
	impactPart.Size = Vector3.new(0.14, 0.14, 0.14)
	impactPart.Material = Enum.Material.Neon
	impactPart.Color = CONFIG.CORE_COLOR
	impactPart.Transparency = 1
	impactPart.Anchored = true
	impactPart.CanCollide = false
	impactPart.CanTouch = false
	impactPart.CanQuery = false
	impactPart.CastShadow = false
	impactPart.Parent = effectFolder

	impactGlow = Instance.new("Part")
	impactGlow.Name = "ImpactBloom"
	impactGlow.Shape = Enum.PartType.Ball
	impactGlow.Size = Vector3.one
	impactGlow.Material = Enum.Material.Neon
	impactGlow.Color = CONFIG.LASER_COLOR
	impactGlow.Transparency = 1
	impactGlow.Anchored = true
	impactGlow.CanCollide = false
	impactGlow.CanTouch = false
	impactGlow.CanQuery = false
	impactGlow.CastShadow = false
	impactGlow.Parent = effectFolder

	impactLight = Instance.new("PointLight")
	impactLight.Color = CONFIG.LASER_COLOR
	impactLight.Brightness = 0
	impactLight.Range = 16
	impactLight.Shadows = true
	impactLight.Parent = impactPart

	table.clear(impactEmitters)
	local sparks = makeImpactEmitter("Sparks", "rbxasset://textures/particles/sparkles_main.dds")
	sparks.Color = ColorSequence.new(CONFIG.CORE_COLOR, CONFIG.LASER_COLOR)
	sparks.Lifetime = NumberRange.new(0.10, 0.32)
	sparks.Speed = NumberRange.new(10, 28)
	sparks.SpreadAngle = Vector2.new(70, 70)
	sparks.Acceleration = Vector3.new(0, -24, 0)
	sparks.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.09), NumberSequenceKeypoint.new(1, 0)})

	local smoke = makeImpactEmitter("Smoke", "rbxasset://textures/particles/smoke_main.dds")
	smoke.Color = ColorSequence.new(Color3.fromRGB(105, 92, 88), Color3.fromRGB(24, 20, 20))
	smoke.Lifetime = NumberRange.new(0.65, 1.25)
	smoke.Speed = NumberRange.new(0.7, 2.1)
	smoke.SpreadAngle = Vector2.new(28, 28)
	smoke.Acceleration = Vector3.new(0, 3.5, 0)
	smoke.LightEmission = 0
	smoke.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.48), NumberSequenceKeypoint.new(0.7, 0.72), NumberSequenceKeypoint.new(1, 1)})
	smoke.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.12), NumberSequenceKeypoint.new(1, 0.85)})

	local embers = makeImpactEmitter("Embers", "rbxasset://textures/particles/fire_main.dds")
	embers.Color = ColorSequence.new(CONFIG.CORE_COLOR, CONFIG.LASER_COLOR)
	embers.Lifetime = NumberRange.new(0.25, 0.65)
	embers.Speed = NumberRange.new(1.5, 5)
	embers.SpreadAngle = Vector2.new(48, 48)
	embers.Acceleration = Vector3.new(0, 2, 0)
	embers.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.13), NumberSequenceKeypoint.new(0.35, 0.07), NumberSequenceKeypoint.new(1, 0)})

	local dust = makeImpactEmitter("Dust", "rbxasset://textures/particles/smoke_main.dds")
	dust.Color = ColorSequence.new(Color3.fromRGB(165, 151, 135), Color3.fromRGB(90, 80, 72))
	dust.Lifetime = NumberRange.new(0.3, 0.75)
	dust.Speed = NumberRange.new(3, 9)
	dust.SpreadAngle = Vector2.new(65, 65)
	dust.LightEmission = 0
	dust.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.08), NumberSequenceKeypoint.new(1, 0.5)})
	dust.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(1, 1)})

	local fragments = makeImpactEmitter("Fragments", "rbxasset://textures/particles/sparkles_main.dds")
	fragments.Color = ColorSequence.new(Color3.fromRGB(210, 235, 255), CONFIG.CORE_COLOR)
	fragments.Lifetime = NumberRange.new(0.16, 0.42)
	fragments.Speed = NumberRange.new(5, 15)
	fragments.SpreadAngle = Vector2.new(72, 72)
	fragments.Acceleration = Vector3.new(0, -18, 0)
	fragments.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.07), NumberSequenceKeypoint.new(1, 0.02)})

	local flash = makeImpactEmitter("Flash", "rbxasset://textures/particles/fire_main.dds")
	flash.Color = ColorSequence.new(CONFIG.CORE_COLOR, CONFIG.ORANGE_COLOR)
	flash.Lifetime = NumberRange.new(0.06, 0.12)
	flash.Speed = NumberRange.new(0, 0)
	flash.SpreadAngle = Vector2.new(180, 180)
	flash.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 1.35), NumberSequenceKeypoint.new(1, 0.12)})
	flash.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.02), NumberSequenceKeypoint.new(1, 1)})
end

local function buildTrailPool()
	table.clear(trailPool)
	for index = 1, CONFIG.TRAIL_POOL_SIZE do
		local part0 = makeHiddenPart("TrailStart" .. index, effectFolder :: Folder)
		local part1 = makeHiddenPart("TrailEnd" .. index, effectFolder :: Folder)
		local attachment0 = Instance.new("Attachment")
		attachment0.Parent = part0
		local attachment1 = Instance.new("Attachment")
		attachment1.Parent = part1
		local beam = makeBeam(attachment0, attachment1, "ResidualHeat", 0.12, CONFIG.LASER_COLOR, 1, 4)
		beam.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, CONFIG.ORANGE_COLOR),
			ColorSequenceKeypoint.new(1, CONFIG.DARK_RED),
		})
		beam.Width1 = 0.035
		table.insert(trailPool, {part0 = part0, part1 = part1, beam = beam, born = 0, active = false})
	end
end

local function buildBurnPool()
	table.clear(burnPool)
	for index = 1, CONFIG.BURN_POOL_SIZE do
		local part = Instance.new("Part")
		part.Name = "BurnMark" .. index
		part.Shape = Enum.PartType.Cylinder
		part.Size = Vector3.new(0.018, 0.42, 0.42)
		part.Material = Enum.Material.Neon
		part.Color = CONFIG.DARK_RED
		part.Transparency = 1
		part.Anchored = true
		part.CanCollide = false
		part.CanTouch = false
		part.CanQuery = false
		part.CastShadow = false
		part.Parent = effectFolder
		local light = Instance.new("PointLight")
		light.Color = CONFIG.LASER_COLOR
		light.Range = 4
		light.Brightness = 0
		light.Shadows = false
		light.Parent = part
		table.insert(burnPool, {part = part, light = light, born = 0, active = false})
	end
end

local function buildBeamLights()
	table.clear(beamLights)
	for index = 1, 4 do
		local part = makeHiddenPart("BeamLight" .. index, effectFolder :: Folder)
		local light = Instance.new("PointLight")
		light.Color = CONFIG.LASER_COLOR
		light.Brightness = 0
		light.Range = 10
		light.Shadows = false
		light.Parent = part
		local sparks = makeParticle(part, "ArcSparks", "rbxasset://textures/particles/sparkles_main.dds")
		sparks.Color = ColorSequence.new(CONFIG.CORE_COLOR, CONFIG.LASER_COLOR)
		sparks.Lifetime = NumberRange.new(0.06, 0.14)
		sparks.Speed = NumberRange.new(1, 4)
		sparks.SpreadAngle = Vector2.new(180, 180)
		sparks.LightEmission = 1
		sparks.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.055), NumberSequenceKeypoint.new(1, 0)})
		table.insert(beamLights, {part = part, light = light, sparks = sparks})
	end
end

local function buildArcNodes()
	table.clear(arcNodes)
	local count = mobileDevice and 3 or 6
	for index = 1, count do
		local part0 = makeHiddenPart("ArcStart" .. index, effectFolder :: Folder)
		local part1 = makeHiddenPart("ArcEnd" .. index, effectFolder :: Folder)
		local attachment0 = Instance.new("Attachment")
		attachment0.Parent = part0
		local attachment1 = Instance.new("Attachment")
		attachment1.Parent = part1
		local beam = makeBeam(attachment0, attachment1, "RotatingArc", 0.014, index % 2 == 0 and CONFIG.ORANGE_COLOR or CONFIG.CORE_COLOR, 0.16, 11)
		beam.Width1 = 0.006
		beam.Segments = 3
		beam.CurveSize0 = 0.08
		beam.CurveSize1 = -0.08
		table.insert(arcNodes, {part0 = part0, part1 = part1, beam = beam, phase = index * 1.73, speed = 3.4 + index * 0.17})
	end
end

local function makeSound(parent: Instance, name: string, soundId: string, volume: number, looped: boolean): Sound
	local sound = Instance.new("Sound")
	sound.Name = name
	sound.SoundId = soundId
	sound.Volume = volume
	sound.Looped = looped
	sound.RollOffMaxDistance = 100
	sound.RollOffMode = Enum.RollOffMode.InverseTapered
	sound.Parent = parent
	return sound
end

local function buildEffects(parentHead: BasePart)
	if effectFolder then
		effectFolder:Destroy()
	end
	if bloom then
		bloom:Destroy()
	end

	effectFolder = Instance.new("Folder")
	effectFolder.Name = "LaserEyesClientEffects"
	effectFolder.Parent = workspace

	bloom = Instance.new("BloomEffect")
	bloom.Name = "LaserEyesBloom"
	bloom.Intensity = 0
	bloom.Size = 32
	bloom.Threshold = 0.82
	bloom.Parent = Lighting

	table.clear(eyeRigs)
	table.insert(eyeRigs, createEyeRig(parentHead, "LeftEye", -1))
	table.insert(eyeRigs, createEyeRig(parentHead, "RightEye", 1))
	buildImpactEffects()
	buildTrailPool()
	buildBurnPool()
	buildBeamLights()
	buildArcNodes()

	fireSound = makeSound(parentHead, "LaserLoop", CONFIG.FIRE_SOUND, 0.7, true)
	impactSound = makeSound(impactPart :: BasePart, "LaserImpactLoop", CONFIG.IMPACT_SOUND, 0.4, true)
	chargeSound = makeSound(parentHead, "LaserCharge", CONFIG.CHARGE_SOUND, 0.72, false)
	humSound = makeSound(parentHead, "EyeHum", CONFIG.HUM_SOUND, 0, true)
end

local function setBeamState(enabled: boolean)
	for _, rig in eyeRigs do
		rig.core.Enabled = enabled
		rig.inner.Enabled = enabled
		rig.glow.Enabled = enabled
		rig.outerRed.Enabled = enabled
		rig.outerOrange.Enabled = enabled
		rig.haze.Enabled = enabled
		rig.energy.Enabled = enabled
	end
	for _, arc in arcNodes do
		arc.beam.Enabled = enabled
	end

	if not enabled then
		impactWasActive = false
		for _, emitter in impactEmitters do emitter.Enabled = false end
		for _, node in beamLights do
			node.light.Brightness = 0
		end
		if impactPart then impactPart.Transparency = 1 end
		if impactGlow then impactGlow.Transparency = 1 end
		if impactLight then impactLight.Brightness = 0 end
		if fireSound then fireSound:Stop() end
		if impactSound then impactSound:Stop() end
	elseif fireSound and not fireSound.IsPlaying then
		fireSound:Play()
	end
end

local function newestTouchPosition(): Vector2?
	local newestInput: InputObject? = nil
	local newestSerial = -1
	for input, serial in activeTouches do
		if serial > newestSerial then
			newestInput, newestSerial = input, serial
		end
	end
	if newestInput then
		return Vector2.new(newestInput.Position.X, newestInput.Position.Y)
	end
	return nil
end

local function getScreenAimPosition(): Vector2
	local touch = newestTouchPosition()
	if touch then return touch end
	return UserInputService:GetMouseLocation()
end

local function getCameraAimPoint(screenPosition: Vector2): Vector3
	CAMERA = workspace.CurrentCamera
	local viewRay = CAMERA:ViewportPointToRay(screenPosition.X, screenPosition.Y)
	local result = workspace:Raycast(viewRay.Origin, viewRay.Direction * CONFIG.MAX_RANGE, rayParams)
	return result and result.Position or (viewRay.Origin + viewRay.Direction * CONFIG.MAX_RANGE)
end

local function beginFiring()
	if firing or charging or not equipped or not character or not head then return end
	charging = true
	chargeStartedAt = os.clock()
	chargeToken += 1
	local token = chargeToken
	baseFov = workspace.CurrentCamera.FieldOfView
	if chargeSound then
		chargeSound.TimePosition = 0
		chargeSound:Play()
	end

	task.delay(CONFIG.CHARGE_TIME, function()
		if token ~= chargeToken or not charging or not equipped or not character or not head then return end
		charging = false
		firing = true
		firingStartedAt = os.clock()
		setBeamState(true)
		if remote then
			remote:FireServer("Begin", getCameraAimPoint(getScreenAimPosition()))
		end
	end)
end

local function stopFiring()
	if not firing and not charging then return end
	local wasFiring = firing
	chargeToken += 1
	charging = false
	firing = false
	lastTrailPosition = nil
	lastBurnPosition = nil
	if chargeSound then chargeSound:Stop() end
	setBeamState(false)
	if remote and wasFiring then
		remote:FireServer("End")
	end
end

local function ensureTool(): Tool
	local backpack = PLAYER:WaitForChild("Backpack")
	local existing = backpack:FindFirstChild(CONFIG.TOOL_NAME) or (PLAYER.Character and PLAYER.Character:FindFirstChild(CONFIG.TOOL_NAME))
	if not existing and remote then
		existing = backpack:WaitForChild(CONFIG.TOOL_NAME, 1.5)
	end
	local laserTool: Tool
	if existing and existing:IsA("Tool") then
		laserTool = existing
	else
		laserTool = Instance.new("Tool")
		laserTool.Name = CONFIG.TOOL_NAME
		laserTool.ToolTip = "Hold to charge and fire"
		laserTool.RequiresHandle = false
		laserTool.CanBeDropped = false
		laserTool.TextureId = CONFIG.TOOL_ICON
		laserTool.Parent = backpack
	end
	return laserTool
end

local function bindTool(laserTool: Tool)
	tool = laserTool
	table.insert(characterConnections, laserTool.Equipped:Connect(function()
		equipped = true
		if humSound and not humSound.IsPlaying then humSound:Play() end
	end))
	table.insert(characterConnections, laserTool.Unequipped:Connect(function()
		equipped = false
		stopFiring()
	end))
	table.insert(characterConnections, laserTool.Activated:Connect(beginFiring))
	table.insert(characterConnections, laserTool.Deactivated:Connect(stopFiring))

	if laserTool.Parent == PLAYER.Character then equipped = true end
	if CONFIG.AUTO_EQUIP and character then
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			task.defer(function() humanoid:EquipTool(laserTool) end)
		end
	end
end

local function onCharacterAdded(newCharacter: Model)
	stopFiring()
	disconnectAll(characterConnections)
	character = newCharacter
	head = newCharacter:WaitForChild("Head", 10) :: BasePart?
	if not head then return end
	neck = nil
	for _, descendant in newCharacter:GetDescendants() do
		if descendant:IsA("Motor6D") and descendant.Name == "Neck" then
			neck = descendant
			break
		end
	end

	eyeAlpha = 0
	fireAlpha = 0
	impactWasActive = false
	baseFov = workspace.CurrentCamera.FieldOfView
	buildEffects(head)
	rayParams.FilterDescendantsInstances = {newCharacter, effectFolder :: any}
	bindTool(ensureTool())
end

local function activateTrail(fromPosition: Vector3, toPosition: Vector3, now: number)
	if (toPosition - fromPosition).Magnitude < 0.06 then return end
	trailCursor = trailCursor % #trailPool + 1
	local segment = trailPool[trailCursor]
	segment.part0.Position = fromPosition
	segment.part1.Position = toPosition
	segment.born = now
	segment.active = true
	segment.beam.Width0 = 0.13
	segment.beam.Width1 = 0.035
	segment.beam.Transparency = NumberSequence.new(0.2)
	segment.beam.Enabled = true
end

local function updateTrailPool(now: number)
	for _, segment in trailPool do
		if segment.active then
			local alpha = (now - segment.born) / CONFIG.TRAIL_LIFETIME
			if alpha >= 1 then
				segment.active = false
				segment.beam.Enabled = false
			else
				segment.beam.Transparency = NumberSequence.new(math.clamp(0.2 + alpha * 0.8, 0, 1))
				segment.beam.Width0 = 0.13 * (1 - alpha * 0.72)
				segment.beam.Width1 = 0.035 * (1 - alpha)
			end
		end
	end
end

local function surfaceFrame(position: Vector3, normal: Vector3): CFrame
	local tangent = math.abs(normal:Dot(Vector3.yAxis)) > 0.96 and Vector3.xAxis or Vector3.yAxis
	local zAxis = normal:Cross(tangent).Unit
	local yAxis = zAxis:Cross(normal).Unit
	return CFrame.fromMatrix(position, normal, yAxis, zAxis)
end

local function activateBurnMark(position: Vector3, normal: Vector3, material: Enum.Material, now: number)
	burnCursor = burnCursor % #burnPool + 1
	local mark = burnPool[burnCursor]
	local scale = material == Enum.Material.Grass and 0.72 or 1
	mark.part.Size = Vector3.new(0.018, 0.46 * scale, 0.46 * scale)
	mark.part.CFrame = surfaceFrame(position + normal * 0.012, normal)
	mark.part.Color = material == Enum.Material.Glass and Color3.fromRGB(255, 95, 72) or CONFIG.DARK_RED
	mark.part.Material = Enum.Material.Neon
	mark.part.Transparency = 0.12
	mark.light.Brightness = 1.5
	mark.born = now
	mark.active = true
end

local function updateBurnPool(now: number)
	for _, mark in burnPool do
		if mark.active then
			local alpha = (now - mark.born) / CONFIG.BURN_LIFETIME
			if alpha >= 1 then
				mark.active = false
				mark.part.Transparency = 1
				mark.light.Brightness = 0
			else
				if alpha > 0.16 then mark.part.Material = Enum.Material.SmoothPlastic end
				mark.part.Transparency = 0.12 + alpha * 0.88
				mark.light.Brightness = math.max(0, 1.5 * (1 - alpha * 6))
			end
		end
	end
end

local function isMetal(material: Enum.Material): boolean
	return material == Enum.Material.Metal
		or material == Enum.Material.DiamondPlate
		or material == Enum.Material.CorrodedMetal
		or material == Enum.Material.Foil
end

local function materialDebrisColor(material: Enum.Material): Color3
	if isMetal(material) then return Color3.fromRGB(175, 185, 195) end
	if material == Enum.Material.Wood or material == Enum.Material.WoodPlanks then return Color3.fromRGB(112, 70, 38) end
	if material == Enum.Material.Grass or material == Enum.Material.LeafyGrass then return Color3.fromRGB(77, 92, 43) end
	if material == Enum.Material.Brick then return Color3.fromRGB(151, 74, 55) end
	if material == Enum.Material.Concrete or material == Enum.Material.Rock or material == Enum.Material.Cobblestone then return Color3.fromRGB(126, 120, 112) end
	if material == Enum.Material.Glass or material == Enum.Material.Ice then return Color3.fromRGB(195, 230, 255) end
	return Color3.fromRGB(130, 118, 105)
end

local function emitMaterialReaction(material: Enum.Material)
	local sparks = impactEmitters.Sparks
	local smoke = impactEmitters.Smoke
	local embers = impactEmitters.Embers
	local dust = impactEmitters.Dust
	local fragments = impactEmitters.Fragments
	local debrisColor = materialDebrisColor(material)
	fragments.Color = ColorSequence.new(debrisColor, debrisColor:Lerp(CONFIG.ORANGE_COLOR, 0.25))
	dust.Color = ColorSequence.new(debrisColor:Lerp(Color3.new(1, 1, 1), 0.12), debrisColor:Lerp(Color3.new(0, 0, 0), 0.28))

	if isMetal(material) then
		sparks:Emit(12)
		if impactLight then impactLight.Brightness += 6 end
	elseif material == Enum.Material.Wood or material == Enum.Material.WoodPlanks then
		sparks:Emit(3)
		smoke:Emit(3)
		embers:Emit(6)
		fragments:Emit(4)
	elseif material == Enum.Material.Concrete or material == Enum.Material.Brick or material == Enum.Material.Cobblestone or material == Enum.Material.Rock then
		sparks:Emit(2)
		dust:Emit(8)
		fragments:Emit(5)
	elseif material == Enum.Material.Grass or material == Enum.Material.LeafyGrass or material == Enum.Material.Ground then
		smoke:Emit(2)
		embers:Emit(7)
	elseif material == Enum.Material.Glass or material == Enum.Material.Ice then
		fragments:Emit(10)
		sparks:Emit(5)
		if impactLight then impactLight.Brightness += 4 end
	else
		sparks:Emit(5)
		smoke:Emit(1)
		embers:Emit(2)
	end
end

local function updateEyeVisuals(dt: number, now: number)
	eyeAlpha = expLerp(eyeAlpha, equipped and 1 or 0, equipped and 11 or 3.5, dt)
	fireAlpha = expLerp(fireAlpha, firing and 1 or 0, firing and 18 or 8, dt)
	local chargeProgress = charging and math.clamp((now - chargeStartedAt) / CONFIG.CHARGE_TIME, 0, 1) or 0
	local pulse = 0.86 + math.sin(now * 4.8) * 0.14
	local chargePulse = charging and (0.35 + math.sin(now * (9 + chargeProgress * 18)) * 0.18) * chargeProgress or 0
	local sustained = firing and math.clamp((now - firingStartedAt) / CONFIG.INTENSITY_RAMP_TIME, 0, 1) or 0
	local intensity = eyeAlpha * (pulse + chargeProgress * 1.7 + chargePulse + fireAlpha * (2.0 + sustained * 1.45))

	for index, rig in eyeRigs do
		local offsetPulse = 1 + math.sin(now * 5.1 + index * 0.45) * 0.045
		rig.eyePart.Transparency = math.clamp(1 - intensity * 0.78, 0.04, 1)
		rig.eyePart.Size = Vector3.new(0.13, 0.10, 0.055) * (1 + math.min(intensity, 3) * 0.08) * offsetPulse
		rig.light.Brightness = intensity * 2.5
		rig.light.Range = 6 + intensity * 2.2
		rig.aura.Enabled = eyeAlpha > 0.025
		rig.sparks.Enabled = eyeAlpha > 0.12
		rig.heat.Enabled = eyeAlpha > 0.18
		rig.aura.Rate = (mobileDevice and 7 or 12) + intensity * (mobileDevice and 4 or 8)
		rig.sparks.Rate = (mobileDevice and 3 or 6) + intensity * (mobileDevice and 2 or 4)
		rig.heat.Rate = (mobileDevice and 2 or 4) + intensity * 2
	end

	if humSound then
		humSound.Volume = eyeAlpha * (0.12 + fireAlpha * 0.12)
		if eyeAlpha > 0.025 and equipped and not humSound.IsPlaying then humSound:Play() end
		if eyeAlpha < 0.01 and not equipped and humSound.IsPlaying then humSound:Stop() end
	end
	if bloom then
		local sustainedBloom = firing and math.clamp((now - firingStartedAt) / CONFIG.INTENSITY_RAMP_TIME, 0, 1) or 0
		bloom.Intensity = expLerp(bloom.Intensity, eyeAlpha * 0.18 + fireAlpha * (0.48 + sustainedBloom * 0.34), 8, dt)
	end
end

local function updateHeadAim(dt: number, aimPoint: Vector3?)
	if not neck or not head then return end
	local target = CFrame.identity
	if aimPoint and (charging or firing) then
		local localDirection = head.CFrame:VectorToObjectSpace((aimPoint - head.Position).Unit)
		local yaw = math.clamp(math.atan2(-localDirection.X, -localDirection.Z), -0.55, 0.55)
		local pitch = math.clamp(math.asin(localDirection.Y), -0.38, 0.38)
		local recoil = firing and (0.018 + math.noise(os.clock() * 18, 4, 0) * 0.012) or 0
		target = CFrame.Angles(-pitch * 0.34 - recoil, yaw * 0.42, 0) * CFrame.new(0, 0, recoil * 0.45)
	end
	local nextOffset = neckOffset:Lerp(target, 1 - math.exp(-12 * dt))
	local animationTransform = neck.Transform * neckOffset:Inverse()
	neckOffset = nextOffset
	neck.Transform = animationTransform * neckOffset
end

UserInputService.InputBegan:Connect(function(input: InputObject, _gameProcessed: boolean)
	if input.UserInputType == Enum.UserInputType.Touch then
		touchSerial += 1
		activeTouches[input] = touchSerial
		pointerPosition = Vector2.new(input.Position.X, input.Position.Y)
		beginFiring()
	elseif input.UserInputType == Enum.UserInputType.MouseButton1 then
		beginFiring()
	end
end)

UserInputService.InputChanged:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.Touch and activeTouches[input] then
		pointerPosition = Vector2.new(input.Position.X, input.Position.Y)
	end
end)

UserInputService.InputEnded:Connect(function(input: InputObject)
	if input.UserInputType == Enum.UserInputType.Touch then
		activeTouches[input] = nil
		if next(activeTouches) == nil then stopFiring() end
	elseif input.UserInputType == Enum.UserInputType.MouseButton1 then
		stopFiring()
	end
end)

renderConnection = RunService.RenderStepped:Connect(function(dt: number)
	local now = os.clock()
	updateEyeVisuals(dt, now)
	updateTrailPool(now)
	updateBurnPool(now)

	local aimPoint: Vector3? = nil
	if equipped and character and head then
		aimPoint = getCameraAimPoint(getScreenAimPosition())
	end
	updateHeadAim(dt, aimPoint)

	if not firing or not equipped or not character or not head or #eyeRigs ~= 2 or not aimPoint then return end

	local anyHit = false
	local firstHitPosition: Vector3? = nil
	local firstHitNormal = Vector3.yAxis
	local firstHitMaterial = Enum.Material.Plastic
	local averageOrigin = Vector3.zero
	local averageEndpoint = Vector3.zero
	local sustained = math.clamp((now - firingStartedAt) / CONFIG.INTENSITY_RAMP_TIME, 0, 1)
	local visualPower = 1 + sustained * 0.72
	local flicker = visualPower * (1 + math.noise(now * 43, 0, 0) * 0.075 + math.sin(now * 91) * 0.018)

	for _, rig in eyeRigs do
		local origin = rig.origin.WorldPosition
		local delta = aimPoint - origin
		local direction = delta.Magnitude > 0.01 and delta.Unit or head.CFrame.LookVector
		local result = workspace:Raycast(origin, direction * CONFIG.MAX_RANGE, rayParams)
		local endpoint = result and result.Position or (origin + direction * CONFIG.MAX_RANGE)
		rig.endpointPart.Position = endpoint
		rig.core.Width0 = 0.022 * flicker
		rig.core.Width1 = 0.018 * flicker
		rig.inner.Width0 = 0.065 * flicker
		rig.inner.Width1 = 0.052 * flicker
		rig.glow.Width0 = 0.145 * flicker
		rig.glow.Width1 = 0.12 * flicker
		rig.outerOrange.Width0 = 0.185 * flicker
		rig.outerOrange.Width1 = 0.15 * flicker
		rig.outerRed.Width0 = 0.24 * flicker
		rig.outerRed.Width1 = 0.20 * flicker
		rig.haze.Width0 = 0.30 * visualPower * (0.95 + math.noise(0, now * 22, 0) * 0.1)
		rig.core.Brightness = 18 + sustained * 10
		rig.inner.Brightness = 9 + sustained * 7
		rig.glow.Brightness = 5 + sustained * 5
		rig.outerOrange.Transparency = NumberSequence.new(0.82 - sustained * 0.13)
		rig.outerRed.Transparency = NumberSequence.new(0.89 - sustained * 0.10)
		averageOrigin += origin * 0.5
		averageEndpoint += endpoint * 0.5

		if result then
			anyHit = true
			if not firstHitPosition then
				firstHitPosition = result.Position
				firstHitNormal = result.Normal
				firstHitMaterial = result.Material
			end
		end
	end

	local beamDelta = averageEndpoint - averageOrigin
	local beamLength = beamDelta.Magnitude
	if beamLength > 0.05 then
		local beamDirection = beamDelta.Unit
		local reference = math.abs(beamDirection:Dot(Vector3.yAxis)) > 0.92 and Vector3.xAxis or Vector3.yAxis
		local axisA = beamDirection:Cross(reference).Unit
		local axisB = beamDirection:Cross(axisA).Unit
		for index, arc in arcNodes do
			local travel = (now * (0.22 + index * 0.009) + arc.phase * 0.13) % 0.82 + 0.08
			local angle = now * arc.speed + arc.phase
			local radius = (0.12 + sustained * 0.08) * (0.82 + math.sin(now * 7 + index) * 0.18)
			local radial0 = axisA * math.cos(angle) * radius + axisB * math.sin(angle) * radius
			local radial1 = axisA * math.cos(angle + 1.35) * radius + axisB * math.sin(angle + 1.35) * radius
			arc.part0.Position = averageOrigin + beamDirection * beamLength * travel + radial0
			arc.part1.Position = averageOrigin + beamDirection * beamLength * math.min(travel + 0.055, 0.97) + radial1
			arc.beam.Width0 = (0.009 + sustained * 0.009) * (0.8 + math.noise(now * 35, index, 0) * 0.2)
		end
	end

	for index, node in beamLights do
		local alpha = index / (#beamLights + 1)
		node.part.Position = averageOrigin:Lerp(averageEndpoint, alpha)
		node.light.Brightness = (1.05 + sustained * 1.5 + math.noise(now * 14, index, 0) * 0.22) * fireAlpha
		node.light.Range = 8 + fireAlpha * (5 + sustained * 4)
		if math.random() < dt * 1.35 then node.sparks:Emit(math.random(1, 2)) end
	end

	if now - lastTrailTime >= CONFIG.TRAIL_INTERVAL then
		lastTrailTime = now
		if lastTrailPosition then activateTrail(lastTrailPosition, averageEndpoint, now) end
		lastTrailPosition = averageEndpoint
	end

	if anyHit and firstHitPosition and impactPart and impactGlow and impactLight then
		local position = firstHitPosition + firstHitNormal * 0.026
		impactPart.CFrame = CFrame.lookAt(position, position + firstHitNormal)
		impactGlow.Position = position
		local impactFlicker = math.noise(now * 48, 7, 0) * 0.16 + math.sin(now * 37) * 0.08
		impactPart.Transparency = 0
		impactPart.Size = Vector3.one * (0.14 + impactFlicker * 0.035)
		impactGlow.Transparency = math.clamp(0.38 - impactFlicker, 0.18, 0.62)
		impactGlow.Size = Vector3.one * (0.9 + impactFlicker * 0.45)
		impactLight.Brightness = 7.5 + sustained * 8 + impactFlicker * 5
		impactLight.Range = 14 + sustained * 6 + impactFlicker * 4
		local smoke = impactEmitters.Smoke
		local debrisColor = materialDebrisColor(firstHitMaterial)
		impactEmitters.Fragments.Color = ColorSequence.new(debrisColor, debrisColor:Lerp(CONFIG.ORANGE_COLOR, 0.25))
		smoke.Enabled = true
		smoke.Rate = mobileDevice and (5 + sustained * 4) or (10 + sustained * 8)
		if not impactWasActive then
			impactWasActive = true
			impactEmitters.Flash:Emit(mobileDevice and 1 or 2)
			impactEmitters.Sparks:Emit(mobileDevice and 10 or 18)
			impactEmitters.Fragments:Emit(mobileDevice and 4 or 8)
			impactLight.Brightness += 14
		end
		if impactSound and not impactSound.IsPlaying then impactSound:Play() end

		local impactInterval = mobileDevice and (1 / 18) or CONFIG.IMPACT_RATE
		if now - lastImpactBurst >= impactInterval then
			lastImpactBurst = now
			emitMaterialReaction(firstHitMaterial)
		end
		if now - lastBurnTime >= CONFIG.BURN_INTERVAL and (not lastBurnPosition or (firstHitPosition - lastBurnPosition).Magnitude > 0.18) then
			lastBurnTime = now
			lastBurnPosition = firstHitPosition
			activateBurnMark(firstHitPosition, firstHitNormal, firstHitMaterial, now)
		end
	else
		impactWasActive = false
		if impactEmitters.Smoke then impactEmitters.Smoke.Enabled = false end
		if impactPart then impactPart.Transparency = 1 end
		if impactGlow then impactGlow.Transparency = 1 end
		if impactLight then impactLight.Brightness = 0 end
		if impactSound then impactSound:Stop() end
		lastBurnPosition = nil
	end

	if remote and now - lastNetworkSend >= CONFIG.NETWORK_RATE then
		lastNetworkSend = now
		remote:FireServer("Aim", aimPoint)
	end
end)

RunService:BindToRenderStep("LaserEyesCameraFeedback", Enum.RenderPriority.Camera.Value + 1, function(dt: number)
	CAMERA = workspace.CurrentCamera
	local targetFov = baseFov + (charging and 2.5 or 0) + fireAlpha * 6.5
	CAMERA.FieldOfView = expLerp(CAMERA.FieldOfView, targetFov, firing and 10 or 7, dt)
	if firing and equipped then
		local t = os.clock()
		local strength = 0.0028 * fireAlpha
		local pitch = math.noise(t * 25, 0, 0) * strength
		local yaw = math.noise(0, t * 29, 0) * strength * 1.15
		local roll = math.noise(0, 0, t * 21) * strength * 0.4
		CAMERA.CFrame *= CFrame.new(math.noise(t * 31, 2, 0) * 0.012 * fireAlpha, math.noise(3, t * 27, 0) * 0.009 * fireAlpha, 0) * CFrame.Angles(pitch, yaw, roll)
	end
end)

remote = ReplicatedStorage:FindFirstChild(CONFIG.REMOTE_NAME) :: RemoteEvent?
if not remote then
	task.spawn(function()
		remote = ReplicatedStorage:WaitForChild(CONFIG.REMOTE_NAME, 10) :: RemoteEvent?
	end)
end

PLAYER.CharacterAdded:Connect(onCharacterAdded)
if PLAYER.Character then task.spawn(onCharacterAdded, PLAYER.Character) end
