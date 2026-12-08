--@name Plane: Flight (A-18 port)
--@author samaglotik
--@server

-------------------------------------------------------------------------------
-- Порт E2-чипа "Leningrad's Flight" на StarfallEx.
--
-- ВХОДЫ (wire):
--   Chair  (entity)  — кресло пилота (пилот = тот, кто в нём сидит)
--   Base   (entity)  — корпус (опционально; иначе ищется рядом с чипом)
--   Active (number)  — 1/0, включить/выключить полёт
--   W A S D          — газ / торможение / крен
--   AirBreak         — воздушный тормоз (газ на 55%)
--   Cam/wirelink     — не портируется (см. низ файла)
--
-- УПРАВЛЕНИЕ: W/S — газ, A/D — крен, мышь — куда летим.
-- Если провода W/S/A/D не подключены — используются клавиши игрока
-- (W/S — газ, A/D — крен).
--
-- Автор оригинального E2: Leningrad. Это порт логики, не копия файла.
-------------------------------------------------------------------------------

-------------------------------------------------------------------------------
-- Константы (как в оригинале)
-------------------------------------------------------------------------------
local EnginePower       = 550
local AccelInc          = 2
local DecelInc          = 2
local RollSpeed         = -180
local RotationMinSpeed  = 90
local RotationMaxSpeed  = 90
local LiftFactor        = 6
local MinLift           = 25
local AirBreakThrottle  = 55
local AfterBurnerLimit  = 99
local RotateDamper      = 10
local ThrustDamper      = 10

local MAX_SPEED         = 120   -- предел газа (как clamp 0..100 в оригинале)

-------------------------------------------------------------------------------
-- Состояние
-------------------------------------------------------------------------------
local Throttle      = 0
local EngineOn      = false
local Roll          = 0
local AfterBurner   = 0
local AirBreakState = false

local Base, Chair, pilot, phys

local inW, inS, inA, inD = nil, nil, nil, nil     -- значения с проводов (могут быть nil)
local inActive, inAirBreak = nil, nil
local cfgBaseIn, cfgChairIn

local nextFind = 0

-------------------------------------------------------------------------------
-- Wire-порты
-------------------------------------------------------------------------------
if wire then
	wire.adjustInputs(
		{ "Base", "Chair", "Active", "W", "A", "S", "D", "AirBreak" },
		{ "entity", "entity", "number", "number", "number", "number", "number", "number" },
		{ "Корпус (иначе сам найдётся)", "Кресло пилота", "Включить полёт 1/0",
		  "Газ (если не подключён — клавиша W)", "Крен влево", "Тормоз",
		  "Крен вправо", "Воздушный тормоз" }
	)
	wire.adjustOutputs(
		{ "Base", "Throttle", "AfterBurner", "Speed", "Alt", "Pilot" },
		{ "entity", "number", "number", "number", "number", "entity" },
		{ "Корпус", "Газ 0..100", "Форсаж 0/1", "Скорость u/s", "Высота u", "Пилот" }
	)
end

-------------------------------------------------------------------------------
-- Мелочи
-------------------------------------------------------------------------------
local clamp = math.clamp or function(v, a, b)
	if v < a then return a elseif v > b then return b end
	return v
end

local function num(v, def)
	v = tonumber(v)
	if v == nil or v ~= v then return def end
	return v
end

local function valid(e)
	return e ~= nil and e.isValid ~= nil and e:isValid()
end

local function angDiff(a, b)
	return (a - b + 180) % 360 - 180
end

local function physOf(e)
	if not valid(e) then return nil end
	local ok, p = pcall(function() return e:getPhysicsObject() end)
	if not ok or p == nil or p.isValid == nil or not p:isValid() then return nil end
	return p
end

-------------------------------------------------------------------------------
-- Поиск корпуса и пилота
-------------------------------------------------------------------------------
local function findBase()
	if physOf(cfgBaseIn) then return cfgBaseIn end

	local ok, near = pcall(function()
		return find.inSphere(chip():getPos(), 500, { chip() })
	end)
	if not ok or not near then return nil end

	local best, bestMass
	for _, e in ipairs(near) do
		if physOf(e) then
			local m = 0
			pcall(function() m = e:getMass() or 0 end)
			if best == nil or m > bestMass then best, bestMass = e, m end
		end
	end
	return best
end

local function findPilot()
	-- 1) кресло, подключённое проводом
	if valid(cfgChairIn) then
		local ok, players = pcall(function() return find.allPlayers() end)
		if ok and players then
			for _, p in ipairs(players) do
				if valid(p) and p:isAlive() and p:inVehicle() then
					local ok2, v = pcall(function() return p:getVehicle() end)
					if ok2 and valid(v) and v == cfgChairIn then return p end
				end
			end
		end
		return nil
	end

	-- 2) любое кресло, привязанное к корпусу
	if valid(Base) then
		local okT, tbl = pcall(function() return constraint.getTable(Base) end)
		if okT and istable(tbl) then
			local seats = {}
			for _, c in pairs(tbl) do
				if istable(c) and istable(c.Entity) then
					for _, e in pairs(c.Entity) do
						if valid(e) then seats[e] = true end
					end
				end
			end
			local ok, players = pcall(function() return find.allPlayers() end)
			if ok and players then
				for _, p in ipairs(players) do
					if valid(p) and p:isAlive() and p:inVehicle() then
						local ok2, v = pcall(function() return p:getVehicle() end)
						if ok2 and valid(v) and seats[v] then return p end
					end
				end
			end
		end
	end

	-- 3) владелец чипа (запасной вариант)
	local o = owner()
	if valid(o) and o:isAlive() then return o end
	return nil
end

-------------------------------------------------------------------------------
-- attach / detach
-------------------------------------------------------------------------------
local engineSound

local function attach(ent)
	Base = ent
	phys = physOf(ent)

	pcall(function() phys:wake() end)

	-- звук двигателя: привязан к корпусу, питч зависит от газа
	pcall(function()
		engineSound = sound.create(ent, "acf_extra/airfx/fx/air_distant.wav", true)
		if engineSound then
			engineSound:setSoundLevel(9999)
			engineSound:setVolume(1)
			engineSound:play()
		end
	end)

	printConsole("Plane: корпус найден. W/S — газ, A/D — крен, мышь — курс.")
	return true
end

local function detach()
	if engineSound then
		pcall(function() engineSound:stop() end)
		pcall(function() engineSound:destroy() end)
		engineSound = nil
	end
	Throttle = 0
	Base, phys, pilot = nil, nil, nil
end

-------------------------------------------------------------------------------
-- Входы Wire
-------------------------------------------------------------------------------
if wire then
	hook.add("Input", "ports", function(name, value)
		if name == "Base" then
			cfgBaseIn = value
			nextFind = 0
		elseif name == "Chair" then
			cfgChairIn = value
			nextFind = 0
		elseif name == "Active" then
			inActive = num(value, 0)
		elseif name == "W" then
			inW = num(value, 0)
		elseif name == "S" then
			inS = num(value, 0)
		elseif name == "A" then
			inA = num(value, 0)
		elseif name == "D" then
			inD = num(value, 0)
		elseif name == "AirBreak" then
			inAirBreak = num(value, 0)
		end
	end)
end

-------------------------------------------------------------------------------
-- Чтение ввода (провод приоритетнее клавиши)
-------------------------------------------------------------------------------
local function readInputs()
	if not valid(pilot) then
		return { active = inActive and inActive > 0, w = 0, s = 0, a = 0, d = 0, air = false }
	end

	local function key(k)
		local ok, v = pcall(function() return pilot:keyDown(k) end)
		return (ok and v) and 1 or 0
	end

	local w, s = inW, inS
	local a, d = inA, inD
	if w == nil then w = key(IN_KEY.FORWARD) end
	if s == nil then s = key(IN_KEY.BACK) end
	if a == nil then a = key(IN_KEY.MOVELEFT) end
	if d == nil then d = key(IN_KEY.MOVERIGHT) end

	local air
	if inAirBreak ~= nil then
		air = inAirBreak > 0
	else
		air = false
	end

	local active
	if inActive ~= nil then
		active = inActive > 0
	else
		active = true   -- без входа Active считаем что включено, пока есть пилот
	end

	return { active = active, w = w, s = s, a = a, d = d, air = air }
end

-------------------------------------------------------------------------------
-- Тик
-------------------------------------------------------------------------------
local outAcc = 0

hook.add("Tick", "flight", function()
	local now = timer.curtime()

	if now >= nextFind then
		nextFind = now + 1
		if not valid(Base) or not phys or not phys:isValid() then
			detach()
			local found = findBase()
			if found then attach(found) end
		end
		pilot = findPilot()
		Chair = cfgChairIn
	end

	if not valid(Base) or not phys or not phys:isValid() then return end

	local dt = game.getTickInterval()
	if not dt or dt <= 0 then dt = 1 / 66 end

	local inp = readInputs()

	-- ===== звук ===========================================================
	if engineSound and inp.active then
		-- 100..200% газа -> 1.0..2.0x питч
		pcall(function() engineSound:setPitch((100 + Throttle) / 100) end)
	end

	-- ===== активность =====================================================
	if not inp.active then
		Throttle = math.max(0, Throttle - DecelInc * 20 * dt)
		outAcc = outAcc + dt
		if wire and outAcc >= 0.1 then
			outAcc = 0
			pcall(function() wire.triggerOutput(chip(), "Throttle", Throttle) end)
			pcall(function() wire.triggerOutput(chip(), "AfterBurner", 0) end)
		end
		return
	end

	pcall(function() phys:wake() end)

	-- ===== газ ============================================================
	Throttle = Throttle + (inp.w * AccelInc) - (inp.s * DecelInc)
	Throttle = clamp(Throttle, 0, 100)

	AfterBurner = (Throttle > AfterBurnerLimit) and 1 or 0

	if inp.air then
		Throttle = AirBreakThrottle
	end

	-- ===== ориентация: тянем нос за взглядом пилота ======================
	local ang = Base:getAngles()
	local targetP = 0
	local targetY = ang[2]

	if valid(pilot) then
		local okA, aim = pcall(function() return pilot:getAimVector() end)
		if okA and aim then
			targetY = math.deg(math.atan2(aim[2], aim[1]))
			targetP = -math.deg(math.asin(clamp(aim[3], -1, 1)))
		end
	end

	-- ограничение скорости поворота (RotationSpeed из оригинала)
	local rot = RotationMaxSpeed
	local dy = clamp(angDiff(targetY, ang[2]), -rot * dt, rot * dt)
	local dp = clamp(targetP - ang[1], -rot * dt, rot * dt)

	-- крен: A/D жёстко, иначе сам координирует вираж
	local rollTarget
	if inp.a ~= inp.d then
		-- A/D: жёсткий крен (RollSpeed = -180)
		rollTarget = (inp.d - inp.a) * RollSpeed
	else
		-- без A/D крен сам следует за виражом (координированный поворот)
		rollTarget = clamp(dy * 80, -70, 70)
	end

	local newAng = Angle(ang[1] + dp, (ang[2] + dy) % 360, ang[3] + (rollTarget - ang[3]) * math.min(1, 6 * dt))
	pcall(function() Base:setAngles(newAng) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	-- ===== силы ===========================================================
	local fwd = newAng:getForward()
	local up = newAng:getUp()
	local mass = 1
	pcall(function() mass = Base:getMass() or 1 end)

	local Th = fwd * (EnginePower * (Throttle / 100))
	local St = Base:getVelocity() * (-1 / ThrustDamper)
	local Lift
	if Throttle > MinLift then
		Lift = Vector(0, 0, 1) * LiftFactor
	else
		Lift = Vector(0, 0, -2)
	end

	-- оригинал: applyForce((Th+St+Lift)*mass())
	local force = (Th + St + Lift) * mass
	pcall(function() Base:applyForceCenter(force) end)

	-- ===== телеметрия =====================================================
	outAcc = outAcc + dt
	if wire and outAcc >= 0.1 then
		outAcc = 0
		local vel = Base:getVelocity()
		local pos = Base:getPos()
		local function push(n, v) pcall(function() wire.triggerOutput(chip(), n, v) end) end
		push("Base", Base)
		push("Throttle", Throttle)
		push("AfterBurner", AfterBurner)
		push("Speed", vel:getLength())
		push("Alt", pos[3])
		if valid(pilot) then push("Pilot", pilot) end
	end
end)

hook.add("PlayerSpawn", "rescan", function() nextFind = 0 end)
hook.add("deinitialize", "cleanup", function() detach() end)
