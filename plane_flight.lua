--@name Plane: Flight
--@author samaglotik
--@server

-------------------------------------------------------------------------------
-- ФИЗИКА САМОЛЁТА (сервер).
--
-- Модель как в War Thunder (Instructor):
--   * игрок мышью задаёт НАПРАВЛЕНИЕ, куда лететь;
--   * самолёт доворачивает нос к этому направлению и успокаивается,
--     когда нос совпал (мёртвая зона ~1.5°, чтобы не дёргался);
--   * подъёмная сила зависит от скорости² -> в воздухе нельзя висеть
--     и нельзя остановиться: нет скорости -> нет подъёма -> падаешь;
--   * на земле не взлететь без скорости разбега.
--
-- Провода:  [Plane] -> проп,  [Seat] -> кресло (опционально).
-------------------------------------------------------------------------------

if SERVER then

-------------------------------------------------------------------------------
local CFG = {
	-- скорость (u/s)
	vIdle       = 0,
	vStall      = 850,    -- ниже — сваливание, нос падает
	vCruise     = 2000,   -- нормальная
	vMax        = 4600,
	accel       = 420,    -- u/s²

	-- физика
	gravity     = 600,    -- реальная гравитация
	liftPower   = 1.25,   -- запас подъёмной силы
	sinkMax     = 900,    -- максимальная скорость падения

	-- рули
	pitchMax    = 62,
	pitchRate   = 55,     -- град/с
	turnRate    = 60,     -- рыскание, град/с
	bankRate    = 85,
	bankMax     = 68,

	deadzone    = 1.5,    -- град, внутри не доворачиваем
	stallDrop   = 18,     -- град/с, темп опускания носа при сваливании

	-- земля
	groundClear = 95,
	takeoffSpd  = 1200,   -- скорость отрыва
}

local st = {
	pitch = 0, yaw = 0, bank = 0,
	speed = 0,
	vz    = 0,           -- вертикальная скорость
}
local throttle = 0        -- 0..1, плавно

local plane, phys, seat, seatIn, planeIn, pilot
local nextFind = 0

-------------------------------------------------------------------------------
-- Wire
-------------------------------------------------------------------------------
if wire then
	wire.adjustInputs(
		{ "Plane", "Seat" },
		{ "entity", "entity" },
		{ "Проп самолёта", "Кресло" }
	)
	wire.adjustOutputs(
		{ "Plane", "Speed", "SpeedKmh", "Altitude", "Vario", "Throttle",
		  "Pitch", "Roll", "Yaw", "Stall", "OnGround" },
		{ "entity", "number", "number", "number", "number", "number",
		  "number", "number", "number", "number", "number" },
		{ "Проп", "Скорость u/s", "Скорость км/ч", "Высота", "Варио",
		  "Газ", "Тангаж", "Крен", "Курс", "Сваливание", "На земле" }
	)
end

-------------------------------------------------------------------------------
local clamp = math.clamp or function(v, a, b)
	if v < a then return a elseif v > b then return b end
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

local function approach(cur, target, rate, dt)
	local d = target - cur
	local m = rate * dt
	if math.abs(d) <= m then return target end
	return cur + (d > 0 and m or -m)
end

-------------------------------------------------------------------------------
-- Поиск
-------------------------------------------------------------------------------
local function findPlane()
	if physOf(planeIn) then return planeIn end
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

local function findSeat()
	if valid(seatIn) then return seatIn end
	if not valid(plane) then return nil end
	local ok, near = pcall(function()
		return find.inSphere(plane:getPos(), 260, { chip(), plane })
	end)
	if not ok or not near then return nil end
	local fb
	for _, e in ipairs(near) do
		if valid(e) then
			local okC, cls = pcall(function() return e:getClass() end)
			if okC and type(cls) == "string" then
				if string.find(cls, "chair", 1, true) then return e end
				if string.find(cls, "vehicle", 1, true) then fb = fb or e end
			end
		end
	end
	return fb
end

local function findPilot()
	local o = owner()
	if not valid(o) then return nil end
	local okA, alive = pcall(function() return o:isAlive() end)
	if not okA or not alive then return nil end
	local ok, inV = pcall(function() return o:inVehicle() end)
	if not ok or not inV then return nil end
	local ok2, veh = pcall(function() return o:getVehicle() end)
	if not ok2 or not valid(veh) then return nil end
	if valid(seat) and veh == seat then return o end
	if valid(plane) then
		local ok3, d = pcall(function() return (veh:getPos() - plane:getPos()):getLength() end)
		if ok3 and d and d < 400 then return o end
	end
	return nil
end

-------------------------------------------------------------------------------
-- attach / detach
-------------------------------------------------------------------------------
local function attach(ent)
	plane = ent
	phys = physOf(ent)
	local a = ent:getAngles()
	st.pitch, st.yaw, st.bank = a[1], a[2], 0
	st.speed, st.vz, throttle = 0, 0, 0

	-- физику НЕ отключаем: гравитацию держим сами, чтобы управлять подъёмом
	pcall(function() phys:enableGravity(false) end)
	pcall(function() phys:setDamping(0, 0) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	printConsole("Plane: готово. Мышь — куда лететь, SHIFT/CTRL — газ.")
	return true
end

local function detach()
	if valid(plane) then
		local p = physOf(plane)
		if p then
			pcall(function() p:enableGravity(true) end)
			pcall(function() p:setDamping(0.005, 0.01) end)
			pcall(function() p:setAngleVelocity(Vector(0, 0, 0)) end)
		end
	end
	plane, phys, pilot = nil, nil, nil
	st.speed, st.vz, throttle = 0, 0, 0
end

-------------------------------------------------------------------------------
if wire then
	hook.add("Input", "cfg", function(name, value)
		if name == "Plane" then planeIn = value nextFind = 0
		elseif name == "Seat" then seatIn = value nextFind = 0 end
	end)
end

-------------------------------------------------------------------------------
-- Тик
-------------------------------------------------------------------------------
local outAcc = 0

hook.add("Tick", "flight", function()
	local now = timer.curtime()

	if now >= nextFind then
		nextFind = now + 1
		if not valid(plane) or not phys or not phys:isValid() then
			detach()
			local f = findPlane()
			if f then attach(f) end
		end
		seat = findSeat()
		pilot = findPilot()
	end

	if not valid(plane) or not phys or not phys:isValid() then return end

	local dt = game.getTickInterval()
	if not dt or dt <= 0 then dt = 1 / 66 end

	pcall(function() phys:wake() end)

	local flying = valid(pilot)

	-- ===== ввод ============================================================
	local aimDir = nil
	local thrIn = 0

	if flying then
		local okA, av = pcall(function() return pilot:getAimVector() end)
		if okA and av then aimDir = av end

		local function key(k)
			local ok, v = pcall(function() return pilot:keyDown(k) end)
			return (ok and v) and 1 or 0
		end
		thrIn = key(IN_KEY.SPEED or IN_KEY.JUMP) - key(IN_KEY.WALK or IN_KEY.DUCK)
	end

	-- ===== газ ============================================================
	if not flying then
		throttle = approach(throttle, 0, 1.2, dt)
	elseif thrIn > 0 then
		throttle = approach(throttle, 1, 1.2, dt)
	elseif thrIn < 0 then
		throttle = approach(throttle, 0, 1.2, dt)
	end

	-- ===== скорость =======================================================
	local target
	if not flying then
		target = CFG.vIdle
	elseif thrIn > 0 then
		target = CFG.vMax
	elseif thrIn < 0 then
		target = CFG.vIdle
	else
		target = math.max(st.speed, CFG.vCruise)
	end

	-- сопротивление: без газа скорость сама падает
	st.speed = approach(st.speed, target, CFG.accel, dt)

	-- ===== земля ==========================================================
	local halfH = 60
	local okB, mn = pcall(function() return plane:getCollisionBounds() end)
	if okB and mn then halfH = clamp(math.abs(mn[3]), 30, 400) end
	local okT, tr = pcall(function()
		return trace.line(plane:getPos(), plane:getPos() - Vector(0, 0, halfH + 40), { plane })
	end)
	local onGround = (okT and tr and tr.Hit) and true or false

	-- ===== поворот к цели (Instructor) ====================================
	if flying and aimDir then
		local fwd = Angle(0, st.yaw, 0):getForward()
		local rightW = fwd:cross(Vector(0, 0, 1)):getNormalized()   -- вправо (-Y)

		local aimYaw = math.deg(math.atan2(aimDir[2], aimDir[1]))
		local aimPitch = -math.deg(math.asin(clamp(aimDir[3], -1, 1)))  -- pitch>0 = нос вниз

		local yErr = angDiff(aimYaw, st.yaw)
		local pErr = aimPitch - st.pitch

		-- мёртвая зона: совпало — не доворачиваем (иначе бесконечный поворот)
		if math.abs(yErr) > CFG.deadzone then
			st.yaw = (st.yaw + approach(0, yErr, CFG.turnRate, dt)) % 360
		end
		if math.abs(pErr) > CFG.deadzone then
			st.pitch = clamp(st.pitch + approach(0, pErr, CFG.pitchRate, dt),
				-CFG.pitchMax, CFG.pitchMax)
		end

		-- автокрен в сторону виража (симметрично, без риска инверсии)
		local wantBank = clamp(angDiff(aimYaw, st.yaw) * 1.6, -CFG.bankMax, CFG.bankMax)
		st.bank = approach(st.bank, wantBank, CFG.bankRate, dt)
	else
		st.bank = approach(st.bank, 0, CFG.bankRate, dt)
		if not flying then
			st.pitch = approach(st.pitch, 0, CFG.pitchRate * 0.4, dt)
		end
	end

	-- ===== сваливание: мало скорости -> нос падает =======================
	local stalling = st.speed < CFG.vStall and not onGround
	if stalling then
		st.pitch = clamp(st.pitch + CFG.stallDrop * dt, -85, 85)
	end

	-- ===== вертикаль: гравитация против подъёмной силы ====================
	local liftRatio = clamp((st.speed / CFG.vStall) ^ 2, 0, CFG.liftPower * 2)
	local netAccel = CFG.gravity * (liftRatio - 1)

	-- в вираже подъёмная сила частично уходит в поворот
	netAccel = netAccel - math.abs(math.sin(math.rad(st.bank))) * CFG.gravity * 0.55

	st.vz = clamp(st.vz + netAccel * dt, -CFG.sinkMax, CFG.sinkMax)

	-- ===== ориентация + скорость ==========================================
	local ang = Angle(st.pitch, st.yaw, st.bank)
	pcall(function() phys:setAngles(ang) end)
	pcall(function() phys:setAngleVelocity(Vector(0, 0, 0)) end)

	local vel = ang:getForward() * st.speed
	vel[3] = vel[3] + st.vz

	if onGround then
		if st.speed < CFG.takeoffSpd then
			vel[3] = 0
			st.vz = 0
		elseif vel[3] < 0 then
			vel[3] = 0
		end
	end

	pcall(function() phys:setVelocity(vel) end)

	-- ===== выходы =========================================================
	outAcc = outAcc + dt
	if wire and outAcc >= 0.05 then
		outAcc = 0
		local pos = plane:getPos()
		local a = plane:getAngles()
		local function push(n, v) pcall(function() wire.triggerOutput(chip(), n, v) end) end
		push("Plane", plane)
		push("Speed", st.speed)
		push("SpeedKmh", st.speed / 39.37 * 3.6)
		push("Altitude", pos[3])
		push("Vario", st.vz)
		push("Throttle", throttle)
		push("Pitch", a[1])
		push("Roll", a[3])
		push("Yaw", a[2] % 360)
		push("Stall", clamp((CFG.vStall - st.speed) / CFG.vStall, 0, 1))
		push("OnGround", onGround and 1 or 0)

		-- для клиентского чипа камеры/HUD
		local ply = owner()
		if valid(ply) then
			net.start("planefly")
			net.writeEntity(plane)
			net.writeFloat(st.speed)
			net.writeFloat(pos[3])
			net.writeFloat(st.vz)
			net.writeFloat(throttle)
			net.writeFloat(clamp((CFG.vStall - st.speed) / CFG.vStall, 0, 1))
			net.writeFloat(onGround and 1 or 0)
			net.send(ply)
		end
	end
end)

hook.add("deinitialize", "cleanup", function() detach() end)

end
