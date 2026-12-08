--@name Plane: Flight
--@author samaglotik
--@server

-------------------------------------------------------------------------------
-- ЛЕТАЛКА (серверный чип). Ставится на процессор, привязанный к самолёту.
--
--   мышь   — нос тянется за прицелом
--   A / D  — крен влево / вправо
--   W / S  — газ больше / меньше
--
-- Удар о мир — урон пилоту, пропорциональный скорости удара.
-- Выходы Wire — для HUD-чипа (Speed, Altitude, Pitch, Roll и т.д.).
-------------------------------------------------------------------------------

local G       = 600     -- гравитация
local CRUISE  = 2000    -- скорость, где подъёмная сила = весу
local VMAX    = 4200    -- предел на полном газу
local THRUST  = 1600    -- тяга при 100% газа
local THR_RATE= 0.8     -- ход газа, доля/с

local state = {
	pitch = 0, yaw = 0, bank = 0,
	throttle = 0,
}
local plane, phys, pilot
local onGround = false
local nextFind = 0
local lastCrash = -10

local cfg = { engine = nil, throttleIn = nil, crashDmg = 1 }

-------------------------------------------------------------------------------
-- Walka с Wire
-------------------------------------------------------------------------------
if wire then
	wire.adjustInputs(
		{ "Plane", "Pilot", "Engine", "Throttle", "CrashDamage" },
		{ "entity", "entity", "number", "number", "number" },
		{ "Самолёт (иначе найдётся сам)", "Пилот (иначе найдётся сам)",
		  "Мотор 0/1 (по умолчанию авто)", "Газ 0..1 (иначе W/S)",
		  "Урон при ударе 0..3" }
	)
	wire.adjustOutputs(
		{ "Plane", "Speed", "SpeedKmh", "Altitude", "Vario", "Throttle",
		  "Engine", "Pitch", "Roll", "Yaw", "Stall", "OnGround" },
		{ "entity", "number", "number", "number", "number", "number",
		  "number", "number", "number", "number", "number", "number" },
		{ "Самолёт", "Скорость u/s", "Скорость км/ч", "Высота u",
		  "Вертикальная скорость", "Газ 0..1", "Мотор 0/1",
		  "Тангаж", "Крен", "Курс", "Сваливание 0..1", "На земле 0/1" }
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

local function hasPhys(e)
	if not valid(e) then return false end
	local ok, p = pcall(function() return e:getPhysicsObject() end)
	return ok and p ~= nil and p.isValid ~= nil and p:isValid()
end

-------------------------------------------------------------------------------
-- Поиск самолёта и пилота
-------------------------------------------------------------------------------
local function linked(ent)
	local out = {}
	if not valid(ent) then return out end
	local ok, tbl = pcall(function() return constraint.getTable(ent) end)
	if not ok or not istable(tbl) then return out end
	for _, c in pairs(tbl) do
		if istable(c) and istable(c.Entity) then
			for _, e in pairs(c.Entity) do
				if valid(e) then out[#out + 1] = e end
			end
		end
	end
	return out
end

local function findPlane()
	if hasPhys(cfg.planeIn) then return cfg.planeIn end

	-- среди привязанных к процессору берём самый тяжёлый физический
	local best, bestMass
	for _, e in ipairs(linked(chip())) do
		if hasPhys(e) then
			local ok, m = pcall(function() return e:getMass() end)
			m = (ok and num(m, 0)) or 0
			if best == nil or m > bestMass then best, bestMass = e, m end
		end
	end
	if best then return best end

	-- иначе рядом с чипом
	local ok, near = pcall(function()
		return find.inSphere(chip():getPos(), 400, { chip() })
	end)
	if ok and near then
		for _, e in ipairs(near) do
			if hasPhys(e) then
				local ok2, m = pcall(function() return e:getMass() end)
				m = (ok2 and num(m, 0)) or 0
				if best == nil or m > bestMass then best, bestMass = e, m end
			end
		end
	end
	return best
end

local function isPilot(p)
	return valid(p) and p.isPlayer ~= nil and p:isPlayer() and p:isAlive()
end

local function findPilot()
	if isPilot(cfg.pilotIn) then return cfg.pilotIn end
	if not valid(plane) then return nil end

	local ok, players = pcall(function() return find.allPlayers() end)
	if ok and players then
		for _, p in ipairs(players) do
			if isPilot(p) and p:inVehicle() then
				local ok2, veh = pcall(function() return p:getVehicle() end)
				if ok2 and valid(veh) and veh == plane then return p end
			end
		end
	end

	-- запасной вариант: владелец чипа рядом с самолётом
	local o = owner()
	if isPilot(o) then
		local ok3, d = pcall(function()
			return (o:getPos() - plane:getPos()):getLength()
		end)
		if ok3 and d < 900 then return o end
	end
	return nil
end

-------------------------------------------------------------------------------
-- Удар о мир -> урон пилоту
-------------------------------------------------------------------------------
local function onCrash(cd)
	if not valid(plane) then return end
	local now = timer.curtime()
	if now - lastCrash < 0.7 then return end
	if cfg.crashDmg <= 0 then return end

	local impact = num(cd and cd.Speed, 0)
	local okV, ov = pcall(function() return cd.OurOldVelocity end)
	if okV and ov and ov.getLength then
		impact = math.max(impact, ov:getLength())
	end
	if impact < 500 then return end

	lastCrash = now
	local dmg = (impact - 500) ^ 1.15 * 0.03 * cfg.crashDmg

	if not isPilot(pilot) then return end
	local ok, hp = pcall(function() return pilot:getHealth() end)
	if not ok then return end

	hp = hp - dmg
	if hp <= 0 then
		pcall(function() pilot:kill() end)
	else
		pcall(function() pilot:setHealth(hp) end)
	end
end

-------------------------------------------------------------------------------
-- Захват самолёта
-------------------------------------------------------------------------------
local function attach(ent)
	if not valid(ent) or not hasPhys(ent) then return false end
	if hasPermission and not hasPermission("entities.setVelocity", ent) then
		printConsole("Plane: нет прав entities.setVelocity на самолёт.")
		return false
	end

	plane = ent
	phys = ent:getPhysicsObject()
	local ang = ent:getAngles()
	state.pitch, state.yaw, state.bank = ang[1], ang[2], 0
	state.throttle = 0

	pcall(function() phys:enableGravity(false) end)
	pcall(function() phys:setDamping(0, 0) end)
	pcall(function() ent:addCollisionListener(onCrash) end)

	printConsole("Plane: чип на самолёте. Мышь — прицел, A/D — крен, W/S — газ.")
	return true
end

local function detach()
	if valid(plane) then
		pcall(function() plane:removeCollisionListener() end)
		local ok, p = pcall(function() return plane:getPhysicsObject() end)
		if ok and p and p.isValid and p:isValid() then
			pcall(function() p:enableGravity(true) end)
			pcall(function() p:setDamping(0.005, 0.01) end)
		end
	end
	plane, phys, pilot = nil, nil, nil
end

-------------------------------------------------------------------------------
-- Входы
-------------------------------------------------------------------------------
if wire then
	hook.add("Input", "cfg", function(name, value)
		if name == "Plane" then
			cfg.planeIn = value
		elseif name == "Pilot" then
			cfg.pilotIn = value
		elseif name == "Engine" then
			cfg.engine = num(value, 0) >= 0.5
		elseif name == "Throttle" then
			cfg.throttleIn = clamp(num(value, 0), 0, 1)
		elseif name == "CrashDamage" then
			cfg.crashDmg = clamp(num(value, 1), 0, 3)
		end
	end)
end

-------------------------------------------------------------------------------
-- Тик
-------------------------------------------------------------------------------
local telAcc = 0

hook.add("Tick", "flight", function()
	local now = timer.curtime()

	if now >= nextFind then
		nextFind = now + 1
		if not valid(plane) or not phys or not phys:isValid() then
			detach()
			local found = findPlane()
			if found then attach(found) end
		end
		pilot = findPilot()
	end

	if not valid(plane) or not phys or not phys:isValid() then return end

	local dt = game.getTickInterval()
	if not dt or dt <= 0 then dt = 1 / 66 end

	pcall(function() phys:wake() end)

	local vel = plane:getVelocity()
	local spd = vel:getLength()
	local st = state

	-- газ
	local engineWanted = cfg.engine
	if engineWanted == nil then engineWanted = isPilot(pilot) end

	if engineWanted then
		if cfg.throttleIn ~= nil then
			st.throttle = cfg.throttleIn
		elseif isPilot(pilot) then
			if pilot:keyDown(IN_KEY.FORWARD) then st.throttle = st.throttle + THR_RATE * dt end
			if pilot:keyDown(IN_KEY.BACK) then st.throttle = st.throttle - THR_RATE * dt end
		end
	else
		st.throttle = st.throttle - THR_RATE * 2 * dt
	end
	st.throttle = clamp(st.throttle, 0, 1)

	-- земля
	local halfH = 40
	local okB, mn = pcall(function() return plane:getCollisionBounds() end)
	if okB and mn then halfH = clamp(math.abs(mn[3]), 24, 400) end
	local okT, tr = pcall(function()
		return trace.line(plane:getPos(), plane:getPos() - Vector(0, 0, halfH + 30), { plane })
	end)
	onGround = (okT and tr and tr.Hit) and true or false

	-- рули
	local authority = clamp(spd / 1400, 0.08, 1)
	local wantPitch, wantBank = st.pitch, st.bank

	if isPilot(pilot) then
		local okA, aim = pcall(function() return pilot:getAimVector() end)
		if okA and aim then
			local aimYaw = math.deg(math.atan2(aim[2], aim[1]))
			wantPitch = -math.deg(math.asin(clamp(aim[3], -1, 1)))
			wantBank = clamp(angDiff(aimYaw, st.yaw) * 2.2, -78, 78)
		end

		local rollIn = 0
		if pilot:keyDown(IN_KEY.MOVELEFT) then rollIn = rollIn + 1 end
		if pilot:keyDown(IN_KEY.MOVERIGHT) then rollIn = rollIn - 1 end
		if rollIn ~= 0 then wantBank = rollIn * 78 end
	else
		wantBank = 0
		wantPitch = wantPitch * (1 - 1.5 * dt)
	end

	if onGround then
		wantBank = 0
		if st.pitch > 0 then wantPitch = 0 end
	end

	-- крен
	local db = (wantBank - st.bank) * 4 * dt
	st.bank = st.bank + clamp(db, -160 * dt, 160 * dt)
	st.bank = clamp(st.bank, -78, 78)

	-- тангаж
	local pRate = clamp((wantPitch - st.pitch) * 2.8, -90, 90)
	st.pitch = clamp(st.pitch + pRate * authority * dt, -85, 85)

	-- вираж от крена (координированный)
	local yawRate = 0
	if spd > 200 then
		yawRate = math.deg(math.atan(G * math.tan(math.rad(st.bank)) / spd))
	end
	yawRate = clamp(yawRate, -70, 70)
	st.yaw = (st.yaw + yawRate * dt) % 360

	-- применяем ориентацию
	local ang = Angle(st.pitch, st.yaw, st.bank)
	pcall(function() phys:setAngles(ang) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	-- силы
	local fwd = ang:getForward()
	local up = ang:getUp()
	local left = up:cross(fwd)

	local acc = fwd * (THRUST * st.throttle)

	local dragK = THRUST / (VMAX * VMAX)
	if spd > 1 then
		acc = acc - vel:getNormalized() * (dragK * spd * spd)
	end

	local lift = clamp((spd / CRUISE) ^ 2, 0, 1.35)
	lift = lift / math.max(math.cos(math.rad(st.bank)), 0.25)
	lift = math.min(lift, 7)
	acc = acc + up * (G * lift)
	acc = acc + Vector(0, 0, -G)

	-- гасим скольжение
	if spd > 1 and plane.worldToLocalVector then
		local okL, loc = pcall(function() return plane:worldToLocalVector(vel) end)
		if okL and loc then
			acc = acc + left * (loc[2] * 2 * authority)
		end
	end

	local newVel = vel + acc * dt

	if onGround then
		if newVel[3] < 0 then newVel[3] = 0 end
		if st.throttle < 0.05 and spd < 60 then newVel = Vector(0, 0, 0) end
	end

	if newVel:getLength() > VMAX * 1.6 then
		newVel = newVel:getNormalized() * (VMAX * 1.6)
	end

	pcall(function() phys:setVelocity(newVel) end)

	-- телеметрия 10 Гц
	telAcc = telAcc + dt
	if wire and telAcc >= 0.1 then
		telAcc = 0
		local pos = plane:getPos()
		local a = plane:getAngles()
		local function push(n, v) pcall(function() wire.triggerOutput(chip(), n, v) end) end
		push("Speed", spd)
		push("SpeedKmh", spd / 39.37 * 3.6)
		push("Altitude", pos[3])
		push("Vario", newVel[3])
		push("Throttle", st.throttle)
		push("Engine", (engineWanted and 1) or 0)
		push("Pitch", a[1])
		push("Roll", st.bank)
		push("Yaw", a[2] % 360)
		push("Stall", clamp(1 - spd / 900, 0, 1))
		push("OnGround", onGround and 1 or 0)
		push("Plane", plane)
	end
end)

hook.add("PlayerSpawn", "rescan", function() nextFind = 0 end)
hook.add("deinitialize", "cleanup", function() detach() end)
